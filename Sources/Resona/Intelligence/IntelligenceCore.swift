import Foundation

/// Intelligence + Connectors + Scout domain — pure logic
/// (blueprint §2.4/§2.5, §3.1/§3.2/§3.4, §5.3 slice 4).
///
/// Inventory (state / commands / events):
/// - State (owned by `IntelligenceStore`): per-task run/error state
///   (insight / QA / minutes / digest / Copilot / batch translation /
///   AI + connector connection tests), live minutes draft + its
///   incremental cursor, live sprouts, Copilot input, connector
///   failure notices, the live-translation queue.
/// - Commands: `generateInsight`, `askQuestion`, `generateMinutes`,
///   `maybeUpdateLiveMinutes`, `generateDigest`, `askCopilot`,
///   `enqueueLiveTranslation`, `translateSelectedRecording`,
///   connector/AI connection tests, post-session auto title/summary/
///   minutes (composition root triggers, store executes).
/// - Events: sprout ready (`tentacleInsightReady` on the event bus),
///   translation backfill (segment-id addressed, generation-guarded),
///   task failure surfaces in the owning card — never silently empty.
/// - Connectors: descriptor registry (`ConnectorService.swift`); a
///   search returns hits / empty / failed(reason) per source, the
///   registry applies a uniform timeout, and the history source reads
///   the library index instead of scanning disk per query.
/// - Scout: one tentacle instance for the app's lifetime, narrow
///   context only (settings facts, session facts, search, callbacks) —
///   no `AppState` reference. The event bus holds tentacles weakly,
///   same-id registration replaces, and `unregister(id:)` exists.
///
/// This file is Foundation-only so the core-test harness can compile
/// it: task state machine, translation queue policy, minutes
/// incremental planning, connector outcome aggregation, Scout trigger
/// + dedup policy, and tentacle registry semantics. Network and
/// SwiftUI stay in the store/services.

// MARK: - AI task registry + state machine (§3.2)

enum AITaskScope: Equatable {
    case liveSession
    case recording
    case library
}

/// One registered AI task. Adding a task = a descriptor here plus its
/// runner in `IntelligenceStore`; views render entry/state from the
/// store's per-id state instead of a new `@Published` group per task.
struct AITaskDescriptor: Identifiable, Equatable {
    let id: String
    let scope: AITaskScope
}

struct AITaskRunIdentity: Equatable {
    let runID: UUID
    let taskID: String
    let recordingID: String?
    let inputRevision: String?
    let generation: Int
}

/// Single writeback authority for every asynchronous AI result.
///
/// A run is accepted only while it is the newest run for its task and its
/// captured recording/input/session identity still matches the caller's
/// current context. Streaming partials and final artifact writes use the
/// same gate; they must not grow separate token systems.
struct AIWritebackGate {
    private var activeRunIDs: [String: UUID] = [:]

    mutating func begin(
        taskID: String,
        recordingID: String?,
        inputRevision: String?,
        generation: Int,
        runID: UUID = UUID()
    ) -> AITaskRunIdentity {
        let identity = AITaskRunIdentity(
            runID: runID, taskID: taskID, recordingID: recordingID,
            inputRevision: inputRevision, generation: generation)
        activeRunIDs[taskID] = identity.runID
        return identity
    }

    mutating func invalidate(taskID: String) {
        activeRunIDs.removeValue(forKey: taskID)
    }

    func accepts(
        _ identity: AITaskRunIdentity,
        currentInputRevision: String?,
        currentGeneration: Int,
        currentRecordingID: String? = nil
    ) -> Bool {
        activeRunIDs[identity.taskID] == identity.runID
            && identity.recordingID == currentRecordingID
            && identity.inputRevision == currentInputRevision
            && identity.generation == currentGeneration
    }
}

/// Compatibility name for existing core callers and older tests. New code
/// should use `AIWritebackGate` directly.
typealias AITaskRunGuard = AIWritebackGate

