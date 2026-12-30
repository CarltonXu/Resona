import Foundation

enum RecordingManifestError: LocalizedError {
    case invalidTransition(from: RecordingLifecycle, to: RecordingLifecycle)
    case invalidData(URL)

    var errorDescription: String? {
        switch self {
        case let .invalidTransition(from, to):
            return "Invalid recording manifest transition: \(from.rawValue) -> \(to.rawValue)"
        case let .invalidData(url):
            return "Invalid recording manifest: \(url.path)"
        }
    }
}

enum RecordingLifecycle: String, Codable, Equatable {
    case creating
    case recording
    case stopping
    case finalizing
    case completed
    case recoverable
    case failed
}

enum RecordingArtifact: String, Codable, CaseIterable, Hashable {
    case metadata
    case segments
    case markdown
    case systemAudio
    case micAudio
    case embeddings
}

struct RecordingManifest: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let recordingID: String
    var lifecycle: RecordingLifecycle
    var completedArtifacts: Set<RecordingArtifact>
    var updatedAt: Date
    var failureMessage: String?

    init(
        recordingID: String,
        lifecycle: RecordingLifecycle,
        completedArtifacts: Set<RecordingArtifact> = [],
        updatedAt: Date = Date(),
        failureMessage: String? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.recordingID = recordingID
        self.lifecycle = lifecycle
        self.completedArtifacts = completedArtifacts
        self.updatedAt = updatedAt
        self.failureMessage = failureMessage
    }

    func canTransition(to next: RecordingLifecycle) -> Bool {
        if lifecycle == next { return true }
        switch lifecycle {
        case .creating:
            return next == .recording || next == .recoverable || next == .failed
        case .recording:
            return next == .stopping || next == .recoverable || next == .failed
        case .stopping:
            return next == .finalizing || next == .recoverable || next == .failed
        case .finalizing:
            return next == .completed || next == .recoverable || next == .failed
        case .recoverable:
            return next == .stopping || next == .finalizing || next == .completed || next == .failed
        case .failed:
            return next == .recoverable
        case .completed:
            return next == .recoverable
        }
    }

    mutating func transition(to next: RecordingLifecycle) throws {
        guard canTransition(to: next) else {
            throw RecordingManifestError.invalidTransition(from: lifecycle, to: next)
        }
        lifecycle = next
        if next != .recoverable && next != .failed {
            failureMessage = nil
        }
    }
}
