import Foundation

// Standalone characterization tests for Resona's pure core logic.
// Run via scripts/run_core_tests.sh (swiftc, no XCTest, no SwiftPM
// test target — the app target's linker flags make a test bundle risky).
// Exits non-zero and names the failing case on the first failure batch.

var failures: [String] = []
var checks = 0

func check(_ condition: Bool, _ name: String) {
    checks += 1
    if !condition {
        failures.append(name)
        print("FAIL: \(name)")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    checks += 1
    if actual != expected {
        failures.append(name)
        print("FAIL: \(name) — expected \(expected), got \(actual)")
    }
}

func partial(_ text: String, track: Track = .mic, start: Double = 0, end: Double = 7) -> Segment {
    Segment(track: track, start: start, end: end, language: "zh",
            rawText: text, text: text, isPartial: true)
}

func final(_ text: String, track: Track = .mic, start: Double = 0, end: Double = 7) -> Segment {
    Segment(track: track, start: start, end: end, language: "zh",
            rawText: text, text: text, isPartial: false)
}

// MARK: - P0-1: Chinese multi-sentence partials must not repeat commits

do {
    let tracker = PartialCommitTracker()
    // Frame 1: first sentence complete, second in progress. Not yet stable.
    var result = tracker.processPartial(partial("今天我们讨论容灾方案。接下来看"))
    checkEqual(result.newlyCommitted.map { $0.text }, [], "zh frame1 no early commit")
    // Frame 2: first sentence stable across frames -> commit exactly once.
    result = tracker.processPartial(partial("今天我们讨论容灾方案。接下来看演练"))
    checkEqual(result.newlyCommitted.map { $0.text }, ["今天我们讨论容灾方案。"],
               "zh frame2 commits first sentence once")
    checkEqual(result.remainingPartial?.text, "接下来看演练", "zh frame2 remainder")
    // Frame 3 (the old bug): Chinese has no space after 。 — the committed
    // sentence must not be committed again.
    result = tracker.processPartial(partial("今天我们讨论容灾方案。接下来看演练结果。"))
    checkEqual(result.newlyCommitted.map { $0.text }, [], "zh frame3 no duplicate commit")
    // Frame 4: second sentence stable and speaker moved past it.
    result = tracker.processPartial(partial("今天我们讨论容灾方案。接下来看演练结果。最后确认时间"))
    checkEqual(result.newlyCommitted.map { $0.text }, ["接下来看演练结果。"],
               "zh frame4 commits second sentence")
    // Final: only the tail remains, nothing duplicated.
    let tail = tracker.processFinal(final("今天我们讨论容灾方案。接下来看演练结果。最后确认时间。"))
    checkEqual(tail.map { $0.text }, ["最后确认时间。"], "zh final keeps only tail")
}

do {
    // Final identical to what was early-committed -> nothing left.
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("第一句话已经说完了。第二句"))
    let committed = tracker.processPartial(partial("第一句话已经说完了。第二句话也说完了。"))
    checkEqual(committed.newlyCommitted.count, 1, "zh exact-final setup commit")
    let tail = tracker.processFinal(final("第一句话已经说完了。第二句话也说完了。"))
    checkEqual(tail.map { $0.text }, ["第二句话也说完了。"], "zh exact-final tail")
}

// MARK: - English with spaces

do {
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("We need a failover drill. Next we"))
    var result = tracker.processPartial(partial("We need a failover drill. Next we check"))
    checkEqual(result.newlyCommitted.map { $0.text }, ["We need a failover drill."],
               "en commits first sentence")
    checkEqual(result.remainingPartial?.text, "Next we check", "en remainder trimmed")
    result = tracker.processPartial(partial("We need a failover drill. Next we check RTO."))
    checkEqual(result.newlyCommitted.map { $0.text }, [], "en no duplicate commit")
    let tail = tracker.processFinal(final("We need a failover drill. Next we check RTO."))
    checkEqual(tail.map { $0.text }, ["Next we check RTO."], "en final tail")
}

// MARK: - ASR revises already-committed text

do {
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来"))
    let committed = tracker.processPartial(partial("今天讨论容灾方案。接下来看"))
    checkEqual(committed.newlyCommitted.count, 1, "revision setup commit")
    // ASR rewrites the committed sentence (方案 -> 计划) and continues.
    var result = tracker.processPartial(partial("今天讨论容灾计划。接下来看演练。"))
    checkEqual(result.newlyCommitted.map { $0.text }, [],
               "revision: no re-commit of revised sentence")
    result = tracker.processPartial(partial("今天讨论容灾计划。接下来看演练结果。还有第三句"))
    checkEqual(result.newlyCommitted.map { $0.text }, [],
               "revision: early commit suppressed for this utterance")
    // Final dedupes by sentence position; tail sentences survive.
    let tail = tracker.processFinal(final("今天讨论容灾计划。接下来看演练结果。还有第三句。"))
    checkEqual(tail.map { $0.text }, ["接下来看演练结果。", "还有第三句。"],
               "revision: final keeps uncommitted sentences")
}

// MARK: - ASR revision changes sentence count (split / merge / insert)

do {
    // Split: committed sentence gains an internal boundary.
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看"))
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练"))
    let result = tracker.processPartial(partial("今天讨论。容灾方案。接下来看演练。"))
    checkEqual(result.newlyCommitted.map { $0.text }, [], "split revision: no duplicate")
    let tail = tracker.processFinal(final("今天讨论。容灾方案。接下来看演练。"))
    checkEqual(tail.map { $0.text }, ["接下来看演练。"], "split revision: final tail only")
}

