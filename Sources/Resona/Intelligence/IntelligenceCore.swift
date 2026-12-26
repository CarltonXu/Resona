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

extension AITaskDescriptor {
    static let insight = AITaskDescriptor(id: "insight", scope: .recording)
    static let questionAnswer = AITaskDescriptor(id: "qa", scope: .recording)
    static let minutes = AITaskDescriptor(id: "minutes", scope: .liveSession)
    static let digest = AITaskDescriptor(id: "digest", scope: .library)
    static let copilot = AITaskDescriptor(id: "copilot", scope: .liveSession)
    static let petChat = AITaskDescriptor(id: "petChat", scope: .liveSession)
    static let batchTranslation = AITaskDescriptor(id: "batchTranslation", scope: .recording)

}

enum AITaskRegistry {
    static let all: [AITaskDescriptor] = [
        .insight, .questionAnswer, .minutes, .digest, .copilot, .petChat, .batchTranslation,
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