enum TranscriptRevision {
    static func fingerprint(_ segments: [Segment]) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for segment in segments {
            let value = [
                segment.id.uuidString,
                segment.track.rawValue,
                String(segment.start),
                String(segment.end),
                segment.language,
                segment.rawText,
                segment.text,
                segment.speakerID ?? "",
                segment.speakerName ?? "",
                segment.speakerRole ?? "",
                String(segment.speakerLocked),
            ].joined(separator: "\u{1f}")
            for byte in value.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            hash ^= 0xff
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

enum AITaskInputRevision {
    static func fingerprint(_ parts: [String]) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for part in parts {
            for byte in part.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            hash ^= 0xff
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

extension AITaskDescriptor {
    static let insight = AITaskDescriptor(id: "insight", scope: .recording)
    static let questionAnswer = AITaskDescriptor(id: "qa", scope: .recording)
    static let minutes = AITaskDescriptor(id: "minutes", scope: .liveSession)
    static let digest = AITaskDescriptor(id: "digest", scope: .library)
    static let copilot = AITaskDescriptor(id: "copilot", scope: .liveSession)
    static let petChat = AITaskDescriptor(id: "petChat", scope: .liveSession)
    static let batchTranslation = AITaskDescriptor(id: "batchTranslation", scope: .recording)
    static let batchProofread = AITaskDescriptor(id: "batchProofread", scope: .recording)

}

enum AITaskRegistry {
    static let all: [AITaskDescriptor] = [
        .insight, .questionAnswer, .minutes, .digest, .copilot, .petChat,
        .batchTranslation, .batchProofread,
    ]
}

enum AITaskState: Equatable {
    case idle
    case running
    case failed(String)
    case done

    var isRunning: Bool { self == .running }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    enum Event: Equatable {
        case start
        case succeed
        case fail(String)
        case reset
    }

    /// Legal transitions: a task may (re)start from any non-running
    /// state; succeed/fail only land while running (a late completion
    /// after reset cannot resurrect state); reset always idles.
    func applying(_ event: Event) -> AITaskState {
        switch event {
        case .start:
            return isRunning ? self : .running
        case .succeed:
            return isRunning ? .done : self
        case .fail(let message):
            return isRunning ? .failed(message) : self
        case .reset:
            return .idle
        }
    }
}

// MARK: - Translation queue policy (P1-8, bounded concurrency)

/// Bounded-concurrency FIFO queue policy for live translation.
///
/// At most `maxConcurrent` requests run at once; further sentences
/// queue FIFO up to `maxQueued`. Beyond that the *oldest queued*
/// sentence is dropped (its caption stays untranslated and is marked
/// via the drop callback) rather than letting latency grow without
/// bound during fast speech — the newest sentences are the ones the
/// reader is looking at. Duplicate ids (same segment re-submitted)
/// are ignored. Pure decision logic; the store owns the tasks.
struct TranslationQueuePolicy {
    let maxConcurrent: Int
    let maxQueued: Int
    private(set) var running: [UUID] = []
    private(set) var queued: [UUID] = []

    init(maxConcurrent: Int = 3, maxQueued: Int = 24) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.maxQueued = max(0, maxQueued)
    }

    enum Admission: Equatable {
        case startNow
        case queued
        /// Queue was full; this older queued id was evicted to make room.
        case queuedDropping(UUID)
        /// Already running/queued — submission ignored.
        case duplicate
        /// No queue room at all (maxQueued == 0 and all slots busy).
        case dropped
    }

    mutating func submit(_ id: UUID) -> Admission {
        if running.contains(id) || queued.contains(id) { return .duplicate }
        if running.count < maxConcurrent {
            running.append(id)
            return .startNow
        }
        if queued.count < maxQueued {
            queued.append(id)
            return .queued
        }
        if let oldest = queued.first {
            queued.removeFirst()
            queued.append(id)
            return .queuedDropping(oldest)
        }
        return .dropped
    }

    /// Mark a running job finished; returns the next queued id to
    /// start, if any. Unknown ids are a no-op (late completion after
    /// a session reset must not promote another session's work).
    mutating func finish(_ id: UUID) -> UUID? {
        guard let index = running.firstIndex(of: id) else { return nil }
        running.remove(at: index)
        guard !queued.isEmpty else { return nil }
        let next = queued.removeFirst()
        running.append(next)
        return next
    }

    /// Drop everything (new session). Returns ids that were queued so
    /// the caller can mark them; running jobs finish on their own and
    /// their results are generation-guarded by the store.
    mutating func reset() -> [UUID] {
        let dropped = queued
        running = []
        queued = []
        return dropped
    }
}

// MARK: - Minutes incremental planning (P1-8)

/// Incremental Smart Minutes planning.
///
/// Before this slice every live-minutes pass re-sent the *entire*
/// transcript plus the previous draft, so a long meeting cost
/// O(n²) tokens and eventually overflowed the context. Now the store
/// keeps a cursor (last segment id already folded into the draft):
/// - With an existing draft and a known cursor, only segments after
///   the cursor are sent, with the draft capped (head + tail) so the
///   prompt stays bounded no matter how long the meeting runs.
/// - With no draft (first pass, or manual generation on a saved
///   recording), the full transcript is sent, capped to a character
///   budget by keeping the head and tail with an explicit omission
///   marker — a bounded, visible degradation instead of a hard
///   context-overflow failure.
/// - No new segments since the cursor → no call at all.
enum MinutesPlanner {
    static let draftCharBudget = 12_000
    static let transcriptCharBudget = 60_000

    struct Plan: Equatable {
        enum Mode: Equatable {
            case incremental
            case full
            case upToDate
        }
        let mode: Mode
        /// Segment ids to include in the prompt, in order.
        let segmentIDs: [UUID]
        /// Draft text to include (capped), empty for a full pass.
        let draftForPrompt: String
        /// Cursor to store after a successful pass.
        let newCursorID: UUID?
    }

    static func plan(
        segments: [Segment],
        existingDraft: String,
        cursorID: UUID?
    ) -> Plan {
        let sorted = segments.sorted { $0.start < $1.start }
        let draft = existingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty, let cursorID,
           let cursorIndex = sorted.firstIndex(where: { $0.id == cursorID }) {
            let delta = Array(sorted[(cursorIndex + 1)...])
            if delta.isEmpty {
                return Plan(mode: .upToDate, segmentIDs: [],
                            draftForPrompt: "", newCursorID: cursorID)
            }
            return Plan(
                mode: .incremental,
                segmentIDs: delta.map(\.id),
                draftForPrompt: cap(draft, budget: draftCharBudget),
                newCursorID: sorted.last?.id
            )
        }
        return Plan(
            mode: .full,
            segmentIDs: sorted.map(\.id),
            draftForPrompt: "",
            newCursorID: sorted.last?.id
        )
    }

    /// Cap text to a character budget keeping head and tail (the
    /// opening framing and the latest state both matter for minutes),
    /// with an explicit marker where the middle was omitted.
    static func cap(_ text: String, budget: Int) -> String {
        guard budget > 0, text.count > budget else { return text }
        let marker = "\n\n…（中间部分因长度省略）…\n\n"
        let keep = max(0, budget - marker.count)
        let headCount = keep / 2
        let tailCount = keep - headCount
        return String(text.prefix(headCount)) + marker + String(text.suffix(tailCount))
    }
}

/// Composes true incremental live-minutes deltas onto a locked base draft without
/// wiping or rewriting existing content mid-recording.
enum MinutesIncrementalComposer {
    static let liveUpdatesMarker = "<!-- resona:live-updates -->"

    static func isNoOpDelta(_ reply: String) -> Bool {
        let normalized = reply
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        if normalized.isEmpty { return true }
        return ["no_update", "noupdate", "none", "无新增要点", "无实质新增", "无更新", "暂无新增"]
            .contains(normalized)
    }

    static func mergeDelta(
        existingBody: String,
        deltaMarkdown: String,
        isChinese: Bool
    ) -> String {
        let base = existingBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let delta = deltaMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !delta.isEmpty, !isNoOpDelta(delta) else { return base }
        guard !base.isEmpty else { return delta }

        if base.contains(liveUpdatesMarker) {
            return base + "\n" + delta
        }
        let heading = isChinese ? "## 实时增量记录" : "## Live Updates"
        return """
        \(base)

        \(liveUpdatesMarker)
        \(heading)

        \(delta)
        """.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func strippingLiveUpdatesMarker(from markdown: String) -> String {
        markdown.replacingOccurrences(of: liveUpdatesMarker + "\n", with: "")
            .replacingOccurrences(of: liveUpdatesMarker, with: "")
    }
}

// MARK: - Connector outcomes (P1-6: failure is distinguishable)

/// Why a connector search failed. Rendered to the user via L10n keys
/// in the store; the raw detail (HTTP code etc.) rides along.
enum ConnectorFailure: Equatable {
    case notConfigured
    case http(Int)
    case network(String)
    case invalidResponse
    case timeout

    /// Stable machine-readable tag for tests/logs.
    var tag: String {
        switch self {
        case .notConfigured: return "notConfigured"
        case .http(let code): return "http:\(code)"
        case .network: return "network"
        case .invalidResponse: return "invalidResponse"
        case .timeout: return "timeout"
        }
    }
}

/// One source's search result. `empty` (searched fine, nothing
/// matched) is deliberately distinct from `failed` — before this
/// slice both were `[]` and the UI could not tell the user a source
/// was down.
enum SourceSearchOutcome<Hit> {
    case hits([Hit])
    case empty
    case failed(ConnectorFailure)

    var hits: [Hit] {
        if case .hits(let hits) = self { return hits }
        return []
    }

    var failure: ConnectorFailure? {
        if case .failed(let failure) = self { return failure }
        return nil
    }

    var isEmptyResult: Bool {
        if case .empty = self { return true }
        return false
    }
}

extension SourceSearchOutcome: Equatable where Hit: Equatable {}

/// Aggregated report across sources: merged hits plus per-source
/// failures, so Scout/Copilot can answer with what they have *and*
/// name the sources that were unavailable.
struct ConnectorSearchReport<Hit> {
    struct SourceFailure: Equatable {
        let sourceID: String
        let sourceName: String
        let failure: ConnectorFailure
    }

    var hits: [Hit] = []
    var failures: [SourceFailure] = []

    var hasFailures: Bool { !failures.isEmpty }
}

extension ConnectorSearchReport: Equatable where Hit: Equatable {}

enum ConnectorAggregation {
    static func report<Hit>(
        _ results: [(sourceID: String, sourceName: String, outcome: SourceSearchOutcome<Hit>)]
    ) -> ConnectorSearchReport<Hit> {
        var report = ConnectorSearchReport<Hit>()
        for result in results {
            report.hits.append(contentsOf: result.outcome.hits)
            if let failure = result.outcome.failure {
                report.failures.append(.init(
                    sourceID: result.sourceID,
                    sourceName: result.sourceName,
                    failure: failure))
            }
        }
        return report
    }
}

// MARK: - Scout trigger + dedup policy

/// When the proactive Scout may spend an LLM call, and which topics
/// it must not re-research. Bounded by construction: at most one
/// analysis in flight, a minimum interval between analyses, only the
/// recent segment window is examined, and a normalized query already
/// researched this session is not researched again (the old Scout
/// could re-fire on the same topic every window and scanned the
/// whole history on disk per query).
struct ScoutTriggerPolicy {
    var segmentsSinceLastCheck = 0
    var lastAnalyzedAt: Date = .distantPast
    var isAnalyzing = false
    private(set) var researchedQueries: Set<String> = []

    static let signalMarkers = ["？", "?", "查一下", "之前", "需求", "方案"]

    static func hasSignal(in texts: [String]) -> Bool {
        texts.contains { text in signalMarkers.contains { text.contains($0) } }
    }

    mutating func sessionStarted(at now: Date) {
        segmentsSinceLastCheck = 0
        lastAnalyzedAt = now
        isAnalyzing = false
        researchedQueries = []
    }

    /// Feed newly committed segment texts; returns true exactly when
    /// an analysis should start (and marks it in flight).
    mutating func committed(texts: [String], at now: Date) -> Bool {
        segmentsSinceLastCheck += texts.count
        let elapsed = now.timeIntervalSince(lastAnalyzedAt)
        let ready = !isAnalyzing
            && ((Self.hasSignal(in: texts) && elapsed >= 15)
                || (segmentsSinceLastCheck >= 5 && elapsed >= 30))
        guard ready else { return false }
        segmentsSinceLastCheck = 0
        lastAnalyzedAt = now
        isAnalyzing = true
        return true
    }

    mutating func analysisFinished() {
        isAnalyzing = false
    }

    /// Claim a query for research; false when the same normalized
    /// query was already researched this session.
    mutating func claimQuery(_ query: String) -> Bool {
        let normalized = query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !normalized.isEmpty, !researchedQueries.contains(normalized) else {
            return false
        }
        researchedQueries.insert(normalized)
        return true
    }
}

// MARK: - Tentacle registry semantics (§3.4)

/// Registration bookkeeping for the event bus: same-id registration
/// *replaces* the previous tentacle (the old bus silently kept the
/// first, so the proactive Scout and the Copilot could be different
/// instances and stale Scouts accumulated), and unregister is
/// explicit. The bus itself holds tentacles weakly; ownership stays
/// with the composition root / owning store.
struct TentacleRegistryState: Equatable {
    private(set) var ids: [String] = []

    enum Registration: Equatable {
        case registered
        case replaced
    }

    @discardableResult
    mutating func register(id: String) -> Registration {
        if ids.contains(id) { return .replaced }
        ids.append(id)
        return .registered
    }

    @discardableResult
    mutating func unregister(id: String) -> Bool {
        guard let index = ids.firstIndex(of: id) else { return false }
        ids.remove(at: index)
        return true
    }

    func contains(id: String) -> Bool { ids.contains(id) }
}

// MARK: - Reasoning Sanitizer, Token Estimation & Long-Transcript Chunking (Meetily-inspired)

/// Sanitizes LLM outputs against leaked `<think>` / `<thinking>` chain-of-thought
/// envelopes and outer Markdown code fences while supporting streaming updates.
enum ReasoningSanitizer {
    struct Result: Equatable {
        let markdown: String
        let strippedReasoning: Bool
        let hasUnterminatedReasoning: Bool
    }

    private static let envelopePatterns = [
        #"(?is)<think(?:\s+[^>]*)?>.*?</think\s*>"#,
        #"(?is)<thinking(?:\s+[^>]*)?>.*?</thinking\s*>"#,
    ]
    private static let openMarkerPattern = #"(?is)<think(?:ing)?(?:\s+[^>]*)?>"#
    private static let anyMarkerPattern = #"(?is)</?think(?:ing)?(?:\s+[^>]*)?>"#

    static func cleanMarkdown(_ raw: String, allowUnclosed: Bool) -> Result {
        var working = raw
        var stripped = false
        for pattern in envelopePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(working.startIndex..<working.endIndex, in: working)
                let replaced = regex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
                if replaced != working {
                    stripped = true
                    working = replaced
                }
            }
        }
        // If streaming is still inside an unclosed `<think>` / `<thinking>` block, hide the in-progress block.
        if allowUnclosed,
           let regex = try? NSRegularExpression(pattern: openMarkerPattern),
           let match = regex.firstMatch(
               in: working,
               range: NSRange(working.startIndex..<working.endIndex, in: working)
           ),
           let range = Range(match.range, in: working) {
            working = String(working[..<range.lowerBound])
            stripped = true
        }

        var trimmed = working.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["```markdown\r\n", "```markdown\n", "```\r\n", "```\n"] {
            if trimmed.hasPrefix(prefix) {
                trimmed = String(trimmed.dropFirst(prefix.count))
                if !allowUnclosed && trimmed.hasSuffix("```") {
                    trimmed = String(trimmed.dropLast(3))
                }
                trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        if allowUnclosed && trimmed.hasSuffix("```") {
            trimmed = String(trimmed.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let hasDangling = containsReasoningMarker(trimmed)
        return Result(
            markdown: trimmed,
            strippedReasoning: stripped,
            hasUnterminatedReasoning: hasDangling
        )
    }

    static func containsReasoningMarker(_ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: anyMarkerPattern) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }
}

/// CJK + Latin aware token estimator & boundary-preserving text chunker for
/// hierarchical Map-Reduce summarization of ultra-long meetings.
enum LLMContextEstimator {
    /// Conservative token estimate: CJK unified ideographs count as ~0.65 tokens/char
    /// (since BPE often uses 1-2 bytes/token depending on tokenizer); Latin/digits/symbols
    /// count as ~0.35 tokens/char.
    static func roughTokenCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var score: Double = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                score += 0.65
            } else {
                score += 0.35
            }
        }
        return max(1, Int(ceil(score)))
    }

    /// Approximate characters fitting cleanly inside `targetTokens` for this text's script mix.
    static func estimatedCharLimit(for text: String, targetTokens: Int) -> Int {
        guard targetTokens > 0, !text.isEmpty else { return 0 }
        let sampleTokens = max(1, roughTokenCount(text))
        let charsPerToken = Double(text.count) / Double(sampleTokens)
        return max(200, Int(Double(targetTokens) * charsPerToken))
    }

    /// Splits `text` into overlapping chunks bounded by `maxTokens`, snapping
    /// cleanly to paragraph breaks, sentence terminators (`。？！.?!`), or spaces.
    static func chunkText(
        _ text: String,
        maxTokens: Int,
        overlapTokens: Int = 120
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxTokens > 0 else { return [] }
        if roughTokenCount(trimmed) <= maxTokens {
            return [trimmed]
        }

        let chars = Array(trimmed)
        let totalChars = chars.count
        let totalTokens = max(1, roughTokenCount(trimmed))
        let charsPerToken = min(3.2, max(1.2, Double(totalChars) / Double(totalTokens)))
        let chunkChars = max(400, Int(Double(maxTokens) * charsPerToken))
        let overlapChars = min(chunkChars / 3, max(0, Int(Double(overlapTokens) * charsPerToken)))

        var chunks: [String] = []
        var start = 0
        while start < totalChars {
            var end = min(start + chunkChars, totalChars)
            if end < totalChars {
                if let boundary = findCleanBoundary(in: chars, start: start, targetEnd: end, minAdvance: max(overlapChars + 80, chunkChars / 3)) {
                    end = boundary
                }
            }
            let slice = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                chunks.append(slice)
            }
            if end >= totalChars { break }
            let nextStart = max(start + 1, end - overlapChars)
            start = nextStart
        }
        return chunks
    }

    private static func findCleanBoundary(
        in chars: [Character],
        start: Int,
        targetEnd: Int,
        minAdvance: Int
    ) -> Int? {
        let minIdx = min(targetEnd, start + minAdvance)
        guard targetEnd > minIdx else { return nil }
        // 1. Prefer newline boundary
        for i in stride(from: targetEnd - 1, through: minIdx, by: -1) {
            if chars[i] == "\n" { return i + 1 }
        }
        // 2. Prefer sentence terminators
        let terminators: Set<Character> = ["。", "？", "！", ".", "?", "!"]
        for i in stride(from: targetEnd - 1, through: minIdx, by: -1) {
            let ch = chars[i]
            if terminators.contains(ch) {
                if ch == "." {
                    let prevDigit = i > start && chars[i - 1].isNumber
                    let nextDigit = i + 1 < targetEnd && chars[i + 1].isNumber
                    if prevDigit && nextDigit { continue }
                }
                return i + 1
            }
        }
        // 3. Space boundary
        for i in stride(from: targetEnd - 1, through: minIdx, by: -1) {
            if chars[i].isWhitespace { return i + 1 }
        }
        return nil
    }
}

/// Parses Ollama `/api/show` JSON metadata for `context_length` and `num_ctx`,
/// falling back to well-known family defaults when metadata omits them.
enum OllamaContextParser {
    static func extractContextLength(fromJSONData data: Data, modelName: String) -> Int? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let modelInfo = json["model_info"] as? [String: Any] {
                for (key, value) in modelInfo where key.hasSuffix(".context_length") {
                    if let num = value as? Int, num >= 512 { return num }
                    if let num = value as? NSNumber, num.intValue >= 512 { return num.intValue }
                }
            }
            if let params = json["parameters"] as? String {
                let pattern = #"(?m)num_ctx\s+(\d+)"#
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: params, range: NSRange(params.startIndex..<params.endIndex, in: params)),
                   let r = Range(match.range(at: 1), in: params),
                   let parsed = Int(params[r]), parsed >= 512 {
                    return parsed
                }
            }
        }
        return fallbackContextLength(for: modelName)
    }

    static func fallbackContextLength(for modelName: String) -> Int? {
        let lower = modelName.lowercased()
        if lower.contains("qwen3") || lower.contains("qwen2.5") { return 32_768 }
        if lower.contains("gemma3") || lower.contains("gemma2") { return 8_192 }
        if lower.contains("llama3.1") || lower.contains("llama3.2") || lower.contains("llama3.3") { return 32_768 }
        if lower.contains("llama") { return 8_192 }
        if lower.contains("deepseek") { return 32_768 }
        if lower.contains("mistral") { return 16_384 }
        return nil
    }
}

