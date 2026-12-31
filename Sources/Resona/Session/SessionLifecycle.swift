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

    /// Trims trailing sentence punctuation from nested error descriptions so
    /// localized templates such as `"saving failed: %@."` never emit `..`.
    static func normalizedFailureDetail(_ detail: String) -> String {
        var trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "." || last == "。" {
            trimmed.removeLast()
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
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

struct LivePersistenceSchedule {
    struct Ticket: Equatable {
        let sessionID: UUID
        let id = UUID()
    }

    enum Action: Equatable {
        case discard
        case sleep(until: ContinuousClock.Instant)
        case save
    }

    private struct Pending {
        let ticket: Ticket
        let hardDeadline: ContinuousClock.Instant
        var deadline: ContinuousClock.Instant
    }

    private let debounce: Duration = .seconds(2)
    private let maximumDelay: Duration = .seconds(5)
    private var pending: Pending?

    mutating func schedule(
        sessionID: UUID?, state: SessionState, now: ContinuousClock.Instant
    ) -> Ticket? {
        guard let sessionID, SessionPolicy.isActive(state) else { return nil }
        if var current = pending, current.ticket.sessionID == sessionID {
            if now < current.deadline {
                current.deadline = min(now + debounce, current.hardDeadline)
                pending = current
            }
            return nil
        }
        let ticket = Ticket(sessionID: sessionID)
        pending = Pending(ticket: ticket, hardDeadline: now + maximumDelay, deadline: now + debounce)
        return ticket
    }

    mutating func action(
        for ticket: Ticket, activeSessionID: UUID?, state: SessionState, now: ContinuousClock.Instant
    ) -> Action {
        guard let pending, pending.ticket == ticket,
              ticket.sessionID == activeSessionID, SessionPolicy.isActive(state) else { return .discard }
        guard now >= pending.deadline else { return .sleep(until: pending.deadline) }
        self.pending = nil
        return .save
    }

    mutating func cancel() {
        pending = nil
    }
}
