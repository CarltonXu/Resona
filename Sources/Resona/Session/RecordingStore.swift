import Foundation

/// Local-first storage for recordings (meetings and voice memos alike):
/// one folder per recording under Application Support, containing WAV
/// track files, recording.json, segments.json, recording.md and,
/// once generated, insight.json.
///
/// Compatibility: v0.3 stored meetings under Resona/meetings with
/// meeting.json / meeting.md. Those folders are read in place (dual-read,
/// no migration move): listing merges both roots, and saving into a
/// legacy folder keeps the legacy file names. New recordings always go
/// to Resona/recordings. SQLite can replace the JSON scan later without
/// changing callers.
final class RecordingStore: RecordingRepository {
    static let manifestFilename = "manifest.json"

    private(set) var rootURL: URL
    private var legacyRootURL: URL

    init() {
        let base = DataStoragePaths.currentRootURL
        self.rootURL = DataStoragePaths.recordingsURL(root: base)
        self.legacyRootURL = DataStoragePaths.legacyMeetingsURL(root: base)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    init(rootURL: URL, legacyRootURL: URL) {
        self.rootURL = rootURL
        self.legacyRootURL = legacyRootURL
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    func updateBaseDirectory(_ baseRoot: URL) {
        rootURL = DataStoragePaths.recordingsURL(root: baseRoot)
        legacyRootURL = DataStoragePaths.legacyMeetingsURL(root: baseRoot)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    // MARK: - Create / save

    func create(
        kind: RecordingKind,
        title customTitle: String? = nil,
        capturePlan: RecordingCapturePlan? = nil
    ) throws -> (recording: Recording, directory: URL) {
        let now = Date()
        let stampFormatter = DateFormatter()
        stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
        var name = stampFormatter.string(from: now)
        var suffix = 2
        while FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent(name).path
        ) {
            name = "\(stampFormatter.string(from: now))-\(suffix)"
            suffix += 1
        }
        let directory = rootURL.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let titleFormatter = DateFormatter()
        titleFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let defaultTitle = "\(titleFormatter.string(from: now)) \(kind.displayName(L10n(mode: "zh")))"
        let recording = Recording(
            id: name,
            kind: kind,
            title: customTitle.flatMap { $0.isEmpty ? nil : $0 } ?? defaultTitle,
            startedAt: now,
            endedAt: nil,
            directoryName: name
        )
        try save(recording: recording, segments: [], in: directory)
        try createManifest(
            for: recording, lifecycle: .creating, capturePlan: capturePlan)
        return (recording, directory)
    }

    func createManifest(
        for recording: Recording,
        lifecycle: RecordingLifecycle,
        completedArtifacts: Set<RecordingArtifact> = [],
        capturePlan: RecordingCapturePlan? = nil,
        failureMessage: String? = nil
    ) throws {
        let directory = directory(for: recording)
        try writeManifest(
            RecordingManifest(
                recordingID: recording.id,
                lifecycle: lifecycle,
                completedArtifacts: completedArtifacts,
                capturePlan: capturePlan,
                failureMessage: failureMessage
            ),
            in: directory
        )
    }

    func manifestExists(in directory: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(Self.manifestFilename).path
        )
    }

    func loadManifest(in directory: URL) -> RecordingManifest? {
        let url = directory.appendingPathComponent(Self.manifestFilename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder().decode(RecordingManifest.self, from: data)
    }

    func updateManifest(
        in directory: URL,
        lifecycle: RecordingLifecycle? = nil,
        completedArtifacts: Set<RecordingArtifact>? = nil,
        capturePlan: RecordingCapturePlan? = nil,
        failureMessage: String? = nil
    ) throws {
        let url = directory.appendingPathComponent(Self.manifestFilename)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url),
              var manifest = try? Self.decoder().decode(RecordingManifest.self, from: data)
        else {
            throw RecordingManifestError.invalidData(url)
        }
        if let lifecycle { try manifest.transition(to: lifecycle) }
        if let completedArtifacts {
            manifest.completedArtifacts.formUnion(completedArtifacts)
        }
        if let capturePlan {
            manifest.capturePlan = capturePlan
        }
        if lifecycle == .completed && !manifest.isComplete() {
            throw RecordingManifestError.incompleteArtifacts(recordingID: manifest.recordingID)
        }
        if let failureMessage {
            manifest.failureMessage = failureMessage
        }
        manifest.updatedAt = Date()
        try writeManifest(manifest, in: directory)
    }

    private func writeManifest(_ manifest: RecordingManifest, in directory: URL) throws {
        try Self.encoder().encode(manifest)
            .write(
                to: directory.appendingPathComponent(Self.manifestFilename),
                options: .atomic
            )
    }

    static func artifactSet(in directory: URL) -> Set<RecordingArtifact> {
        let fm = FileManager.default
        var artifacts = Set<RecordingArtifact>()
        if fm.fileExists(atPath: directory.appendingPathComponent("recording.json").path)
            || fm.fileExists(atPath: directory.appendingPathComponent("meeting.json").path) {
            artifacts.insert(.metadata)
        }
        if fm.fileExists(atPath: directory.appendingPathComponent("segments.json").path) {
            artifacts.insert(.segments)
        }
        if fm.fileExists(atPath: directory.appendingPathComponent("recording.md").path)
            || fm.fileExists(atPath: directory.appendingPathComponent("meeting.md").path) {
            artifacts.insert(.markdown)
        }
        if fm.fileExists(atPath: directory.appendingPathComponent("system.m4a").path) {
            artifacts.insert(.systemAudio)
        }
        if fm.fileExists(atPath: directory.appendingPathComponent("mic.m4a").path) {
            artifacts.insert(.micAudio)
        }
        if fm.fileExists(atPath: directory.appendingPathComponent("voiceprint-embeddings.json").path) {
            artifacts.insert(.embeddings)
        }
        return artifacts
    }

    func artifacts(in directory: URL) -> Set<RecordingArtifact> {
        Self.artifactSet(in: directory)
    }

    func audioFileURL(for track: Track, in directory: URL) -> URL? {
        Self.audioFileURL(for: track, in: directory)
    }

    func interruptedRecordingCandidates() -> [RecordingRecoveryCandidate] {
        interruptedRecordingsNeedingRecovery().map {
            RecordingRecoveryCandidate(
                recording: $0.recording,
                directory: $0.directory,
                micParts: $0.micParts)
        }
    }

    func save(recording: Recording, segments: [Segment], in directory: URL,
              includeMarkdown: Bool = true) throws {
        let encoder = Self.encoder()
        let base = metaBaseName(in: directory)
        try encoder.encode(recording)
            .write(to: directory.appendingPathComponent("\(base).json"), options: .atomic)
        try encoder.encode(segments)
            .write(to: directory.appendingPathComponent("segments.json"), options: .atomic)
        if includeMarkdown {
            try markdown(recording: recording, segments: segments)
                .write(to: directory.appendingPathComponent("\(base).md"),
                       atomically: true, encoding: .utf8)
        }
        if loadManifest(in: directory) != nil {
            try updateManifest(
                in: directory,
                completedArtifacts: includeMarkdown
                    ? [.metadata, .segments, .markdown]
                    : [.metadata, .segments]
            )
        }
    }

    func saveMetadataOnly(recording: Recording, in directory: URL) throws {
        let base = metaBaseName(in: directory)
        try Self.encoder().encode(recording)
            .write(to: directory.appendingPathComponent("\(base).json"), options: .atomic)
        if loadManifest(in: directory) != nil {
            try updateManifest(in: directory, completedArtifacts: [.metadata])
        }
    }

    func saveSegmentsOnly(_ segments: [Segment], in directory: URL) throws {
        try Self.encoder().encode(segments)
            .write(to: directory.appendingPathComponent("segments.json"), options: .atomic)
        if loadManifest(in: directory) != nil {
            try updateManifest(in: directory, completedArtifacts: [.segments])
        }
    }

    func saveInsight(_ insight: Insight, in directory: URL) throws {
        try Self.encoder().encode(insight)
            .write(to: directory.appendingPathComponent("insight.json"), options: .atomic)
    }

    func appendInsight(_ insight: Insight, in directory: URL) throws -> [Insight] {
        var list = loadInsights(in: directory)
        list.insert(insight, at: 0)
        try Self.encoder().encode(list)
            .write(to: directory.appendingPathComponent("insights.json"), options: .atomic)
        try? saveInsight(insight, in: directory)
        return list
    }

    func saveQAs(_ entries: [QAEntry], in directory: URL) throws {
        try Self.encoder().encode(entries)
            .write(to: directory.appendingPathComponent("qa.json"), options: .atomic)
    }

    /// OCR screen-text entries (blueprint §2.9) live in their own
    /// file: older builds simply never read it, and a recording
    /// without any OCR frame carries no extra artifact.
    func saveScreenTexts(_ entries: [ScreenTextEntry], in directory: URL) throws {
        try Self.encoder().encode(entries)
            .write(to: directory.appendingPathComponent("screen-text.json"),
                   options: .atomic)
    }

    func loadScreenTexts(in directory: URL) -> [ScreenTextEntry] {
        let url = directory.appendingPathComponent("screen-text.json")
        guard let data = try? Data(contentsOf: url),
              let entries = try? Self.decoder().decode(
                [ScreenTextEntry].self, from: data)
        else { return [] }
        return entries
    }

    func keyframesDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("keyframes", isDirectory: true)
    }

