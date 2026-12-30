import Foundation

enum RecordingManifestError: LocalizedError {
    case invalidTransition(from: RecordingLifecycle, to: RecordingLifecycle)
    case invalidData(URL)
    case incompleteArtifacts(recordingID: String)

    var errorDescription: String? {
        switch self {
        case let .invalidTransition(from, to):
            return "Invalid recording manifest transition: \(from.rawValue) -> \(to.rawValue)"
        case let .invalidData(url):
            return "Invalid recording manifest: \(url.path)"
        case let .incompleteArtifacts(recordingID):
            return "Recording manifest is incomplete: \(recordingID)"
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

struct RecordingCapturePlan: Codable, Equatable {
    let capturesSystemAudio: Bool
    let capturesMicrophone: Bool
    let savesAudioFiles: Bool
    let voiceprintEnabled: Bool

    init(
        capturesSystemAudio: Bool,
        capturesMicrophone: Bool,
        savesAudioFiles: Bool,
        voiceprintEnabled: Bool
    ) {
        self.capturesSystemAudio = capturesSystemAudio
        self.capturesMicrophone = capturesMicrophone
        self.savesAudioFiles = savesAudioFiles
        self.voiceprintEnabled = voiceprintEnabled
    }

    var requiredArtifacts: Set<RecordingArtifact> {
        var artifacts: Set<RecordingArtifact> = [.metadata, .segments, .markdown]
        if savesAudioFiles {
            if capturesSystemAudio { artifacts.insert(.systemAudio) }
            if capturesMicrophone { artifacts.insert(.micAudio) }
        }
        return artifacts
    }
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
    var capturePlan: RecordingCapturePlan?
    var updatedAt: Date
    var failureMessage: String?

    init(
        recordingID: String,
        lifecycle: RecordingLifecycle,
        completedArtifacts: Set<RecordingArtifact> = [],
        capturePlan: RecordingCapturePlan? = nil,
        updatedAt: Date = Date(),
        failureMessage: String? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.recordingID = recordingID
        self.lifecycle = lifecycle
        self.completedArtifacts = completedArtifacts
        self.capturePlan = capturePlan
        self.updatedAt = updatedAt
        self.failureMessage = failureMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        recordingID = try container.decode(String.self, forKey: .recordingID)
        lifecycle = try container.decode(RecordingLifecycle.self, forKey: .lifecycle)
        completedArtifacts = try container.decodeIfPresent(
            Set<RecordingArtifact>.self, forKey: .completedArtifacts) ?? []
        capturePlan = try container.decodeIfPresent(
            RecordingCapturePlan.self, forKey: .capturePlan)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        failureMessage = try container.decodeIfPresent(String.self, forKey: .failureMessage)
    }

    var requiredArtifacts: Set<RecordingArtifact> {
        capturePlan?.requiredArtifacts ?? [.metadata, .segments, .markdown]
    }

    func isComplete(with artifacts: Set<RecordingArtifact>? = nil) -> Bool {
        (artifacts ?? completedArtifacts).isSuperset(of: requiredArtifacts)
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
