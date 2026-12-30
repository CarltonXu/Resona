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
        let recoveredTitles = await executor(candidates)
        let recovered = Set(recoveredTitles)
        let results = candidates.map { candidate in
            RecordingRecoveryResult(
                recordingID: candidate.recording.id,
                title: candidate.recording.title,
                outcome: recovered.contains(candidate.recording.title)
                    ? .recovered
                    : .recoverable("Recovery did not complete"))
        }
        return RecordingRecoveryReport(results: results)
    }
}