    func saveVideoKeyframes(_ notes: [VideoKeyframeNote], in directory: URL) throws {
        try Self.encoder().encode(notes)
            .write(to: directory.appendingPathComponent("video-keyframes.json"),
                   options: .atomic)
    }

    func loadVideoKeyframes(in directory: URL) -> [VideoKeyframeNote] {
        let url = directory.appendingPathComponent("video-keyframes.json")
        guard let data = try? Data(contentsOf: url),
              let notes = try? Self.decoder().decode([VideoKeyframeNote].self, from: data)
        else { return [] }
        return notes
    }

    func saveVideoKeyframeImageData(_ jpegData: Data, filename: String, in directory: URL) throws {
        let kfDir = keyframesDirectory(in: directory)
        try FileManager.default.createDirectory(at: kfDir, withIntermediateDirectories: true)
        try jpegData.write(to: kfDir.appendingPathComponent(filename), options: .atomic)
    }

    func saveMinutesMarkdown(_ markdown: String, in directory: URL) throws {
        try markdown.write(
            to: directory.appendingPathComponent("minutes.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    func saveMinutesCache(_ cache: MinutesTranslationCache, in directory: URL) {
        try? Self.encoder().encode(cache)
            .write(to: directory.appendingPathComponent("minutes-cache.json"), options: .atomic)
    }

    func loadMinutesCache(in directory: URL) -> MinutesTranslationCache? {
        let url = directory.appendingPathComponent("minutes-cache.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder().decode(MinutesTranslationCache.self, from: data)
    }

    func removeMinutesCache(in directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("minutes-cache.json"))
    }

    func loadMinutesHistory(in directory: URL) -> [MinutesRevision] {
        let url = directory.appendingPathComponent("minutes-history.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? Self.decoder().decode([MinutesRevision].self, from: data)
        else { return [] }
        return list
    }

    @discardableResult
    func appendMinutesRevision(
        _ markdown: String,
        templateID: String?,
        language: String?,
        note: String?,
        in directory: URL
    ) -> [MinutesRevision] {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return loadMinutesHistory(in: directory) }
        var history = loadMinutesHistory(in: directory)
        if history.first?.markdown.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
            return history
        }
        history.insert(
            MinutesRevision(
                markdown: markdown,
                createdAt: Date(),
                templateID: templateID,
                language: language,
                note: note
            ),
            at: 0
        )
        if history.count > 10 {
            history = Array(history.prefix(10))
        }
        try? Self.encoder().encode(history)
            .write(to: directory.appendingPathComponent("minutes-history.json"), options: .atomic)
        return history
    }

    func saveFocusPrompt(_ focus: String, in directory: URL) {
        let url = directory.appendingPathComponent("minutes-focus.txt")
        let trimmed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? focus.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func loadFocusPrompt(in directory: URL) -> String {
        (try? String(contentsOf: directory.appendingPathComponent("minutes-focus.txt"), encoding: .utf8)) ?? ""
    }

    func saveScratchpad(_ notes: String, in directory: URL) {
        let url = directory.appendingPathComponent("scratchpad.txt")
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? notes.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func loadScratchpad(in directory: URL) -> String {
        (try? String(contentsOf: directory.appendingPathComponent("scratchpad.txt"), encoding: .utf8)) ?? ""
    }

    // MARK: - Load

    func list() -> [Recording] {
        var recordings: [Recording] = []
        for root in [rootURL, legacyRootURL] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil
            ) else { continue }
            for directory in entries {
                if let recording = loadRecording(in: directory) {
                    recordings.append(recording)
                }
            }
        }
        return recordings.sorted { $0.startedAt > $1.startedAt }
    }

    /// Resolve a recording's folder, preferring the current root and
    /// falling back to the legacy meetings root.
    func directory(for recording: Recording) -> URL {
        let current = rootURL.appendingPathComponent(recording.directoryName, isDirectory: true)
        if FileManager.default.fileExists(atPath: current.path) {
            return current
        }
        return legacyRootURL.appendingPathComponent(recording.directoryName, isDirectory: true)
    }

    func loadSegments(in directory: URL) -> [Segment] {
        let url = directory.appendingPathComponent("segments.json")
        guard let data = try? Data(contentsOf: url),
              let segments = try? Self.decoder().decode([Segment].self, from: data)
        else { return [] }
        return segments.sorted { $0.start < $1.start }
    }

    func loadInsight(in directory: URL) -> Insight? {
        loadInsights(in: directory).first
    }

    func loadInsights(in directory: URL) -> [Insight] {
        let historyURL = directory.appendingPathComponent("insights.json")
        if let data = try? Data(contentsOf: historyURL),
           let list = try? Self.decoder().decode([Insight].self, from: data),
           !list.isEmpty {
            return list
        }
        let legacyURL = directory.appendingPathComponent("insight.json")
        if let data = try? Data(contentsOf: legacyURL),
           let single = try? Self.decoder().decode(Insight.self, from: data) {
            return [single]
        }
        return []
    }

    func loadQAs(in directory: URL) -> [QAEntry] {
        let url = directory.appendingPathComponent("qa.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? Self.decoder().decode([QAEntry].self, from: data)
        else { return [] }
        return list
    }

    func loadMinutesMarkdown(in directory: URL) -> String {
        let mdURL = directory.appendingPathComponent("minutes.md")
        if let text = try? String(contentsOf: mdURL, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        let legacyURL = directory.appendingPathComponent("minutes.json")
        if let data = try? Data(contentsOf: legacyURL),
           let m = try? Self.decoder().decode(Minutes.self, from: data) {
            var lines: [String] = []
            if !m.overview.isEmpty { lines.append("> \(m.overview)\n") }
            for topic in m.topics {
                lines.append("## \(topic.title) \(topic.timeRange.isEmpty ? "" : "`\(topic.timeRange)`")")
                if !topic.summary.isEmpty { lines.append(topic.summary) }
                lines.append(contentsOf: topic.bullets.map { "- \($0)" })
                lines.append("")
            }
            if !m.decisions.isEmpty {
                lines.append("## 关键决定")
                lines.append(contentsOf: m.decisions.map { "- \($0)" })
                lines.append("")
            }
            if !m.todos.isEmpty {
                lines.append("## 待办事项")
                lines.append(contentsOf: m.todos.map { "- [ ] \($0)" })
            }
            return lines.joined(separator: "\n")
        }
        return ""
    }

    // MARK: - Manage

    func delete(recording: Recording) throws {
        try FileManager.default.removeItem(at: directory(for: recording))
    }

    /// Resolve a track's audio file URL, preferring `.m4a` and falling back
    /// to legacy `.wav` recordings.
    static func audioFileURL(for track: Track, in directory: URL) -> URL? {
        let fm = FileManager.default
        for ext in ["m4a", "wav"] {
            let url = directory.appendingPathComponent("\(track.rawValue).\(ext)")
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Remove ghost folders left behind when macOS terminates the process
    /// during a first-time TCC permission prompt (endedAt == nil, no
    /// transcript segments, and no real audio frames written).
    func pruneEmptyInterruptedRecordings() {
        let fm = FileManager.default
        for recording in list()
        where recording.endedAt == nil
            && recording.kind != .screenWatch {
            let dir = directory(for: recording)
            guard loadSegments(in: dir).isEmpty else { continue }
            let hasAudioData = Track.allCases.contains { track in
                guard let url = Self.audioFileURL(for: track, in: dir) else { return false }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                let minBytes = url.pathExtension.lowercased() == "m4a" ? 512 : 4096
                return size > minBytes
            }
            let ckptDir = RollingCheckpointPolicy.checkpointDirectory(in: dir)
            let hasCheckpoints = ((try? fm.contentsOfDirectory(at: ckptDir, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .contains { url in
                    url.pathExtension.lowercased() == "m4a"
                        && ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 512
                }
            if !hasAudioData && !hasCheckpoints {
                try? fm.removeItem(at: dir)
            }
        }
    }

    /// Find non-empty live recordings left unfinished (`endedAt == nil`) or
    /// carrying unmerged `mic-part*.m4a` or `.checkpoints/*.m4a` files after a crash/force-quit.
    func interruptedRecordingsNeedingRecovery() -> [(recording: Recording, directory: URL, micParts: [URL])] {
        let fm = FileManager.default
        var results: [(Recording, URL, [URL])] = []
        for recording in list() where recording.kind.isLiveCaptureKind {
            let dir = directory(for: recording)
            let manifest = loadManifest(in: dir)
            let manifestFileExists = manifestExists(in: dir)
            let contents = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            let partNames = contents.filter {
                $0.hasPrefix("mic-part") && $0.hasSuffix(".m4a")
            }
            let ckptDir = RollingCheckpointPolicy.checkpointDirectory(in: dir)
            let ckptNames = (try? fm.contentsOfDirectory(atPath: ckptDir.path)) ?? []
            let hasCheckpoints = ckptNames.contains { $0.hasSuffix(".m4a") }
            let manifestNeedsRecovery: Bool = {
                if manifestFileExists && manifest == nil { return true }
                guard let lifecycle = manifest?.lifecycle else { return false }
                return lifecycle == .creating
                    || lifecycle == .recording
                    || lifecycle == .stopping
                    || lifecycle == .finalizing
                    || lifecycle == .recoverable
            }()
            guard manifestNeedsRecovery || InterruptedRecordingRecoveryPolicy.needsRecovery(
                recording: recording,
                micPartFilenames: partNames,
                hasCheckpoints: hasCheckpoints
            ) else { continue }
            var allMicNames = partNames
            if contents.contains("mic.m4a") {
                allMicNames.append("mic.m4a")
            }
            let sortedURLs = InterruptedRecordingRecoveryPolicy
                .sortMicPartFilenames(allMicNames)
                .map { dir.appendingPathComponent($0) }
            results.append((recording, dir, sortedURLs))
        }
        return results
    }

    /// Total bytes of the library (both roots), for the storage readout.
    func totalBytes() -> Int64 {
        [rootURL, legacyRootURL].reduce(0) { $0 + Self.directoryBytes($1) }
    }

    func bytes(of recording: Recording) -> Int64 {
        Self.directoryBytes(directory(for: recording))
    }

    private static func directoryBytes(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Markdown export

    func markdown(recording: Recording, segments: [Segment],
                  insight: Insight? = nil) -> String {
        // Export primitive; the document builder is pure logic in
        // LibraryCore so the core tests can lock its exact output.
        LibraryMarkdown.document(recording: recording, segments: segments, insight: insight)
    }

    // MARK: - Private

    func loadRecording(in directory: URL) -> Recording? {
        for name in ["recording.json", "meeting.json"] {
            let url = directory.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url),
               let recording = try? Self.decoder().decode(Recording.self, from: data) {
                return recording
            }
        }
        return nil
    }

    nonisolated static func loadVoiceprintEmbeddings(in directory: URL) -> [UUID: [Float]] {
        let url = directory.appendingPathComponent("voiceprints.json")
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: [Float]].self, from: data)
        else { return [:] }
        var out: [UUID: [Float]] = [:]
        out.reserveCapacity(raw.count)
        for (k, v) in raw {
            if let uuid = UUID(uuidString: k) { out[uuid] = v }
        }
        return out
    }

    /// Legacy folders keep meeting.json / meeting.md so nothing on disk
    /// changes shape under the user's feet; everything else is recording.*.
    private func metaBaseName(in directory: URL) -> String {
        let fm = FileManager.default
        let hasLegacy = fm.fileExists(atPath: directory.appendingPathComponent("meeting.json").path)
        let hasCurrent = fm.fileExists(atPath: directory.appendingPathComponent("recording.json").path)
        return hasLegacy && !hasCurrent ? "meeting" : "recording"
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func audioCleanupStats(retentionDays: Int, now: Date = Date()) -> (recordingCount: Int, reclaimableBytes: Int64) {
        let targets = expiredAudioFiles(retentionDays: retentionDays, now: now)
        let bytes = targets.reduce(Int64(0)) { acc, item in
            acc + item.files.reduce(Int64(0)) { fAcc, url in
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                return fAcc + size
            }
        }
        return (targets.count, bytes)
    }

    @discardableResult
    func cleanExpiredAudio(retentionDays: Int, now: Date = Date()) -> (cleanedRecordings: Int, freedBytes: Int64) {
        let fm = FileManager.default
        let targets = expiredAudioFiles(retentionDays: retentionDays, now: now)
        var freed: Int64 = 0
        var cleaned = 0
        for item in targets {
            var anyRemoved = false
            for url in item.files {
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                if (try? fm.removeItem(at: url)) != nil {
                    freed += size
                    anyRemoved = true
                }
            }
            if anyRemoved { cleaned += 1 }
        }
        return (cleaned, freed)
    }

    private func expiredAudioFiles(retentionDays: Int, now: Date) -> [(recording: Recording, files: [URL])] {
        guard retentionDays > 0 else { return [] }
        let fm = FileManager.default
        var results: [(Recording, [URL])] = []
        for rec in list() where AudioRetentionPolicy.isEligibleForAudioCleanup(
            recording: rec, retentionDays: retentionDays, now: now
        ) {
            let dir = directory(for: rec)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let audioURLs = names.compactMap { name -> URL? in
                let lower = name.lowercased()
                let isAudio = (lower.hasSuffix(".m4a") || lower.hasSuffix(".wav"))
                    && (lower.hasPrefix("system") || lower.hasPrefix("mic"))
                return isAudio ? dir.appendingPathComponent(name) : nil
            }
            if !audioURLs.isEmpty {
                results.append((rec, audioURLs))
            }
        }
        return results
    }
}

/// Resolves and migrates the user-configurable local content root
/// (`recordings/`, `meetings/`, `digests/`, `voiceprints.json`, `glossary-asr.tsv`).
/// Heavy downloaded ONNX runtime/models remain under Application Support.
enum DataStoragePaths {
    static let defaultsKey = "dataDirectoryPath"

    static var defaultRootURL: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        return support.appendingPathComponent("Resona", isDirectory: true)
    }

    static func resolveRootURL(customPath: String?) -> URL {
        let trimmed = (customPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultRootURL }
        let expanded = NSString(string: trimmed).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    static var currentRootURL: URL {
        resolveRootURL(customPath: UserDefaults.standard.string(forKey: defaultsKey))
    }

    static func recordingsURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("recordings", isDirectory: true)
    }

    static func legacyMeetingsURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("meetings", isDirectory: true)
    }

    static func digestsURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("digests", isDirectory: true)
    }

    static func voiceprintsURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("voiceprints.json")
    }

    static func userGlossaryURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("glossary-asr.tsv")
    }

    static func skillsURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("skills", isDirectory: true)
    }

    static func agentConfigURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("agent", isDirectory: true)
    }

