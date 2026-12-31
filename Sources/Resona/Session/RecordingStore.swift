import Darwin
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
    private let protectionLock = NSLock()
    private var protectedDirectories: Set<URL> = []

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

    func protectDirectory(_ directory: URL) {
        let standardized = directory.standardizedFileURL
        protectionLock.lock()
        protectedDirectories.insert(standardized)
        protectionLock.unlock()
    }

    func unprotectDirectory(_ directory: URL) {
        let standardized = directory.standardizedFileURL
        protectionLock.lock()
        protectedDirectories.remove(standardized)
        protectionLock.unlock()
    }

    private func isDirectoryProtected(_ directory: URL) -> Bool {
        let standardized = directory.standardizedFileURL
        protectionLock.lock()
        let protected = protectedDirectories.contains(standardized)
        protectionLock.unlock()
        return protected
    }

    func create(
        kind: RecordingKind,
        title customTitle: String? = nil,
        capturePlan: RecordingCapturePlan? = nil
    ) throws -> (recording: Recording, directory: URL) {
        try create(kind: kind, title: customTitle, capturePlan: capturePlan, protect: false)
    }

    func create(
        kind: RecordingKind,
        title customTitle: String? = nil,
        capturePlan: RecordingCapturePlan? = nil,
        protect: Bool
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
        if protect {
            protectDirectory(directory)
        }
        do {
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
        } catch {
            if protect {
                unprotectDirectory(directory)
            }
            throw error
        }
    }

    /// Ensures an in-flight session folder and its manifest exist on disk
    /// before persisting live or stop-time state, so externally removed
    /// session folders self-heal rather than failing every subsequent save.
    @discardableResult
    func ensureDirectoryAndManifest(
        for recording: Recording,
        in directory: URL,
        lifecycle: RecordingLifecycle,
        capturePlan: RecordingCapturePlan? = nil
    ) throws -> Bool {
        let fm = FileManager.default
        let dirExists = (try? DataStoragePaths.itemType(at: directory)) == .typeDirectory
        let hasManifest = dirExists && manifestExists(in: directory)
        if dirExists && hasManifest {
            return false
        }
        if !dirExists {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if !manifestExists(in: directory) {
            try writeManifest(
                RecordingManifest(
                    recordingID: recording.id,
                    lifecycle: lifecycle,
                    capturePlan: capturePlan
                ),
                in: directory
            )
        }
        return true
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
        if fm.fileExists(atPath: directory.appendingPathComponent("voiceprints.json").path) {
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
    func pruneEmptyInterruptedRecordings(
        excludingDirectories: Set<URL> = [],
        excludingRecordingIDs: Set<String> = [],
        minimumAge: TimeInterval = 0,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        let excludedDirs = Set(excludingDirectories.map(\.standardizedFileURL))
        for directory in recoveryDirectories() {
            let standardized = directory.standardizedFileURL
            guard !excludedDirs.contains(standardized),
                  !isDirectoryProtected(directory) else { continue }
            guard let recording = loadRecording(in: directory), recording.endedAt == nil,
                  !excludingRecordingIDs.contains(recording.id),
                  recording.kind.isLiveCaptureKind, recording.kind != .screenWatch,
                  recording.directoryName == directory.lastPathComponent,
                  minimumAge <= 0 || now.timeIntervalSince(recording.startedAt) >= minimumAge,
                  let segments = readableSegments(in: directory), segments.isEmpty,
                  let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
                  entries.allSatisfy({ isEmptyRecordingArtifact($0, recording: recording) }) else { continue }
            guard !isDirectoryProtected(directory) else { continue }
            try? fm.removeItem(at: directory)
        }
    }

    func readableSegments(in directory: URL) -> [Segment]? {
        let url = directory.appendingPathComponent("segments.json")
        guard (try? DataStoragePaths.itemType(at: url)) == .typeRegular,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder().decode([Segment].self, from: data).sorted { $0.start < $1.start }
    }

    private func recoveryDirectories() -> [URL] {
        let fm = FileManager.default
        return [rootURL, legacyRootURL].flatMap { root -> [URL] in
            guard (try? DataStoragePaths.itemType(at: root)) == .typeDirectory,
                  let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
            return entries.filter { (try? DataStoragePaths.itemType(at: $0)) == .typeDirectory }
        }
    }

    private func isEmptyRecordingArtifact(_ url: URL, recording: Recording) -> Bool {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType else { return false }
        let name = url.lastPathComponent
        if name == RollingCheckpointPolicy.checkpointFolderName {
            return type == .typeDirectory && (try? fm.contentsOfDirectory(atPath: url.path).isEmpty) == true
        }
        guard type == .typeRegular else { return false }
        switch name {
        case "segments.json":
            return true
        case "recording.json", "meeting.json":
            return name == "\(metaBaseName(in: url.deletingLastPathComponent())).json"
                && (try? Data(contentsOf: url)) != nil
        case "recording.md", "meeting.md":
            return name == "\(metaBaseName(in: url.deletingLastPathComponent())).md"
                && (try? String(contentsOf: url, encoding: .utf8)) == markdown(recording: recording, segments: [])
        case Self.manifestFilename:
            return loadManifest(in: url.deletingLastPathComponent())?.lifecycle == .creating
        case "mic.m4a", "mic.wav", "system.m4a", "system.wav":
            return (attributes[.size] as? NSNumber)?.int64Value == 0
        default:
            return false
        }
    }

    /// Find non-empty live recordings left unfinished (`endedAt == nil`) or
    /// carrying unmerged `mic-part*.m4a` or `.checkpoints/*.m4a` files after a crash/force-quit.
    func interruptedRecordingsNeedingRecovery() -> [(recording: Recording, directory: URL, micParts: [URL])] {
        let fm = FileManager.default
        var results: [(Recording, URL, [URL])] = []
        for dir in recoveryDirectories() {
            guard let recording = loadRecording(in: dir), recording.kind.isLiveCaptureKind,
                  recording.directoryName == dir.lastPathComponent,
                  let contents = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let manifest = loadManifest(in: dir)
            let manifestFileExists = manifestExists(in: dir)
            let partNames = contents.filter(Self.isMicPartFilename)
            let ckptDir = RollingCheckpointPolicy.checkpointDirectory(in: dir)
            let ckptNames = (try? fm.contentsOfDirectory(atPath: ckptDir.path)) ?? []
            let hasCheckpoints = ckptNames.contains { $0.hasSuffix(".m4a") }
            let hasOrphanedMerge = contents.contains { name in
                guard let target = Self.legacyMergeTarget(for: name), !contents.contains(target) else { return false }
                return (try? DataStoragePaths.itemType(at: dir.appendingPathComponent(name))) == .typeRegular
            }
            let hasPendingAudioCommit = contents.contains { name in
                (name == FileRecordingRecoveryService.micCommitFilename
                    || FileRecordingRecoveryService.checkpointCommitTarget(for: name) != nil)
                    && (try? DataStoragePaths.itemType(at: dir.appendingPathComponent(name))) == .typeRegular
            }
            let manifestNeedsRecovery: Bool = {
                if manifestFileExists && manifest == nil { return true }
                guard let lifecycle = manifest?.lifecycle else { return false }
                return lifecycle == .creating
                    || lifecycle == .recording
                    || lifecycle == .stopping
                    || lifecycle == .finalizing
                    || lifecycle == .recoverable
            }()
            guard manifestNeedsRecovery || hasOrphanedMerge || hasPendingAudioCommit
                    || InterruptedRecordingRecoveryPolicy.needsRecovery(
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
        return results.sorted { $0.0.startedAt > $1.0.startedAt }
    }

    static func legacyMergeTarget(for filename: String) -> String? {
        if filename == "mic-merged.m4a" { return "mic.m4a" }
        let suffix = "-ckpt-merged.m4a"
        guard filename.hasSuffix(suffix) else { return nil }
        let prefix = String(filename.dropLast(suffix.count))
        return isCheckpointTrack(prefix) ? "\(prefix).m4a" : nil
    }

    private static func isCheckpointTrack(_ prefix: String) -> Bool {
        Track.allCases.contains { $0.rawValue == prefix }
            || isMicPartFilename("\(prefix).m4a")
    }

    static func isMicPartFilename(_ name: String) -> Bool {
        let prefix = "mic-part"
        let suffix = ".m4a"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else {
            return false
        }
        return name.dropFirst(prefix.count).dropLast(suffix.count).utf8.allSatisfy { (48...57).contains($0) }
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
        try transferUserData(from: sourceRoot, to: targetRoot, merging: false)
    }

    static let backupTopLevelDirectories = [
        "recordings", "meetings", "digests", "skills", "agent", "templates"
    ]
    static let backupTopLevelFiles = [
        "voiceprints.json", "glossary-asr.tsv", "library-qa.json", "pet-chat-history.json"
    ]

    /// Lists existing top-level folders & data files in `root` eligible for `.resona` archive export.
    static func presentBackupEntries(in root: URL) -> [String] {
        return (backupTopLevelDirectories + backupTopLevelFiles).filter { name in
            (try? itemType(at: root.appendingPathComponent(name))) != nil
        }
    }

    /// Resolves the root folder inside an unpacked archive (handles direct root or single wrapping folder).
    static func resolveUnpackedBackupRoot(in stagingRoot: URL) -> URL? {
        guard (try? itemType(at: stagingRoot)) == .typeDirectory else { return nil }
        if !presentBackupEntries(in: stagingRoot).isEmpty {
            return stagingRoot
        }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let candidates = children.filter {
            (try? itemType(at: $0)) == .typeDirectory && !presentBackupEntries(in: $0).isEmpty
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// Non-destructively restores content from an unpacked backup folder into `targetRoot`:
    /// existing recording directories are preserved, voiceprint profiles merge by ID,
    /// and glossary rules union without duplicates.
    @discardableResult
    static func mergeBackupData(from backupRoot: URL, to targetRoot: URL) throws -> Int {
        try transferUserData(from: backupRoot, to: targetRoot, merging: true)
    }

    static func exportBackupArchive(from sourceRoot: URL, to destination: URL) throws {
        let fm = FileManager.default
        let root = try canonicalLocation(sourceRoot)
        let entries = try validatedEntries(in: root)
        guard !entries.isEmpty else { throw backupError("No content to back up") }
        let parent = try canonicalLocation(destination.standardizedFileURL.deletingLastPathComponent())
        let output = parent.appendingPathComponent(destination.lastPathComponent)
        for name in backupTopLevelDirectories + backupTopLevelFiles {
            guard !isWithin(output, root.appendingPathComponent(name)) else {
                throw backupError("Cannot export a backup over stored data: \(output.path)")
            }
        }
        if let type = try itemType(at: output), type != .typeRegular {
            throw backupError("Invalid backup destination: \(output.path)")
        }
        let workspace = try temporaryDirectory(in: parent, prefix: "resona-backup")
        defer { removeWorkspace(workspace) }
        let archive = workspace.appendingPathComponent("backup.zip")
        try runArchiveTool("zip", ["-r", "-y", "-q", "-MM", archive.path] + entries, in: root)
        try validateArchiveEntries(in: archive)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        guard rename(archive.path, output.path) == 0 else { throw posixError(at: output) }
    }

    static func importBackupArchive(from archive: URL, to targetRoot: URL) throws -> Int {
        let fm = FileManager.default
        let workspace = try temporaryDirectory(in: fm.temporaryDirectory, prefix: "resona-restore")
        defer { removeWorkspace(workspace) }
        let snapshot = workspace.appendingPathComponent("backup.zip")
        guard try itemType(at: archive) == .typeRegular else {
            throw backupError("Invalid backup file: \(archive.path)")
        }
        try fm.copyItem(at: archive, to: snapshot)
        guard try itemType(at: snapshot) == .typeRegular else {
            throw backupError("Backup changed while being copied: \(archive.path)")
        }
        let staging = workspace.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        try validateArchiveEntries(in: snapshot)
        try runArchiveTool("tar", ["-xkf", snapshot.path, "-C", staging.path,
            "--no-same-owner", "--no-same-permissions", "--no-mac-metadata", "--no-acls",
            "--no-xattrs", "--no-fflags"])
        try validateTree(at: staging)
        guard let root = resolveUnpackedBackupRoot(in: staging) else {
            throw backupError("Invalid backup archive structure")
        }
        return try mergeBackupData(from: root, to: targetRoot)
    }

    private static func validateArchiveEntries(in archive: URL) throws {
        try runArchiveTool("unzip", ["-Z", "-t", archive.path])
        let names = try runArchiveTool("tar", ["-tf", archive.path])
        guard !names.isEmpty else { throw backupError("Empty backup archive") }
        for line in names.split(separator: "\n") {
            guard !line.hasPrefix("/"), !line.contains("\\"),
                  !line.split(separator: "/").contains("..") else {
                throw backupError("Unsafe path in backup: \(line)")
            }
        }
        let details = try runArchiveTool("tar", ["-tvf", archive.path])
        guard details.split(separator: "\n").allSatisfy({ $0.first == "-" || $0.first == "d" }) else {
            throw backupError("Backup contains links or unsupported file types")
        }
    }

    private struct PendingWrite {
        let staged: URL
        let destination: URL
        let original: Data?

        func publish() throws {
            if let original {
                guard try DataStoragePaths.itemType(at: destination) == .typeRegular,
                      try Data(contentsOf: destination) == original else {
                    throw DataStoragePaths.backupError("Storage changed during restore: \(destination.path)")
                }
            }
            let flags = original == nil ? RENAME_EXCL : RENAME_SWAP
            guard renamex_np(staged.path, destination.path, UInt32(flags)) == 0 else {
                throw DataStoragePaths.posixError(at: destination)
            }
        }

        func rollback() throws {
            let flags = original == nil ? RENAME_EXCL : RENAME_SWAP
            guard renamex_np(destination.path, staged.path, UInt32(flags)) == 0 else {
                throw DataStoragePaths.posixError(at: destination)
            }
        }
    }

    private static func transferUserData(from sourceRoot: URL, to targetRoot: URL, merging: Bool) throws -> Int {
        let fm = FileManager.default
        let source = try canonicalLocation(sourceRoot)
        let target = try canonicalLocation(targetRoot)
        if source.path == target.path { return 0 }
        guard !isWithin(source, target), !isWithin(target, source) else {
            throw backupError("Source and destination data folders overlap")
        }
        let entries = try validatedEntries(in: source)
        var created: [URL] = []
        var workspace: URL?
        var published: [PendingWrite] = []
        var preserveWorkspace = false
        var succeeded = false
        defer {
            if let workspace, !preserveWorkspace { removeWorkspace(workspace) }
            if !succeeded {
                for folder in created.reversed() { _ = rmdir(folder.path) }
            }
        }
        try createTargetDirectory(target, created: &created)
        guard !entries.isEmpty else {
            succeeded = true
            return 0
        }
        let staging = try temporaryDirectory(in: target, prefix: "resona-transfer")
        workspace = staging
        var pending: [PendingWrite] = []
        var count = 0

        func stageCopy(_ from: URL, to destination: URL) throws {
            let staged = staging.appendingPathComponent(String(pending.count))
            try fm.copyItem(at: from, to: staged)
            pending.append(PendingWrite(staged: staged, destination: destination, original: nil))
        }

        for name in entries {
            let from = source.appendingPathComponent(name)
            let to = target.appendingPathComponent(name)
            let destinationType = try itemType(at: to)
            if backupTopLevelDirectories.contains(name) {
                guard destinationType == nil || destinationType == .typeDirectory else {
                    throw backupError("Not a storage directory: \(to.path)")
                }
                let children = try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)
                let opposite = name == "recordings" ? "meetings" : name == "meetings" ? "recordings" : nil
                let oppositeRoot = opposite.map { target.appendingPathComponent($0) }
                if let oppositeRoot, let type = try itemType(at: oppositeRoot), type != .typeDirectory {
                    throw backupError("Not a storage directory: \(oppositeRoot.path)")
                }
                let added = try children.filter { child in
                    let childName = child.lastPathComponent
                    if let oppositeRoot, try itemType(at: oppositeRoot.appendingPathComponent(childName)) != nil {
                        return false
                    }
                    return try itemType(at: to.appendingPathComponent(childName)) == nil
                }
                if destinationType == nil {
                    let staged = staging.appendingPathComponent(String(pending.count), isDirectory: true)
                    try fm.createDirectory(at: staged, withIntermediateDirectories: false)
                    for child in added {
                        try fm.copyItem(at: child, to: staged.appendingPathComponent(child.lastPathComponent))
                    }
                    pending.append(PendingWrite(staged: staged, destination: to, original: nil))
                } else {
                    for child in added {
                        try stageCopy(child, to: to.appendingPathComponent(child.lastPathComponent))
                    }
                }
                count += added.count
            } else if merging && name == "voiceprints.json" {
                guard destinationType == nil || destinationType == .typeRegular else {
                    throw backupError("Not a storage file: \(to.path)")
                }
                let incoming = try readVoiceprints(at: from)
                let existing = try destinationType.map { _ in try readVoiceprints(at: to) }
                let ids = Set(existing?.profiles.map(\.id) ?? [])
                let added = incoming.profiles.filter { !ids.contains($0.id) }
                if let existing, added.isEmpty, !existing.legacy { continue }
                let staged = staging.appendingPathComponent(String(pending.count))
                try JSONEncoder().encode((existing?.profiles ?? []) + added).write(to: staged)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
                pending.append(PendingWrite(staged: staged, destination: to, original: existing?.data))
                count += existing == nil ? 1 : added.count
            } else if destinationType == nil {
                try stageCopy(from, to: to)
                count += 1
            } else if merging && name == "glossary-asr.tsv" {
                guard destinationType == .typeRegular else {
                    throw backupError("Not a storage file: \(to.path)")
                }
                let original = try Data(contentsOf: to)
                if let (merged, added) = try mergedGlossary(from: from, original: original) {
                    let staged = staging.appendingPathComponent(String(pending.count))
                    try merged.write(to: staged)
                    pending.append(PendingWrite(staged: staged, destination: to, original: original))
                    count += added
                }
            }
        }

        do {
            for write in pending {
                try write.publish()
                published.append(write)
            }
        } catch {
            var failures: [String] = []
            for write in published.reversed() {
                do { try write.rollback() } catch { failures.append(error.localizedDescription) }
            }
            if !failures.isEmpty {
                preserveWorkspace = true
                throw backupError("\(error.localizedDescription); rollback failed: \(failures.joined(separator: "; ")). Staged data kept at \(staging.path)")
            }
            throw error
        }
        succeeded = true
        return count
    }

    private static func readVoiceprints(at url: URL) throws -> (profiles: [SpeakerProfile], data: Data, legacy: Bool) {
        let data = try Data(contentsOf: url)
        let current = try? JSONDecoder().decode([SpeakerProfile].self, from: data)
        guard let profiles = current ?? (try? RecordingStore.decoder().decode([SpeakerProfile].self, from: data)) else {
            throw backupError("Invalid voiceprint archive: \(url.path)")
        }
        var ids = Set<String>()
        for profile in profiles {
            guard !profile.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(profile.id).inserted, profile.sampleCount > 0,
                  profile.createdAt.timeIntervalSinceReferenceDate.isFinite,
                  profile.updatedAt.timeIntervalSinceReferenceDate.isFinite,
                  !VoiceprintVector.l2Normalize(profile.centroid).isEmpty,
                  profile.samples.map({ samples in
                      !samples.isEmpty && samples.count <= 8 && samples.count <= profile.sampleCount
                          && samples.allSatisfy {
                              $0.count == profile.centroid.count && !VoiceprintVector.l2Normalize($0).isEmpty
                          }
                  }) ?? true else {
                throw backupError("Invalid voiceprint profile in \(url.path)")
            }
        }
        return (profiles, data, current == nil)
    }

    private static func mergedGlossary(from source: URL, original: Data) throws -> (Data, Int)? {
        let incoming = try Data(contentsOf: source)
        guard let existing = String(data: original, encoding: .utf8),
              let candidates = String(data: incoming, encoding: .utf8) else { return nil }
        func lines(_ text: String) -> [String] {
            text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        var seen = Set(lines(existing))
        let added = lines(candidates).filter { seen.insert($0).inserted }
        guard !added.isEmpty else { return nil }
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        return (Data((existing + separator + added.joined(separator: "\n") + "\n").utf8), added.count)
    }

    private static func validatedEntries(in root: URL) throws -> [String] {
        if let type = try itemType(at: root), type != .typeDirectory {
            throw backupError("Not a storage directory: \(root.path)")
        }
        var entries: [String] = []
        for name in backupTopLevelDirectories + backupTopLevelFiles {
            let url = root.appendingPathComponent(name)
            guard let type = try itemType(at: url) else { continue }
            let expected: FileAttributeType = backupTopLevelDirectories.contains(name) ? .typeDirectory : .typeRegular
            guard type == expected else { throw backupError("Invalid storage entry: \(url.path)") }
            try validateTree(at: url)
            if name == "recordings" || name == "meetings" {
                for folder in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    try validateRecordingPath(in: folder)
                }
            }
            entries.append(name)
        }
        return entries
    }

    private static func validateRecordingPath(in folder: URL) throws {
        guard try itemType(at: folder) == .typeDirectory else { return }
        for name in ["recording.json", "meeting.json"] {
            let url = folder.appendingPathComponent(name)
            guard try itemType(at: url) == .typeRegular else { continue }
            let data = try Data(contentsOf: url)
            if let recording = try? RecordingStore.decoder().decode(Recording.self, from: data),
               recording.directoryName != folder.lastPathComponent {
                throw backupError("Recording metadata points outside its own folder: \(url.path)")
            }
        }
    }

    private static func validateTree(at url: URL) throws {
        guard !url.lastPathComponent.contains("\\"),
              !url.lastPathComponent.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw backupError("Unsafe backup filename: \(url.path)")
        }
        switch try itemType(at: url) {
        case .typeRegular:
            return
        case .typeDirectory:
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try validateTree(at: child)
            }
        default:
            throw backupError("Unsupported storage entry: \(url.path)")
        }
    }

    fileprivate static func itemType(at url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private static func canonicalLocation(_ url: URL) throws -> URL {
        let location = url.standardizedFileURL
        if try itemType(at: location) != nil { return location.resolvingSymlinksInPath() }
        let parent = location.deletingLastPathComponent()
        guard parent.path != location.path else { return location }
        return try canonicalLocation(parent).appendingPathComponent(location.lastPathComponent)
    }

    private static func isWithin(_ path: URL, _ root: URL) -> Bool {
        let components = path.pathComponents
        let prefix = root.pathComponents
        return components.count >= prefix.count && zip(components, prefix).allSatisfy {
            $0.0.caseInsensitiveCompare($0.1) == .orderedSame
        }
    }

    private static func createTargetDirectory(_ url: URL, created: inout [URL]) throws {
        if let type = try itemType(at: url) {
            guard type == .typeDirectory else { throw backupError("Not a storage directory: \(url.path)") }
            return
        }
        try createTargetDirectory(url.deletingLastPathComponent(), created: &created)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        created.append(url)
    }

    private static func temporaryDirectory(in parent: URL, prefix: String) throws -> URL {
        let url = parent.appendingPathComponent(".\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    private static func removeWorkspace(_ workspace: URL) {
        let fm = FileManager.default
        do {
            try fm.removeItem(at: workspace)
        } catch {
            func unlockDirectories(in directory: URL) {
                guard (try? itemType(at: directory)) == .typeDirectory else { return }
                _ = chmod(directory.path, 0o700)
                for child in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
                    unlockDirectories(in: child)
                }
            }
            unlockDirectories(in: workspace)
            try? fm.removeItem(at: workspace)
        }
    }

    @discardableResult
    private static func runArchiveTool(_ tool: String, _ arguments: [String], in directory: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/\(tool)")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        for key in ["ZIPOPT", "UNZIP", "UNZIPOPT", "ZIPINFO", "ZIPINFOOPT"] {
            environment.removeValue(forKey: key)
        }
        environment["LC_ALL"] = "en_US.UTF-8"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let message = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw backupError(message.isEmpty ? "\(tool) exit \(process.terminationStatus)" : message)
        }
        return message
    }

    private static func backupError(_ message: String) -> NSError {
        NSError(domain: "ResonaBackup", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func posixError(at url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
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
