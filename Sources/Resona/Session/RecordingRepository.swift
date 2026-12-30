import Foundation

/// Stable persistence boundary for recording folders.
///
/// Implementations own the on-disk layout. Callers should use this protocol
/// instead of assuming whether a recording lives under `recordings/` or the
/// legacy `meetings/` root, or which metadata filename is in use.
protocol RecordingRepository: AnyObject {
    func create(
        kind: RecordingKind,
        title customTitle: String?,
        capturePlan: RecordingCapturePlan?
    ) throws -> (recording: Recording, directory: URL)

    func list() -> [Recording]
    func directory(for recording: Recording) -> URL
    func delete(recording: Recording) throws
    func totalBytes() -> Int64
    func bytes(of recording: Recording) -> Int64

    func save(
        recording: Recording,
        segments: [Segment],
        in directory: URL,
        includeMarkdown: Bool
    ) throws
    func saveMetadataOnly(recording: Recording, in directory: URL) throws
    func saveSegmentsOnly(_ segments: [Segment], in directory: URL) throws
    func loadRecording(in directory: URL) -> Recording?
    func loadSegments(in directory: URL) -> [Segment]

    func createManifest(
        for recording: Recording,
        lifecycle: RecordingLifecycle,
        completedArtifacts: Set<RecordingArtifact>,
        capturePlan: RecordingCapturePlan?,
        failureMessage: String?
    ) throws
    func manifestExists(in directory: URL) -> Bool
    func loadManifest(in directory: URL) -> RecordingManifest?
    func updateManifest(
        in directory: URL,
        lifecycle: RecordingLifecycle?,
        completedArtifacts: Set<RecordingArtifact>?,
        capturePlan: RecordingCapturePlan?,
        failureMessage: String?
    ) throws
    func artifacts(in directory: URL) -> Set<RecordingArtifact>

    func loadInsight(in directory: URL) -> Insight?
    func loadInsights(in directory: URL) -> [Insight]
    func loadQAs(in directory: URL) -> [QAEntry]
    func loadMinutesMarkdown(in directory: URL) -> String
    func loadScratchpad(in directory: URL) -> String
    func loadScreenTexts(in directory: URL) -> [ScreenTextEntry]

    func audioFileURL(for track: Track, in directory: URL) -> URL?
    func interruptedRecordingCandidates() -> [RecordingRecoveryCandidate]
}

extension RecordingRepository {
    func create(
        kind: RecordingKind,
        title customTitle: String? = nil,
        capturePlan: RecordingCapturePlan? = nil
    ) throws -> (recording: Recording, directory: URL) {
        try create(kind: kind, title: customTitle, capturePlan: capturePlan)
    }

    func save(
        recording: Recording,
        segments: [Segment],
        in directory: URL,
        includeMarkdown: Bool = true
    ) throws {
        try save(
            recording: recording,
            segments: segments,
            in: directory,
            includeMarkdown: includeMarkdown
        )
    }

    func createManifest(
        for recording: Recording,
        lifecycle: RecordingLifecycle,
        completedArtifacts: Set<RecordingArtifact> = [],
        capturePlan: RecordingCapturePlan? = nil,
        failureMessage: String? = nil
    ) throws {
        try createManifest(
            for: recording,
            lifecycle: lifecycle,
            completedArtifacts: completedArtifacts,
            capturePlan: capturePlan,
            failureMessage: failureMessage
        )
    }

    func updateManifest(
        in directory: URL,
        lifecycle: RecordingLifecycle? = nil,
        completedArtifacts: Set<RecordingArtifact>? = nil,
        capturePlan: RecordingCapturePlan? = nil,
        failureMessage: String? = nil
    ) throws {
        try updateManifest(
            in: directory,
            lifecycle: lifecycle,
            completedArtifacts: completedArtifacts,
            capturePlan: capturePlan,
            failureMessage: failureMessage
        )
    }
}