    static func templatesURL(root: URL = currentRootURL) -> URL {
        root.appendingPathComponent("templates", isDirectory: true)
    }

    static func inspectUserContent(at root: URL) -> (recordingCount: Int, totalBytes: Int64) {
        let tempStore = RecordingStore(
            rootURL: recordingsURL(root: root),
            legacyRootURL: legacyMeetingsURL(root: root)
        )
        return (tempStore.list().count, tempStore.totalBytes())
    }

    /// Copies user content (`recordings/`, `meetings/`, `digests/`, `skills/`, `agent/`,
    /// `voiceprints.json`, `glossary-asr.tsv`) from `sourceRoot` to `targetRoot`
    /// without overwriting existing items in `targetRoot`.
    @discardableResult
    static func migrateUserData(from sourceRoot: URL, to targetRoot: URL) throws -> Int {
        let src = sourceRoot.standardizedFileURL
        let dst = targetRoot.standardizedFileURL
        guard src != dst else { return 0 }
        let fm = FileManager.default
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        var copiedItems = 0

        for subdir in ["recordings", "meetings", "digests", "skills", "agent", "templates"] {
            let srcSub = src.appendingPathComponent(subdir, isDirectory: true)
            guard fm.fileExists(atPath: srcSub.path) else { continue }
            let dstSub = dst.appendingPathComponent(subdir, isDirectory: true)
            try fm.createDirectory(at: dstSub, withIntermediateDirectories: true)
            let children = try fm.contentsOfDirectory(at: srcSub, includingPropertiesForKeys: nil)
            for child in children {
                let targetChild = dstSub.appendingPathComponent(child.lastPathComponent)
                if !fm.fileExists(atPath: targetChild.path) {
                    try fm.copyItem(at: child, to: targetChild)
                    copiedItems += 1
                }
            }
        }

        for filename in [
            "voiceprints.json",
            "glossary-asr.tsv",
            "library-qa.json",
            "pet-chat-history.json",
        ] {
            let srcFile = src.appendingPathComponent(filename)
            guard fm.fileExists(atPath: srcFile.path) else { continue }
            let dstFile = dst.appendingPathComponent(filename)
            if !fm.fileExists(atPath: dstFile.path) {
                try fm.copyItem(at: srcFile, to: dstFile)
                copiedItems += 1
            }
        }
        return copiedItems
    }