/// Summary language presets independent from ASR source language.
enum SummaryLanguageOption: String, CaseIterable, Identifiable, Equatable {
    case auto = "auto"
    case zhHans = "zh-Hans"
    case en = "en"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case es = "es"

    var id: String { rawValue }

    static func from(_ raw: String) -> SummaryLanguageOption {
        SummaryLanguageOption(rawValue: raw) ?? .auto
    }

    func displayName(_ l: L10n) -> String {
        switch self {
        case .auto: return l.isChinese ? "跟随逐字稿主语言" : "Auto (Match Transcript)"
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .fr: return "Français"
        case .de: return "Deutsch"
        case .es: return "Español"
        }
    }

    var promptLanguageName: String {
        switch self {
        case .auto: return "the dominant language of the transcript"
        case .zhHans: return "Simplified Chinese (简体中文)"
        case .en: return "English"
        case .ja: return "Japanese (日本語)"
        case .ko: return "Korean (한국어)"
        case .fr: return "French"
        case .de: return "German"
        case .es: return "Spanish"
        }
    }
}

/// Deterministic weighted dominant-language detector over transcript segments
/// (Pure Foundation, replacing external crate dependencies cleanly).
enum DominantLanguageDetector {
    struct Detection: Equatable {
        let language: SummaryLanguageOption
        let confidence: Double
        let isTie: Bool
    }

    static func detect(segments: [Segment]) -> Detection {
        var counts: [SummaryLanguageOption: Int] = [:]
        for seg in segments {
            let text = seg.text
            for scalar in text.unicodeScalars {
                let v = scalar.value
                if (0x3040...0x30FF).contains(v) {
                    counts[.ja, default: 0] += 2
                } else if (0xAC00...0xD7AF).contains(v) {
                    counts[.ko, default: 0] += 2
                } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                    counts[.zhHans, default: 0] += 2
                } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                    counts[.en, default: 0] += 1
                }
            }
        }
        // If Japanese kana present alongside Hanzi, attribute Hanzi weight to Japanese.
        if (counts[.ja] ?? 0) >= 6, let zh = counts[.zhHans] {
            counts[.ja, default: 0] += zh
            counts[.zhHans] = 0
        }
        let sorted = counts.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let total = sorted.reduce(0) { $0 + $1.value }
        guard total >= 16, let top = sorted.first else {
            return Detection(language: .auto, confidence: 0, isTie: false)
        }
        let conf = Double(top.value) / Double(total)
        let isTie = sorted.count >= 2 && Double(sorted[1].value) >= Double(top.value) * 0.72
        return Detection(language: top.key, confidence: conf, isTie: isTie)
    }
}