do {
    // Merge: boundary after committed sentence disappears.
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看"))
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练"))
    let tail = tracker.processFinal(final("今天讨论容灾方案接下来看演练。还有第三句。"))
    checkEqual(tail.map { $0.text }, ["接下来看演练。", "还有第三句。"],
               "merge revision: uncommitted content not swallowed")
}

do {
    // Insertion before committed text: inserted sentence is dropped,
    // committed sentence must not repeat.
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看"))
    _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练"))
    let tail = tracker.processFinal(final("先说背景介绍。今天讨论容灾方案。接下来看演练。"))
    checkEqual(tail.map { $0.text }, ["接下来看演练。"],
               "insertion revision: committed not duplicated")
}

do {
    // Insertion whose text contains the committed sentence mid-sentence:
    // cursor must align at the real boundary, not inside the insertion.
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("看演练了。接下来"))
    _ = tracker.processPartial(partial("看演练了。接下来确认"))
    let tail = tracker.processFinal(final("先看演练了安排。今天看演练了。接下来确认。"))
    // No boundary-aligned match exists, so sentence-count fallback applies:
    // no fragments, at worst the revised committed sentence reappears once.
    checkEqual(tail.map { $0.text }, ["今天看演练了。", "接下来确认。"],
               "insertion containing committed text: no fragments")
}

// MARK: - Guards: single sentence, empty, decimals, per-track isolation

do {
    let tracker = PartialCommitTracker()
    var result = tracker.processPartial(partial("只有一句话。"))
    checkEqual(result.newlyCommitted.count, 0, "single complete sentence not early-committed")
    result = tracker.processPartial(partial("只有一句话。"))
    checkEqual(result.newlyCommitted.count, 0, "single sentence stays uncommitted")
    checkEqual(tracker.processFinal(final("只有一句话。")).map { $0.text },
               ["只有一句话。"], "single sentence final")

    let empty = tracker.processPartial(partial("   "))
    check(empty.newlyCommitted.isEmpty && empty.remainingPartial == nil, "empty partial")
    checkEqual(tracker.processFinal(final("")).count, 0, "empty final")

    // Decimal points must not split sentences.
    let split = TranscriptSplitter.splitSentences(from: final("版本是3.5版。已经发布了。"))
    checkEqual(split.map { $0.text }, ["版本是3.5版。", "已经发布了。"], "decimal not split")
}

do {
    // Tracks are independent cursors.
    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partial("系统声音第一句。继续", track: .system))
    _ = tracker.processPartial(partial("麦克风第一句。继续", track: .mic))
    let sys = tracker.processPartial(partial("系统声音第一句。继续说", track: .system))
    let mic = tracker.processPartial(partial("麦克风第一句。继续说", track: .mic))
    checkEqual(sys.newlyCommitted.map { $0.text }, ["系统声音第一句。"], "system track commit")
    checkEqual(mic.newlyCommitted.map { $0.text }, ["麦克风第一句。"], "mic track commit")
    tracker.reset()
    let afterReset = tracker.processFinal(final("系统声音第一句。继续说。", track: .system))
    checkEqual(afterReset.count, 2, "reset clears cursor")
}

// MARK: - Session lifecycle rules (P0-2 pure logic)

do {
    let session = UUID()
    let other = UUID()
    check(SessionLifecycle.acceptsCallback(sessionID: session, activeSessionID: session, state: .recording),
          "lifecycle: recording accepts own callback")
    check(SessionLifecycle.acceptsCallback(sessionID: session, activeSessionID: session, state: .stopping),
          "lifecycle: stopping accepts tail callback")
    check(!SessionLifecycle.acceptsCallback(sessionID: other, activeSessionID: session, state: .recording),
          "lifecycle: stale session rejected")
    check(!SessionLifecycle.acceptsCallback(sessionID: session, activeSessionID: nil, state: .idle),
          "lifecycle: idle rejects")
    check(!SessionLifecycle.acceptsCallback(sessionID: session, activeSessionID: session, state: .idle),
          "lifecycle: finished session rejects late callback")

    check(!SessionLifecycle.shouldFinishFinalizing(flushCompleted: false, inFlight: 0, elapsed: 0.1, timeout: 3),
          "finalize: waits for flush")
    check(!SessionLifecycle.shouldFinishFinalizing(flushCompleted: true, inFlight: 2, elapsed: 0.1, timeout: 3),
          "finalize: waits for callback drain")
    check(SessionLifecycle.shouldFinishFinalizing(flushCompleted: true, inFlight: 0, elapsed: 0.1, timeout: 3),
          "finalize: flush + drained proceeds")
    check(SessionLifecycle.shouldFinishFinalizing(flushCompleted: false, inFlight: 5, elapsed: 3.0, timeout: 3),
          "finalize: timeout never wedges")

    let gate = CallbackDrainGate()
    gate.enter(); gate.enter(); gate.leave()
    checkEqual(gate.snapshot.inFlight, 1, "gate counts in-flight")
    check(!gate.snapshot.flushCompleted, "gate flush initially false")
    gate.markFlushComplete()
    gate.leave(); gate.leave() // extra leave must not go negative
    checkEqual(gate.snapshot.inFlight, 0, "gate floors at zero")
    check(gate.snapshot.flushCompleted, "gate flush marked")
    gate.reset()
    check(!gate.snapshot.flushCompleted && gate.snapshot.inFlight == 0, "gate reset")
}

// MARK: - Result

if failures.isEmpty {
    print("All \(checks) core checks passed.")
} else {
    print("\(failures.count)/\(checks) core checks FAILED: \(failures.joined(separator: "; "))")
    exit(1)
}