    static let backupTopLevelDirectories = [
        "recordings", "meetings", "digests", "skills", "agent", "templates"
    ]
    static let backupTopLevelFiles = [
        "voiceprints.json", "glossary-asr.tsv", "library-qa.json", "pet-chat-history.json"
    ]

    /// Lists existing top-level folders & data files in `root` eligible for `.resona` archive export.
    static func presentBackupEntries(in root: URL) -> [String] {
        let fm = FileManager.default
        return (backupTopLevelDirectories + backupTopLevelFiles).filter { name in
            fm.fileExists(atPath: root.appendingPathComponent(name).path)
        }
    }

    /// Resolves the root folder inside an unpacked archive (handles direct root or single wrapping folder).
    static func resolveUnpackedBackupRoot(in stagingRoot: URL) -> URL? {
        if !presentBackupEntries(in: stagingRoot).isEmpty {
            return stagingRoot
        }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for child in children {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: child.path, isDirectory: &isDir),
               isDir.boolValue,
               !presentBackupEntries(in: child).isEmpty {
                return child
            }
        }
        return nil
    }

    /// Non-destructively restores content from an unpacked backup folder into `targetRoot`:
    /// existing recording directories are preserved, voiceprint profiles merge by ID,
    /// and glossary rules union without duplicates.
    @discardableResult
    static func mergeBackupData(from backupRoot: URL, to targetRoot: URL) throws -> Int {
        let imported = try migrateUserData(from: backupRoot, to: targetRoot)
        let fm = FileManager.default
        var merged = imported

        // Merge missing voiceprint profiles when target voiceprints.json already exists.
        let srcVP = backupRoot.appendingPathComponent("voiceprints.json")
        let dstVP = targetRoot.appendingPathComponent("voiceprints.json")
        if fm.fileExists(atPath: srcVP.path),
           fm.fileExists(atPath: dstVP.path),
           let srcData = try? Data(contentsOf: srcVP),
           let dstData = try? Data(contentsOf: dstVP),
           let srcProfiles = try? RecordingStore.decoder().decode([SpeakerProfile].self, from: srcData),
           var dstProfiles = try? RecordingStore.decoder().decode([SpeakerProfile].self, from: dstData) {
            let existingIDs = Set(dstProfiles.map(\.id))
            let added = srcProfiles.filter { !existingIDs.contains($0.id) }
            if !added.isEmpty {
                dstProfiles.append(contentsOf: added)
                if let encoded = try? RecordingStore.encoder().encode(dstProfiles) {
                    try encoded.write(to: dstVP, options: .atomic)
                    merged += added.count
                }
            }
        }

        // Union glossary-asr.tsv rules without duplicates.
        let srcGlossary = backupRoot.appendingPathComponent("glossary-asr.tsv")
        let dstGlossary = targetRoot.appendingPathComponent("glossary-asr.tsv")
        if fm.fileExists(atPath: srcGlossary.path),
           fm.fileExists(atPath: dstGlossary.path),
           let srcText = try? String(contentsOf: srcGlossary, encoding: .utf8),
           let dstText = try? String(contentsOf: dstGlossary, encoding: .utf8) {
            let existingLines = Set(
                dstText.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
            let newLines = srcText.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !existingLines.contains($0) }
            if !newLines.isEmpty {
                let prefix = dstText.hasSuffix("\n") || dstText.isEmpty ? "" : "\n"
                let combined = dstText + prefix + newLines.joined(separator: "\n") + "\n"
                try combined.write(to: dstGlossary, atomically: true, encoding: .utf8)
                merged += newLines.count
            }
        }
        return merged
    }
}

