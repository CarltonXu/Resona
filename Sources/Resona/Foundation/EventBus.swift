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

/// Event bus with explicit tentacle lifecycle (blueprint §3.4).
///
/// Ownership stays with the composition root / owning store: the bus
/// holds tentacles *weakly*, so a tentacle whose owner released it
/// disappears instead of being kept alive by the bus. Registering an
/// id that already exists *replaces* the previous tentacle — the old
/// bus silently kept the first registration, which is how the
/// proactive Scout and the Copilot ended up as different instances
/// with stale Scouts accumulating per session. `unregister(id:)`
/// removes a tentacle explicitly (e.g. feature disabled); its
/// in-flight work is the tentacle's own responsibility to cancel.
@MainActor
final class ResonaEventBus {
    let publisher = PassthroughSubject<ResonaEvent, Never>()

    private final class WeakTentacle {
        weak var value: ResonaTentacle?
        init(_ value: ResonaTentacle) { self.value = value }
    }

    private var tentacles: [String: WeakTentacle] = [:]
    private var registry = TentacleRegistryState()

    func register(_ tentacle: ResonaTentacle) {
        registry.register(id: tentacle.id)
        tentacles[tentacle.id] = WeakTentacle(tentacle)
    }

    func unregister(id: String) {
        registry.unregister(id: id)
        tentacles[id] = nil
    }

    func isRegistered(id: String) -> Bool {
        prune()
        return tentacles[id]?.value != nil
    }

    func publish(_ event: ResonaEvent) {
        prune()
        // Snapshot first: a handler may register/unregister reentrantly.
        let targets = registry.ids.compactMap { tentacles[$0]?.value }
        for tentacle in targets {
            tentacle.handle(event: event)
        }
        publisher.send(event)
    }

    private func prune() {
        for id in registry.ids where tentacles[id]?.value == nil {
            registry.unregister(id: id)
            tentacles[id] = nil
        }
    }
}
