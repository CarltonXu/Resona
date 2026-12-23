import Combine
import Foundation

/// Domain events emitted by Resona's core capture and transcript pipeline.
/// Independent capability modules ("Tentacles" such as voiceprints, local
/// knowledge RAG, proactive scouts, or pet animations) subscribe here without
/// coupling into `AppState`.
enum ResonaEvent {
    case sessionStarted(recordingID: String, kind: RecordingKind)
    case transcriptCommitted(segments: [Segment], recordingID: String)
    case sessionFinished(recording: Recording, segments: [Segment], directory: URL)
    case tentacleInsightReady(title: String, body: String, recordingID: String)
    case speakerTagged(speakerID: String, name: String)
}

@MainActor
protocol ResonaTentacle: AnyObject {
    var id: String { get }
    func handle(event: ResonaEvent)
}

@MainActor
final class ResonaEventBus {
    let publisher = PassthroughSubject<ResonaEvent, Never>()
    private var tentacles: [ResonaTentacle] = []

    func register(_ tentacle: ResonaTentacle) {
        guard !tentacles.contains(where: { $0.id == tentacle.id }) else { return }
        tentacles.append(tentacle)
    }

    func publish(_ event: ResonaEvent) {
        for tentacle in tentacles {
            tentacle.handle(event: event)
        }
        publisher.send(event)
    }
}
