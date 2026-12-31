import Foundation

struct RecordingRecoveryCandidate {
    let recording: Recording
    let directory: URL
    let micParts: [URL]
}

enum RecordingRecoveryOutcome: Equatable {
    case recovered
    case recoverable(String)
}

struct RecordingRecoveryResult {
    let recordingID: String
    let title: String
    let outcome: RecordingRecoveryOutcome
}

struct RecordingRecoveryReport {
    let results: [RecordingRecoveryResult]

    var recoveredTitles: [String] {
        results.compactMap { result in
            guard result.outcome == .recovered else { return nil }
            return result.title
        }
    }

    var recoveredItems: [(id: String, title: String)] {
        results.compactMap { result in
            guard result.outcome == .recovered else { return nil }
            return (result.recordingID, result.title)
        }
    }
}

/// Boundary for interrupted-recording discovery and result aggregation.
/// The existing audio rescue algorithm remains in `SessionStore+Recovery`
/// for this first extraction slice; callers can migrate it through the
/// executor seam without changing the folder format or recovery behavior.
protocol RecordingRecoveryService: AnyObject {
    func discoverCandidates() -> [RecordingRecoveryCandidate]
    func recoverAll(
        using executor: @escaping ([RecordingRecoveryCandidate]) async -> [String]
    ) async -> RecordingRecoveryReport
}

final class FileRecordingRecoveryService: RecordingRecoveryService {
    static let micCommitFilename = ".mic.m4a.micParts.json"

    static func checkpointCommitTarget(for filename: String) -> String? {
        let suffix = ".m4a.checkpoints.json"
        guard filename.hasPrefix("."), filename.hasSuffix(suffix), filename.count > suffix.count + 1 else {
            return nil
        }
        let prefix = filename.dropFirst().dropLast(suffix.count)
        return RecordingStore.legacyMergeTarget(for: "\(prefix)-ckpt-merged.m4a")
    }

    private let repository: RecordingRepository

    init(repository: RecordingRepository) {
        self.repository = repository
    }

    func discoverCandidates() -> [RecordingRecoveryCandidate] {
        repository.interruptedRecordingCandidates()
    }

    func recoverAll(
        using executor: @escaping ([RecordingRecoveryCandidate]) async -> [String]
    ) async -> RecordingRecoveryReport {
        let candidates = discoverCandidates()
        guard !candidates.isEmpty, !Task.isCancelled else {
            return RecordingRecoveryReport(results: [])
        }
        let recoveredIDs = Set(await executor(candidates))
        let results = candidates.map { candidate in
            let outcome: RecordingRecoveryOutcome
            if recoveredIDs.contains(candidate.recording.id) {
                outcome = .recovered
            } else {
                let reason = repository.loadManifest(in: candidate.directory)?.failureMessage
                outcome = .recoverable(reason ?? "Recovery did not complete")
            }
            return RecordingRecoveryResult(
                recordingID: candidate.recording.id,
                title: candidate.recording.title,
                outcome: outcome)
        }
        return RecordingRecoveryReport(results: results)
    }
}
