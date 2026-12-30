import Foundation

final class FakeSessionASR {
    private(set) var isRunning = false
    private var callback: ((Segment) -> Void)?
    private var flushCompletion: (() -> Void)?

    func start(onSegment: @escaping (Segment) -> Void,
               onFlushComplete: @escaping () -> Void) {
        isRunning = true
        callback = onSegment
        flushCompletion = onFlushComplete
    }

    func pause() {
        isRunning = false
    }

    func resume() {
        isRunning = true
    }

    func emit(_ segment: Segment) {
        guard isRunning else { return }
        callback?(segment)
    }

    func emitTail(_ segment: Segment, afterPause: Bool = false) {
        if afterPause { isRunning = true }
        callback?(segment)
    }

    func requestFlush() {
        isRunning = false
    }

    func completeFlush() {
        flushCompletion?()
    }
}

final class FakeSessionAudioFinalizer {
    var shouldFail = false
    private(set) var finalizeCount = 0

    func finalize() throws {
        finalizeCount += 1
        if shouldFail { throw FakeSessionError.audioFinalizationFailed }
    }
}

final class FakeSessionPersistence {
    enum State: Equatable {
        case none
        case recoverable
        case completed
    }

    var shouldFail = false
    private(set) var state: State = .none
    private(set) var savedSegments: [Segment] = []

    func save(segments: [Segment]) throws {
        if shouldFail { throw FakeSessionError.persistenceFailed }
        savedSegments = segments
        state = .completed
    }

    func markRecoverable() {
        state = .recoverable
    }
}

enum FakeSessionError: Error, Equatable {
    case audioFinalizationFailed
    case persistenceFailed
}

final class SessionLifecycleIntegrationHarness {
    private(set) var state: SessionState = .idle
    private(set) var activeSessionID: UUID?
    private(set) var segments: [Segment] = []
    private(set) var lifecycle: RecordingLifecycle?

    let asr = FakeSessionASR()
    let audioFinalizer = FakeSessionAudioFinalizer()
    let persistence = FakeSessionPersistence()
    private let drainGate = CallbackDrainGate()
    private var deferredSegments: [Segment] = []

    func start() {
        precondition(state == .idle || SessionPolicy.isError(state))
        let sessionID = UUID()
        activeSessionID = sessionID
        state = .starting
        lifecycle = .creating
        drainGate.reset()
        asr.start(
            onSegment: { [weak self] segment in self?.receive(segment) },
            onFlushComplete: { [weak self] in self?.flushCompleted() }
        )
        state = .recording
        lifecycle = .recording
    }

    func pause() {
        guard SessionPolicy.canPause(state) else { return }
        state = .paused
        asr.pause()
    }

    func resume() {
        guard SessionPolicy.canResume(state) else { return }
        state = .recording
        asr.resume()
    }

    func emit(_ segment: Segment) {
        asr.emit(segment)
    }

    func emitDeferredTail(_ segment: Segment) {
        drainGate.enter()
        deferredSegments.append(segment)
    }

    func deliverDeferredTail() {
        guard !deferredSegments.isEmpty else { return }
        let pending = deferredSegments.removeFirst()
        receive(pending, alreadyEntered: true)
    }

    func stop() {
        guard SessionPolicy.canStop(state), activeSessionID != nil else { return }
        state = .stopping
        lifecycle = .stopping
        asr.requestFlush()
    }

    func completeFlush() {
        asr.completeFlush()
    }

    func retryFinalization() {
        guard state == .error("persistence") || state == .error("audio") else { return }
        state = .stopping
        lifecycle = .stopping
        tryFinish()
    }

    private func receive(_ segment: Segment, alreadyEntered: Bool = false) {
        guard let sessionID = activeSessionID else {
            if alreadyEntered { drainGate.leave() }
            return
        }
        if !alreadyEntered { drainGate.enter() }
        if SessionLifecycle.acceptsCallback(
            sessionID: sessionID, activeSessionID: activeSessionID, state: state
        ) {
            segments.append(segment)
        }
        drainGate.leave()
        tryFinish()
    }

    private func flushCompleted() {
        drainGate.markFlushComplete()
        lifecycle = .finalizing
        tryFinish()
    }

    private func tryFinish() {
        guard state == .stopping else { return }
        let snapshot = drainGate.snapshot
        guard SessionLifecycle.shouldFinishFinalizing(
            flushCompleted: snapshot.flushCompleted,
            inFlight: snapshot.inFlight,
            elapsed: 0,
            timeout: 10
        ) else { return }
        do {
            try audioFinalizer.finalize()
            try persistence.save(segments: segments)
            lifecycle = .completed
            state = .idle
            activeSessionID = nil
        } catch FakeSessionError.audioFinalizationFailed {
            lifecycle = .recoverable
            persistence.markRecoverable()
            state = .error("audio")
        } catch {
            lifecycle = .recoverable
            persistence.markRecoverable()
            state = .error("persistence")
        }
    }
}
