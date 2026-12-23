import Foundation

/// Pure session-lifecycle rules, kept free of AppKit/SwiftUI so they can be
/// exercised by the standalone core test harness (scripts/run_core_tests.sh).
///
/// A recording session has an identity (`UUID`) minted when capture begins.
/// Every ASR callback is tagged with the identity of the session that owned
/// the engine, so a segment that arrives late — after the user pressed stop,
/// or even after a new session started — can be attributed to its own
/// session instead of leaking into whatever happens to be on screen.
enum SessionLifecycle {
    /// Whether a callback tagged `sessionID` may still mutate live state.
    ///
    /// Accepted while the owning session is starting, recording, paused, or
    /// stopping (finalizing): the tail segment flushed by the engine during
    /// stop belongs to the session and must not be dropped. Rejected once
    /// the session is idle/error, and always rejected for a stale session.
    static func acceptsCallback(
        sessionID: UUID,
        activeSessionID: UUID?,
        state: SessionState
    ) -> Bool {
        guard let activeSessionID, sessionID == activeSessionID else {
            return false
        }
        switch state {
        case .starting, .recording, .paused, .stopping:
            return true
        case .idle, .error:
            return false
        }
    }

    /// Whether stop-finalization may proceed to persist and publish.
    ///
    /// Normal path: the engine reported flush-complete and every callback
    /// it emitted has been applied on the main actor (`inFlight == 0`).
    /// Safety path: `timeout` elapsed — a hung engine/worker must never
    /// wedge the app in `.stopping`; we persist what we have.
    static func shouldFinishFinalizing(
        flushCompleted: Bool,
        inFlight: Int,
        elapsed: TimeInterval,
        timeout: TimeInterval
    ) -> Bool {
        if elapsed >= timeout { return true }
        return flushCompleted && inFlight == 0
    }
}

/// Thread-safe counter of ASR callbacks that have been emitted by an engine
/// but not yet applied on the main actor, plus the engine's flush-complete
/// signal. Engine callbacks arrive on arbitrary queues; `enter`/`leave`/
/// `markFlushComplete` may be called from any thread.
final class CallbackDrainGate: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlightCount = 0
    private var flushCompletedFlag = false

    func reset() {
        lock.lock()
        inFlightCount = 0
        flushCompletedFlag = false
        lock.unlock()
    }

    func enter() {
        lock.lock()
        inFlightCount += 1
        lock.unlock()
    }

    func leave() {
        lock.lock()
        inFlightCount = max(0, inFlightCount - 1)
        lock.unlock()
    }

    func markFlushComplete() {
        lock.lock()
        flushCompletedFlag = true
        lock.unlock()
    }

    var snapshot: (flushCompleted: Bool, inFlight: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (flushCompletedFlag, inFlightCount)
    }
}