/// Pure text formatter for sanitized diagnostics reports (never emits secrets or user transcripts).
enum DiagnosticsReportBuilder {
    struct Snapshot {
        var appVersion: String
        var osVersion: String
        var architecture: String
        var dataDirectoryPath: String
        var asrEngineMode: String
        var asrModelFamily: String
        var engineReady: Bool
        var whisperReady: Bool
        var pythonFallbackAvailable: Bool
        var hasMicrophone: Bool
        var micDevices: [String]
        var recordingCount: Int
        var storageFormatted: String
        var saveAudioFiles: Bool
        var autoStopWhenMeetingEnds: Bool
        var proactiveScoutEnabled: Bool
        var screenTextToLLMEnabled: Bool
        var ttsProvider: String
        var skillCount: Int
        var mcpCount: Int
        var recentSetupLogs: [String]
    }

    static func sanitizePath(_ path: String, homeDirectory: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !homeDirectory.isEmpty else { return trimmed }
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        return trimmed
            .replacingOccurrences(of: normalizedHome + "/", with: "~/")
            .replacingOccurrences(of: normalizedHome, with: "~")
    }

    static func format(_ snap: Snapshot, homeDirectory: String) -> String {
        let safePath = sanitizePath(snap.dataDirectoryPath, homeDirectory: homeDirectory)
        var lines: [String] = [
            "Resona Diagnostics Report (Sanitized — zero API keys, zero transcripts)",
            "App Version: \(snap.appVersion)",
            "macOS: \(snap.osVersion) (\(snap.architecture))",
            "Data Root: \(safePath)",
            "Recordings: \(snap.recordingCount) (\(snap.storageFormatted))",
            "ASR Mode: \(snap.asrEngineMode) | Family: \(snap.asrModelFamily)",
            "Readiness: primary=\(snap.engineReady), whisper=\(snap.whisperReady), pythonFallback=\(snap.pythonFallbackAvailable), mic=\(snap.hasMicrophone)",
            "Audio Inputs: \(snap.micDevices.isEmpty ? "none" : snap.micDevices.joined(separator: "; "))",
            "Flags: saveAudio=\(snap.saveAudioFiles), autoStopMeeting=\(snap.autoStopWhenMeetingEnds), scout=\(snap.proactiveScoutEnabled), screenTextLLM=\(snap.screenTextToLLMEnabled), tts=\(snap.ttsProvider)",
            "Extensions: skills=\(snap.skillCount), mcpServers=\(snap.mcpCount)",
            "",
            "--- Recent Setup / Engine Log (sanitized) ---",
        ]
        if snap.recentSetupLogs.isEmpty {
            lines.append("(empty)")
        } else {
            for entry in snap.recentSetupLogs.suffix(120) {
                lines.append(sanitizePath(entry, homeDirectory: homeDirectory))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
