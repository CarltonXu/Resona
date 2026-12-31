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

// MARK: - Recording manifest persistence contract

do {
    let manifest = RecordingManifest(
        recordingID: "20261230-120000",
        lifecycle: .finalizing,
        completedArtifacts: [.metadata, .segments],
        updatedAt: Date(timeIntervalSince1970: 1_798_640_000),
        failureMessage: nil
    )
    let data = try? RecordingStore.encoder().encode(manifest)
    let decoded = data.flatMap {
        try? RecordingStore.decoder().decode(RecordingManifest.self, from: $0)
    }
    checkEqual(decoded, manifest, "manifest: codable round trip")
    checkEqual(manifest.schemaVersion, 1, "manifest: current schema version")
    check(manifest.completedArtifacts.contains(.segments), "manifest: completed artifacts preserved")

    let recoverable = RecordingManifest(
        recordingID: "recoverable",
        lifecycle: .recoverable,
        failureMessage: "disk full"
    )
    checkEqual(recoverable.lifecycle, .recoverable, "manifest: recoverable lifecycle")
    checkEqual(recoverable.failureMessage, "disk full", "manifest: failure reason preserved")

    let creating = RecordingManifest(recordingID: "lifecycle", lifecycle: .creating)
    check(creating.canTransition(to: .recording),
          "manifest: creating transitions to recording")
    check(!creating.canTransition(to: .completed),
          "manifest: creating cannot skip to completed")
    var stopping = RecordingManifest(recordingID: "lifecycle", lifecycle: .stopping)
    check(stopping.canTransition(to: .finalizing),
          "manifest: stopping transitions to finalizing")
    check((try? stopping.transition(to: .finalizing)) != nil,
          "manifest: transition mutates lifecycle")
    checkEqual(stopping.lifecycle, .finalizing,
               "manifest: transition stores destination lifecycle")
}

do {
    check(RecordingWorkflowPolicy.shouldSelectFinishedRecording(
        selectedRecordingIDAtStop: "finished",
        finishedRecordingID: "finished",
        currentSelectedRecordingID: "other"
    ) == false, "workflow: preserves deliberate selection")
    check(RecordingWorkflowPolicy.shouldSelectFinishedRecording(
        selectedRecordingIDAtStop: "finished",
        finishedRecordingID: "finished",
        currentSelectedRecordingID: "finished"
    ), "workflow: selects finished recording when still selected")
    check(RecordingWorkflowPolicy.shouldSelectFinishedRecording(
        selectedRecordingIDAtStop: "other",
        finishedRecordingID: "finished",
        currentSelectedRecordingID: "other"
    ), "workflow: restores stop-time selection")
    check(MaintenancePolicy.canMutateStorage(
        sessionIsActive: false,
        sessionIsFinalizing: false,
        isImportingMedia: false,
        isBusy: false
    ), "maintenance policy: allows idle storage mutation")
    check(!MaintenancePolicy.canMutateStorage(
        sessionIsActive: true,
        sessionIsFinalizing: false,
        isImportingMedia: false,
        isBusy: false
    ), "maintenance policy: blocks active session")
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

do {
    var schedule = LivePersistenceSchedule()
    let session = UUID()
    let nextSession = UUID()
    let start = ContinuousClock().now
    func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    let burst = schedule.schedule(sessionID: session, state: .recording, now: at(0))!
    checkEqual(schedule.action(for: burst, activeSessionID: session, state: .recording, now: at(0)),
               .sleep(until: at(2_000)), "live persistence: quiet delay is two seconds")
    let extraTasks = stride(from: 10, through: 5_000, by: 10).compactMap { time in
        schedule.schedule(sessionID: session, state: .recording, now: at(time))
    }
    check(extraTasks.isEmpty, "live persistence: frequent input reuses one task")
    checkEqual(schedule.action(for: burst, activeSessionID: session, state: .recording, now: at(4_999)),
               .sleep(until: at(5_000)), "live persistence: frequent input cannot move the hard deadline")
    checkEqual(schedule.action(for: burst, activeSessionID: session, state: .recording, now: at(5_000)),
               .save, "live persistence: saves under continuous input")
    checkEqual(schedule.action(for: burst, activeSessionID: session, state: .recording, now: at(5_000)),
               .discard, "live persistence: consumed task cannot write twice")

    let retry = schedule.schedule(sessionID: session, state: .recording, now: at(5_010))!
    checkEqual(schedule.schedule(sessionID: session, state: .paused, now: at(5_500)), nil,
               "live persistence: paused changes share the retry task")
    checkEqual(schedule.action(for: retry, activeSessionID: session, state: .paused, now: at(7_010)),
               .sleep(until: at(7_500)), "live persistence: continues to debounce an ordinary burst")
    checkEqual(schedule.action(for: retry, activeSessionID: session, state: .paused, now: at(7_500)),
               .save, "live persistence: an unsuccessful save can be retried on the next change")

    let beforeUndo = schedule.schedule(sessionID: session, state: .recording, now: at(8_000))!
    schedule.cancel()
    let beforeStop = schedule.schedule(sessionID: session, state: .recording, now: at(9_000))!
    checkEqual(schedule.action(for: beforeUndo, activeSessionID: session, state: .recording, now: at(10_000)),
               .discard, "live persistence: task canceled by undo cannot write")
    checkEqual(schedule.action(for: beforeStop, activeSessionID: session, state: .stopping, now: at(11_000)),
               .discard, "live persistence: stopping delegates writes to finalization")
    checkEqual(schedule.schedule(sessionID: session, state: .stopping, now: at(11_000)), nil,
               "live persistence: drain callbacks do not arm a periodic write")
    checkEqual(schedule.action(for: beforeStop, activeSessionID: nextSession, state: .recording, now: at(11_000)),
               .discard, "live persistence: stale session cannot write even if cancellation was missed")
    let next = schedule.schedule(sessionID: nextSession, state: .recording, now: at(11_000))!
    checkEqual(schedule.action(for: beforeStop, activeSessionID: nextSession, state: .recording, now: at(13_000)),
               .discard, "live persistence: stopped session cannot consume the next session's write")
    checkEqual(schedule.action(for: next, activeSessionID: nextSession, state: .recording, now: at(13_000)),
               .save, "live persistence: new session gets an independent deadline")
}


// MARK: - Update domain (sample slice characterization + P1-9)

do {
    checkEqual(UpdateVersion.normalize("v0.13.2"), "0.13.2", "version normalize strips v")
    checkEqual(UpdateVersion.normalize(" V1.2.3-beta.1 "), "1.2.3", "version normalize strips suffix")
    check(UpdateVersion.compare("0.13.2", "0.13.1") == .orderedDescending, "version newer patch")
    check(UpdateVersion.compare("v0.14.0", "0.13.9") == .orderedDescending, "version newer minor")
    check(UpdateVersion.compare("1.0", "1.0.0") == .orderedSame, "version missing component = 0")
    check(UpdateVersion.compare("0.9.9", "1.0.0") == .orderedAscending, "version older major")
    check(UpdateVersion.compare("0.13.2", "0.13.2") == .orderedSame, "version equal")

    checkEqual(UpdateCheckDecision.decide(releaseVersion: "0.14.0", currentVersion: "0.13.2",
                                         manual: false, skippedVersion: ""),
               .available, "decision: newer available")
    checkEqual(UpdateCheckDecision.decide(releaseVersion: "0.14.0", currentVersion: "0.13.2",
                                         manual: false, skippedVersion: "0.14.0"),
               .skipped, "decision: skipped version stays silent on auto check")
    checkEqual(UpdateCheckDecision.decide(releaseVersion: "0.14.0", currentVersion: "0.13.2",
                                         manual: true, skippedVersion: "0.14.0"),
               .available, "decision: manual check ignores skip")
    checkEqual(UpdateCheckDecision.decide(releaseVersion: "0.13.2", currentVersion: "0.13.2",
                                         manual: true, skippedVersion: ""),
               .upToDate, "decision: same version up to date")
    checkEqual(UpdateCheckDecision.decide(releaseVersion: "0.13.1", currentVersion: "0.13.2",
                                         manual: false, skippedVersion: ""),
               .upToDate, "decision: older release up to date")
}

do {
    // State machine surface the views rely on.
    let info = AppReleaseInfo(
        tagName: "v0.14.0", version: "0.14.0", title: "v0.14.0", notes: "",
        publishedAt: nil,
        htmlURL: URL(string: "https://example.com/release")!,
        downloadURL: URL(string: "https://example.com/Resona.dmg")!,
        assetName: "Resona.dmg", assetSize: 123,
        checksumURL: URL(string: "https://example.com/Resona.dmg.sha256")!
    )
    check(UpdateState.idle.availableRelease == nil, "state: idle has no release")
    check(UpdateState.checking.availableRelease == nil, "state: checking has no release")
    checkEqual(UpdateState.available(info).availableRelease, info, "state: available carries release")
    checkEqual(UpdateState.downloading(info: info, progress: 0.5, received: 1, total: 2).availableRelease,
               info, "state: downloading carries release")
    check(UpdateState.failed(.integrityCheckFailed).availableRelease == nil,
          "state: failure clears release")
    check(UpdateState.idle.canStartCheck, "state: idle can check")
    check(!UpdateState.checking.canStartCheck, "state: checking cannot re-check")
    check(!UpdateState.downloading(info: info, progress: 0, received: 0, total: 1).canStartCheck,
          "state: downloading cannot check")
    check(!UpdateState.installing(info).canStartCheck, "state: installing cannot check")
    check(UpdateState.available(info).canStartCheck, "state: available can re-check")
    check(UpdateState.failed(.message("x")).canStartCheck, "state: failed can retry check")
    // Remaining states: check may start (it supersedes any in-flight
    // verify/mount round via the service's generation token).
    let fileURL = URL(fileURLWithPath: "/tmp/Resona.dmg")
    check(UpdateState.upToDate(checkedAt: Date()).canStartCheck, "state: upToDate can check")
    check(UpdateState.downloaded(info: info, fileURL: fileURL).canStartCheck,
          "state: downloaded can check")
    check(UpdateState.preparing(info).canStartCheck, "state: preparing can check")
    check(UpdateState.readyToRestart(info: info, appInDMG: fileURL,
                                     mountPoint: fileURL, dmgURL: fileURL).canStartCheck,
          "state: readyToRestart can check")
    checkEqual(UpdateState.downloaded(info: info, fileURL: fileURL).availableRelease, info,
               "state: downloaded carries release")
    checkEqual(UpdateState.preparing(info).availableRelease, info,
               "state: preparing carries release")
    checkEqual(UpdateState.installing(info).availableRelease, info,
               "state: installing carries release")
    check(UpdateState.upToDate(checkedAt: Date()).availableRelease == nil,
          "state: upToDate has no release")
}

do {
    // Release payload parsing, including the checksum asset (P1-9).
    let json = """
    {"tag_name":"v0.14.0","name":"Resona 0.14.0","body":"notes",
     "published_at":"2026-12-23T00:00:00Z",
     "html_url":"https://github.com/CarltonXu/Resona/releases/tag/v0.14.0",
     "assets":[
       {"name":"Resona-0.14.0.dmg.sha256","size":90,
        "browser_download_url":"https://example.com/Resona-0.14.0.dmg.sha256"},
       {"name":"Resona-0.14.0.dmg","size":456,
        "browser_download_url":"https://example.com/Resona-0.14.0.dmg"}
     ]}
    """
    let parsed = UpdateReleaseParser.parse(Data(json.utf8))
    checkEqual(parsed?.version, "0.14.0", "parse: version")
    checkEqual(parsed?.assetName, "Resona-0.14.0.dmg", "parse: dmg asset chosen")
    checkEqual(parsed?.assetSize, 456, "parse: asset size")
    checkEqual(parsed?.checksumURL?.absoluteString,
               "https://example.com/Resona-0.14.0.dmg.sha256", "parse: checksum asset paired")

    // No checksum asset -> nil, verification must fail closed.
    let noChecksum = """
    {"tag_name":"v0.14.0","html_url":"https://example.com/r",
     "assets":[{"name":"Resona.dmg","size":1,
        "browser_download_url":"https://example.com/Resona.dmg"}]}
    """
    check(UpdateReleaseParser.parse(Data(noChecksum.utf8))?.checksumURL == nil,
          "parse: missing checksum asset is nil")
    check(UpdateReleaseParser.parse(Data("{}".utf8)) == nil, "parse: invalid payload nil")

    // Lone checksum asset is used; ambiguous sets fail closed (nil).
    let lone = """
    {"tag_name":"v1","html_url":"https://example.com/r",
     "assets":[{"name":"Resona.dmg","size":1,
        "browser_download_url":"https://example.com/Resona.dmg"},
       {"name":"checksums.sha256","size":1,
        "browser_download_url":"https://example.com/checksums.sha256"}]}
    """
    checkEqual(UpdateReleaseParser.parse(Data(lone.utf8))?.checksumURL?.absoluteString,
               "https://example.com/checksums.sha256", "parse: lone checksum fallback")
    let ambiguous = """
    {"tag_name":"v1","html_url":"https://example.com/r",
     "assets":[{"name":"Resona.dmg","size":1,
        "browser_download_url":"https://example.com/Resona.dmg"},
       {"name":"a.sha256","size":1,"browser_download_url":"https://example.com/a.sha256"},
       {"name":"b.sha256","size":1,"browser_download_url":"https://example.com/b.sha256"}]}
    """
    check(UpdateReleaseParser.parse(Data(ambiguous.utf8))?.checksumURL == nil,
          "parse: ambiguous checksums fail closed")
    // Case-insensitive exact pairing wins over other checksum assets.
    let cased = """
    {"tag_name":"v1","html_url":"https://example.com/r",
     "assets":[{"name":"Resona.DMG","size":1,
        "browser_download_url":"https://example.com/Resona.DMG"},
       {"name":"other.sha256","size":1,"browser_download_url":"https://example.com/other.sha256"},
       {"name":"resona.dmg.SHA256","size":1,
        "browser_download_url":"https://example.com/resona.dmg.SHA256"}]}
    """
    checkEqual(UpdateReleaseParser.parse(Data(cased.utf8))?.checksumURL?.absoluteString,
               "https://example.com/resona.dmg.SHA256", "parse: case-insensitive exact pairing")
}

do {
    // SHA-256 verification: correct hash passes, wrong hash aborts (P1-9).
    let payload = Data("resona-update-package".utf8)
    let hex = UpdateChecksum.sha256Hex(of: payload)
    checkEqual(hex.count, 64, "checksum: hex length")
    check(UpdateChecksum.verify(data: payload, expectedHex: hex), "checksum: correct hash passes")
    check(UpdateChecksum.verify(data: payload, expectedHex: hex.uppercased()),
          "checksum: uppercase hash passes")
    check(!UpdateChecksum.verify(data: payload, expectedHex: String(repeating: "0", count: 64)),
          "checksum: wrong hash fails")
    check(!UpdateChecksum.verify(data: Data("tampered".utf8), expectedHex: hex),
          "checksum: tampered payload fails")

    checkEqual(UpdateChecksum.parse("\(hex)  Resona-0.14.0.dmg\n"), hex,
               "checksum: shasum format parsed")
    checkEqual(UpdateChecksum.parse(hex), hex, "checksum: bare hex parsed")
    check(UpdateChecksum.parse("not a checksum") == nil, "checksum: garbage rejected")
    check(UpdateChecksum.parse(String(repeating: "g", count: 64)) == nil,
          "checksum: non-hex rejected")

    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("resona-checksum-test-\(UUID().uuidString)")
    try! payload.write(to: tmp)
    defer { try? FileManager.default.removeItem(at: tmp) }
    checkEqual(try! UpdateChecksum.verifyFile(at: tmp, expectedHex: hex), true,
               "checksum: file correct hash passes")
    checkEqual(try! UpdateChecksum.verifyFile(at: tmp, expectedHex: String(repeating: "f", count: 64)),
               false, "checksum: file wrong hash fails")
}


// MARK: - Setup slice: install state machine

do {
    var phase = SetupPhase.idle
    check(phase.begin(.engine), "setup: idle begins engine")
    checkEqual(phase, .running(.engine), "setup: running engine")
    check(!phase.begin(.whisper), "setup: second job blocked while running")
    check(!phase.succeed(.whisper), "setup: wrong job cannot succeed")
    check(phase.succeed(.engine), "setup: engine succeeds")
    checkEqual(phase, .succeeded(.engine), "setup: succeeded state")
    check(phase.begin(.voiceprint), "setup: new job after success")
    check(phase.cancel(), "setup: running job cancels")
    checkEqual(phase, .cancelled, "setup: cancelled state")
    check(!phase.succeed(.voiceprint), "setup: cancelled job cannot succeed late")
    check(phase.begin(.engine), "setup: retry after cancel")
    check(phase.fail(.engine, integrity: true), "setup: integrity failure recorded")
    checkEqual(phase, .failed(integrity: true), "setup: failed integrity state")
    check(phase.begin(.engine), "setup: retry after failure")
    check(phase.fail(.engine, integrity: false), "setup: plain failure recorded")
    check(!phase.cancel(), "setup: nothing to cancel when not running")
}

// MARK: - Setup slice: asset pins, mirror, verification (P1-9)

do {
    // Every catalog asset carries a full pin; ids are unique.
    checkEqual(Set(SetupAssets.all.map { $0.id }).count, SetupAssets.all.count,
               "setup assets: unique ids")
    for asset in SetupAssets.all {
        checkEqual(asset.sha256.count, 64, "setup assets: \(asset.id) pin length")
        check(asset.sha256.allSatisfy { $0.isHexDigit },
              "setup assets: \(asset.id) pin is hex")
        check(asset.sizeBytes > 0, "setup assets: \(asset.id) size pinned")
        check(asset.urlString.hasPrefix("https://github.com/k2-fsa/sherpa-onnx/"),
              "setup assets: \(asset.id) official source")
    }
    // Mirror rewrites only github.com URLs; direct stays untouched.
    checkEqual(SetupAssets.sileroVAD.resolvedURLString(useMirror: false),
               SetupAssets.sileroVAD.urlString, "setup mirror: direct unchanged")
    checkEqual(SetupAssets.sileroVAD.resolvedURLString(useMirror: true),
               "https://gh-proxy.com/" + SetupAssets.sileroVAD.urlString,
               "setup mirror: github rewritten")
    let foreign = SetupAsset(id: "x", urlString: "https://example.com/a.onnx",
                             sha256: String(repeating: "a", count: 64), sizeBytes: 3)
    checkEqual(foreign.resolvedURLString(useMirror: true),
               "https://example.com/a.onnx", "setup mirror: foreign URL untouched")

    // Verification against a synthetic pin: correct passes, tampered /
    // truncated / missing all fail closed.
    let payload = Data("resona-setup-asset".utf8)
    let pin = SetupAsset(id: "synthetic", urlString: "https://github.com/x/y",
                         sha256: UpdateChecksum.sha256Hex(of: payload),
                         sizeBytes: Int64(payload.count))
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("resona-setup-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("asset.bin")

    try! payload.write(to: file)
    checkEqual(SetupAssetVerifier.verify(fileAt: file, asset: pin), .ok,
               "setup verify: correct hash and size pass")

    try! Data("resona-setup-asseX".utf8).write(to: file)
    checkEqual(SetupAssetVerifier.verify(fileAt: file, asset: pin), .hashMismatch,
               "setup verify: tampered same-size fails")

    try! Data("short".utf8).write(to: file)
    checkEqual(SetupAssetVerifier.verify(fileAt: file, asset: pin),
               .sizeMismatch(actual: 5), "setup verify: truncated fails on size")

    try! (payload + Data("extra".utf8)).write(to: file)
    checkEqual(SetupAssetVerifier.verify(fileAt: file, asset: pin),
               .sizeMismatch(actual: Int64(payload.count + 5)),
               "setup verify: padded fails on size")

    checkEqual(SetupAssetVerifier.verify(
        fileAt: dir.appendingPathComponent("missing.bin"), asset: pin),
        .unreadable, "setup verify: missing file fails closed")
}

// MARK: - Setup slice: local import sanity, readiness, wizard flow

do {
    check(SetupModelValidation.isValidSenseVoiceDir(
        fileSizes: ["model.int8.onnx": 230_000_000, "tokens.txt": 300_000]),
        "setup import: real SenseVoice dir accepted")
    check(SetupModelValidation.isValidSenseVoiceDir(
        fileSizes: ["model.onnx": 900_000_000, "tokens.txt": 300_000]),
        "setup import: fp32 model accepted")
    check(!SetupModelValidation.isValidSenseVoiceDir(
        fileSizes: ["model.int8.onnx": 12, "tokens.txt": 300_000]),
        "setup import: placeholder model rejected")
    check(!SetupModelValidation.isValidSenseVoiceDir(
        fileSizes: ["model.int8.onnx": 230_000_000]),
        "setup import: missing tokens rejected")
    check(!SetupModelValidation.isValidSenseVoiceDir(fileSizes: [:]),
          "setup import: empty dir rejected")
    check(SetupModelValidation.isValidSenseVoiceDir(
        fileSizes: ["model.int8.onnx": 12, "model.onnx": 900_000_000, "tokens.txt": 300_000]),
        "setup import: fp32 wins over int8 placeholder")
    check(SetupModelValidation.isPlausibleVADFile(sizeBytes: 643_854),
          "setup import: real VAD size plausible")
    check(!SetupModelValidation.isPlausibleVADFile(sizeBytes: 1024),
          "setup import: truncated VAD rejected")

    checkEqual(SetupInstallMarker.fileName(for: SetupAssets.senseVoice),
               ".resona-verified-senseVoice", "setup marker: file name")
    check(SetupInstallMarker.isValid(
        contents: SetupInstallMarker.contents(for: SetupAssets.senseVoice),
        for: SetupAssets.senseVoice), "setup marker: matching pin valid")
    check(!SetupInstallMarker.isValid(contents: nil, for: SetupAssets.senseVoice),
          "setup marker: missing marker invalid")
    check(!SetupInstallMarker.isValid(
        contents: SetupAssets.whisperSmall.sha256, for: SetupAssets.senseVoice),
        "setup marker: other asset pin invalid")

    let whisper = SetupModelValidation.whisperModelFileNames(in: [
        "small-encoder.onnx", "small-encoder.int8.onnx",
        "small-decoder.int8.onnx", "small-tokens.txt", "readme.md",
    ])
    checkEqual(whisper?.encoder, "small-encoder.int8.onnx",
               "setup whisper: int8 encoder preferred")
    checkEqual(whisper?.decoder, "small-decoder.int8.onnx", "setup whisper: decoder")
    checkEqual(whisper?.tokens, "small-tokens.txt", "setup whisper: tokens")
    check(SetupModelValidation.whisperModelFileNames(in: ["encoder.int8.onnx"]) == nil,
          "setup whisper: incomplete dir rejected")

    check(SetupReadiness.isEngineReady(
        modelFamily: "sensevoice", vadReady: true, senseVoiceReady: true,
        whisperReady: false, nativeLibraryAvailable: true, pythonAvailable: false),
        "setup readiness: sensevoice + native ready")
    check(!SetupReadiness.isEngineReady(
        modelFamily: "sensevoice", vadReady: false, senseVoiceReady: true,
        whisperReady: false, nativeLibraryAvailable: true, pythonAvailable: false),
        "setup readiness: missing VAD not ready")
    check(!SetupReadiness.isEngineReady(
        modelFamily: "whisper", vadReady: true, senseVoiceReady: false,
        whisperReady: true, nativeLibraryAvailable: false, pythonAvailable: true),
        "setup readiness: whisper requires native library (python is SenseVoice-only)")
    check(SetupReadiness.isEngineReady(
        modelFamily: "whisper", vadReady: true, senseVoiceReady: false,
        whisperReady: true, nativeLibraryAvailable: true, pythonAvailable: false),
        "setup readiness: whisper + native ready")
    check(!SetupReadiness.isEngineReady(
        modelFamily: "whisper", vadReady: true, senseVoiceReady: true,
        whisperReady: false, nativeLibraryAvailable: true, pythonAvailable: false),
        "setup readiness: whisper family needs whisper model")
    check(!SetupReadiness.isEngineReady(
        modelFamily: "sensevoice", vadReady: true, senseVoiceReady: true,
        whisperReady: false, nativeLibraryAvailable: false, pythonAvailable: false),
        "setup readiness: no runtime not ready")

    checkEqual(SetupOnboardingFlow.clampedStep(-1), 0, "setup flow: clamp low")
    checkEqual(SetupOnboardingFlow.clampedStep(99), 6, "setup flow: clamp high")
    check(SetupOnboardingFlow.canAdvance(from: 0, engineReady: false),
          "setup flow: welcome advances")
    check(SetupOnboardingFlow.canAdvance(from: 2, engineReady: false),
          "setup flow: storage step advances freely")
    check(!SetupOnboardingFlow.canAdvance(from: 4, engineReady: false),
          "setup flow: engine step blocks until ready")
    check(SetupOnboardingFlow.canAdvance(from: 4, engineReady: true),
          "setup flow: engine step advances when ready")
    check(!SetupOnboardingFlow.canAdvance(from: 6, engineReady: true),
          "setup flow: last step does not advance")
}


// MARK: - Library search (P1-7: Chinese tokenization)

do {
    checkEqual(LibrarySearch.terms(from: "  容灾 演练，结果 "), ["容灾", "演练", "结果"],
               "search terms: split on whitespace/punctuation")
    checkEqual(LibrarySearch.terms(from: "HyperBDR 容灾"), ["hyperbdr", "容灾"],
               "search terms: latin lowercased, mixed query kept")
    checkEqual(LibrarySearch.terms(from: "   "), [], "search terms: blank query")
    checkEqual(LibrarySearch.terms(from: "灾"), ["灾"],
               "search terms: single CJK character kept")

    let index = LibrarySearch.indexText(
        title: "容灾方案评审",
        segmentTexts: ["今天讨论 HyperBDR 容灾方案", "下周做演练并确认 RTO"])
    check(LibrarySearch.matches(indexText: index, terms: []),
          "search: blank query matches everything")
    check(LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "容灾")),
          "search: Chinese substring")
    check(LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "演练 容灾")),
          "search: multi-keyword any order")
    check(!LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "容灾 备份")),
          "search: all terms required (AND)")
    check(LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "容灾演练")),
          "search: unspaced Chinese phrase matches across wording (subsequence)")
    check(LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "hyperbdr 演练")),
          "search: mixed Chinese/English query")
    check(LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "HYPER")),
          "search: English substring case-insensitive (no regression)")
    check(LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "灾")),
          "search: single Chinese character")
    check(!LibrarySearch.matches(indexText: index, terms: LibrarySearch.terms(from: "数据库迁移")),
          "search: absent Chinese phrase does not match")

    // Scattered common characters must not false-positive: the same
    // characters spread far apart exceed the subsequence window.
    let scattered = LibrarySearch.indexText(
        title: "周会",
        segmentTexts: ["容" + String(repeating: "的", count: 60) + "灾"
            + String(repeating: "的", count: 60) + "演"
            + String(repeating: "的", count: 60) + "练"])
    check(!LibrarySearch.matches(indexText: scattered, terms: ["容灾演练"]),
          "search: scattered characters outside window do not match")

    checkEqual(LibrarySearch.matchCount(indexText: index, terms: ["容灾", "演练", "备份"]), 2,
               "search: matchCount scores matched terms")
    checkEqual(LibrarySearch.terms(from: "2026-12-23 hyper_bdr node.js v0.13.2"),
               ["2026-12-23", "hyper_bdr", "node.js", "v0.13.2"],
               "search terms: identifier connectors preserved")
    checkEqual(LibrarySearch.terms(from: "！！！"), [],
               "search terms: pure punctuation yields no terms (caller falls back)")
    checkEqual(LibrarySearch.terms(from: "容灾演练RTO"), ["容灾演练", "rto"],
               "search terms: mixed CJK/Latin run splits at script boundary")
    check(LibrarySearch.matches(indexText: index,
                                terms: LibrarySearch.terms(from: "容灾演练RTO")),
          "search: mixed run without spaces matches")
    let entry = LibrarySearch.IndexEntry(title: "容灾方案评审",
                                         segmentTexts: ["下周做演练并确认 RTO"])
    check(LibrarySearch.matches(index: entry, terms: ["容灾演练", "rto"]),
          "search: pre-segmented index entry matches like text")
    check(!LibrarySearch.matches(index: entry, terms: ["数据库"]),
          "search: index entry rejects absent term")
}

// MARK: - Library grouping / filter

do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 22))!
    func rec(_ id: String, daysAgo: Double, favorite: Bool = false,
             kind: RecordingKind = .meeting) -> Recording {
        var r = Recording(id: id, kind: kind, title: id,
                          startedAt: now.addingTimeInterval(-daysAgo * 86400),
                          endedAt: nil, directoryName: id)
        r.isFavorite = favorite
        return r
    }
    let groups = LibraryGrouping.grouped(
        [rec("fav-old", daysAgo: 30, favorite: true), rec("today", daysAgo: 0.1),
         rec("yesterday", daysAgo: 1), rec("week", daysAgo: 3),
         rec("earlier", daysAgo: 10), rec("fav-today", daysAgo: 0.2, favorite: true)],
        now: now, calendar: calendar)
    checkEqual(groups.map(\.group), [.favorites, .today, .yesterday, .thisWeek, .earlier],
               "grouping: order favorites/today/yesterday/week/earlier")
    checkEqual(groups.first?.items.map(\.id), ["fav-old", "fav-today"],
               "grouping: favorites pulled out regardless of date, order kept")
    checkEqual(LibraryGrouping.grouped([], now: now, calendar: calendar).count, 0,
               "grouping: empty input, no groups")
    checkEqual(LibraryGrouping.weeklyCount(
        [rec("a", daysAgo: 1), rec("b", daysAgo: 6.9), rec("c", daysAgo: 7.1)],
        now: now, calendar: calendar), 2,
        "grouping: weekly count uses 7-day cutoff")
    check(LibraryFilter.all.matches(.memo) && LibraryFilter.meeting.matches(.meeting)
          && !LibraryFilter.meeting.matches(.memo) && LibraryFilter.memo.matches(.memo),
          "filter: all/meeting/memo matching")
}

// MARK: - Markdown export primitive (exact output locked)

do {
    let recording = Recording(id: "20261223-220000", kind: .meeting, title: "容灾评审",
                              startedAt: Date(timeIntervalSince1970: 0),
                              endedAt: nil, directoryName: "20261223-220000")
    let segments = [
        Segment(track: .mic, start: 65, end: 70, language: "zh",
                rawText: "第二句", text: "第二句", translation: "Second."),
        Segment(track: .system, start: 5, end: 9, language: "zh",
                rawText: "第一句", text: "第一句"),
    ]
    checkEqual(LibraryMarkdown.document(recording: recording, segments: segments),
               "# 容灾评审\n\n**[00:05] 说话人 1** 第一句\n\n**[01:05] 说话人 2** 第二句\n> Second.\n",
               "markdown: title, sorted segments, track labels, translation quote")
    let insight = Insight(title: nil, summary: "摘要", todos: ["跟进"], tags: [],
                          ideas: ["想法"], generatedAt: Date(timeIntervalSince1970: 0),
                          model: "test")
    checkEqual(LibraryMarkdown.document(recording: recording, segments: [], insight: insight),
               "# 容灾评审\n\n## AI 洞察\n\n摘要\n\n### 待办\n- [ ] 跟进\n\n### 关键想法\n- 想法\n\n## 逐字稿\n",
               "markdown: insight section before transcript")
}

// MARK: - RecordingStore legacy compatibility (v0.3 dual-read)

do {
    let fm = FileManager.default
    let base = fm.temporaryDirectory
        .appendingPathComponent("resona-library-tests-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("recordings", isDirectory: true)
    let legacy = base.appendingPathComponent("meetings", isDirectory: true)
    defer { try? fm.removeItem(at: base) }
    let store = RecordingStore(rootURL: root, legacyRootURL: legacy)

    // Legacy v0.3 folder: meeting.json without kind/isFavorite/summary,
    // segments.json with missing optional fields.
    let legacyDir = legacy.appendingPathComponent("20260101-100000", isDirectory: true)
    try! fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    try! """
    {"id":"20260101-100000","title":"旧会议","startedAt":"2026-01-01T02:00:00Z",
     "directoryName":"20260101-100000"}
    """.write(to: legacyDir.appendingPathComponent("meeting.json"),
              atomically: true, encoding: .utf8)
    try! """
    [{"track":"mic","start":1,"end":2,"text":"旧逐字稿"}]
    """.write(to: legacyDir.appendingPathComponent("segments.json"),
              atomically: true, encoding: .utf8)

    // Current folder via the store's own create/save.
    let (created, createdDir) = try! store.create(kind: .memo, title: "新速记")
    try! store.save(recording: created,
                    segments: [Segment(track: .mic, start: 0, end: 1, language: "zh",
                                       rawText: "新", text: "新")],
                    in: createdDir)

    let listed = store.list()
    checkEqual(listed.count, 2, "compat: list merges recordings + legacy meetings roots")
    let legacyRec = listed.first { $0.id == "20260101-100000" }
    check(legacyRec != nil, "compat: legacy meeting.json is listed")
    checkEqual(legacyRec?.kind, .meeting, "compat: missing kind defaults to meeting")
    checkEqual(legacyRec?.isFavorite, false, "compat: missing isFavorite defaults to false")
    check(legacyRec?.summary == nil && legacyRec?.endedAt == nil,
          "compat: missing summary/endedAt decode as nil")
    if let legacyRec {
        checkEqual(store.directory(for: legacyRec).path, legacyDir.path,
                   "compat: legacy folder resolves to meetings root")
        let segs = store.loadSegments(in: legacyDir)
        checkEqual(segs.count, 1, "compat: legacy segments load")
        checkEqual(segs.first?.language, "", "compat: missing segment language defaults empty")
        checkEqual(segs.first?.isPartial, false, "compat: missing isPartial defaults false")

        // Saving into a legacy folder keeps legacy file names.
        var renamed = legacyRec
        renamed.title = "旧会议改名"
        try! store.save(recording: renamed, segments: segs, in: legacyDir)
        check(fm.fileExists(atPath: legacyDir.appendingPathComponent("meeting.json").path)
              && fm.fileExists(atPath: legacyDir.appendingPathComponent("meeting.md").path)
              && !fm.fileExists(atPath: legacyDir.appendingPathComponent("recording.json").path),
              "compat: save into legacy folder keeps meeting.json/meeting.md")
        checkEqual(store.list().first { $0.id == legacyRec.id }?.title, "旧会议改名",
                   "compat: renamed legacy recording re-reads")
    }
    check(fm.fileExists(atPath: createdDir.appendingPathComponent("recording.json").path)
          && fm.fileExists(atPath: createdDir.appendingPathComponent("recording.md").path),
          "compat: new recordings use recording.json/recording.md")
    let createdManifest = store.loadManifest(in: createdDir)
    checkEqual(createdManifest?.lifecycle, .creating,
               "manifest: new recording starts in creating")
    check(createdManifest?.completedArtifacts == [.metadata, .segments, .markdown],
          "manifest: explicit initial save records completed artifacts")
    try! store.updateManifest(in: createdDir, lifecycle: .recording)
    checkEqual(store.loadManifest(in: createdDir)?.lifecycle, .recording,
               "manifest: recording lifecycle persists")
    try! store.saveMetadataOnly(recording: created, in: createdDir)
    check(store.loadManifest(in: createdDir)?.completedArtifacts.contains(.metadata) == true,
          "manifest: metadata-only save preserves artifact state")
    check(store.loadManifest(in: legacyDir) == nil,
          "compat: legacy recording without manifest remains manifest-free")
    check(store.totalBytes() > 0, "compat: storage bytes counted across both roots")
}

// MARK: - Intelligence slice: task state machine

do {
    var state = AITaskState.idle
    state = state.applying(.succeed)
    checkEqual(state, .idle, "task: succeed while idle is ignored (late completion)")
    state = state.applying(.start)
    checkEqual(state, .running, "task: start from idle runs")
    state = state.applying(.start)
    checkEqual(state, .running, "task: double start stays running")
    state = state.applying(.fail("boom"))
    checkEqual(state, .failed("boom"), "task: fail while running records error")
    checkEqual(state.errorMessage, "boom", "task: error message surfaces")
    state = state.applying(.start)
    checkEqual(state, .running, "task: retry from failed runs")
    state = state.applying(.succeed)
    checkEqual(state, .done, "task: succeed while running completes")
    state = state.applying(.reset)
    checkEqual(state, .idle, "task: reset idles")
    checkEqual(Set(AITaskRegistry.all.map(\.id)).count, AITaskRegistry.all.count,
               "task: registry ids are unique")
}

// MARK: - Intelligence slice: translation queue policy (P1-8)

do {
    var queue = TranslationQueuePolicy(maxConcurrent: 2, maxQueued: 2)
    let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
    checkEqual(queue.submit(a), .startNow, "tq: first starts now")
    checkEqual(queue.submit(b), .startNow, "tq: second fills concurrency")
    checkEqual(queue.submit(c), .queued, "tq: third queues")
    checkEqual(queue.submit(d), .queued, "tq: fourth queues")
    checkEqual(queue.submit(e), .queuedDropping(c),
               "tq: full queue drops oldest queued, keeps newest")
    checkEqual(queue.submit(e), .duplicate, "tq: duplicate submission ignored")
    checkEqual(queue.finish(a), d, "tq: finish promotes FIFO head")
    checkEqual(queue.finish(UUID()), nil, "tq: unknown finish is a no-op")
    checkEqual(queue.finish(b), e, "tq: finish promotes next")
    checkEqual(queue.finish(d), nil, "tq: drain leaves nothing to promote")
    _ = queue.submit(c) // starts immediately after drain
    _ = queue.submit(d) // queued behind c
    checkEqual(queue.reset(), [d], "tq: reset returns queued ids for marking")
    check(queue.running.isEmpty && queue.queued.isEmpty, "tq: reset clears policy")

    var noQueue = TranslationQueuePolicy(maxConcurrent: 1, maxQueued: 0)
    _ = noQueue.submit(a)
    checkEqual(noQueue.submit(b), .dropped, "tq: zero queue room drops explicitly")
}

// MARK: - Intelligence slice: minutes incremental planning (P1-8)

do {
    func seg(_ start: Double, _ text: String) -> Segment {
        Segment(track: .mic, start: start, end: start + 1, language: "zh",
                rawText: text, text: text)
    }
    let s1 = seg(0, "一"), s2 = seg(1, "二"), s3 = seg(2, "三"), s4 = seg(3, "四")

    let full = MinutesPlanner.plan(segments: [s2, s1], existingDraft: "", cursorID: nil)
    checkEqual(full.mode, .full, "minutes: no draft plans a full pass")
    checkEqual(full.segmentIDs, [s1.id, s2.id], "minutes: full pass sorted by start")
    checkEqual(full.newCursorID, s2.id, "minutes: full pass cursor is last segment")

    let incremental = MinutesPlanner.plan(
        segments: [s1, s2, s3, s4], existingDraft: "## 草稿", cursorID: s2.id)
    checkEqual(incremental.mode, .incremental, "minutes: draft+cursor plans incremental")
    checkEqual(incremental.segmentIDs, [s3.id, s4.id],
               "minutes: incremental sends only the delta, not the whole transcript")
    checkEqual(incremental.newCursorID, s4.id, "minutes: incremental advances cursor")

    let upToDate = MinutesPlanner.plan(
        segments: [s1, s2], existingDraft: "## 草稿", cursorID: s2.id)
    checkEqual(upToDate.mode, .upToDate, "minutes: no delta means no LLM call")

    let lostCursor = MinutesPlanner.plan(
        segments: [s1, s2], existingDraft: "## 草稿", cursorID: UUID())
    checkEqual(lostCursor.mode, .full, "minutes: unknown cursor falls back to full")

    let longDraft = String(repeating: "甲", count: 500) + "TAIL"
    let capped = MinutesPlanner.cap(longDraft, budget: 100)
    check(capped.count <= 100, "minutes: draft cap respects budget")
    check(capped.hasSuffix("TAIL"), "minutes: draft cap keeps the tail")
    check(capped.contains("省略"), "minutes: draft cap marks the omission")
    checkEqual(MinutesPlanner.cap("short", budget: 100), "short",
               "minutes: short draft passes through uncapped")
}

// MARK: - Intelligence slice: connector outcomes (P1-6)

do {
    let report = ConnectorAggregation.report([
        (sourceID: "history", sourceName: "History",
         outcome: SourceSearchOutcome<String>.hits(["h1", "h2"])),
        (sourceID: "notion", sourceName: "Notion",
         outcome: SourceSearchOutcome<String>.empty),
        (sourceID: "feishu", sourceName: "Feishu",
         outcome: SourceSearchOutcome<String>.failed(.http(403))),
        (sourceID: "custom-http", sourceName: "Custom",
         outcome: SourceSearchOutcome<String>.failed(.timeout)),
    ])
    checkEqual(report.hits, ["h1", "h2"], "connector: hits merge across sources")
    checkEqual(report.failures.count, 2, "connector: failures are kept, not swallowed")
    checkEqual(report.failures.first?.sourceID, "feishu",
               "connector: failure names its source")
    checkEqual(report.failures.first?.failure.tag, "http:403",
               "connector: failure reason is distinguishable")
    check(SourceSearchOutcome<String>.empty.failure == nil
          && SourceSearchOutcome<String>.empty.isEmptyResult,
          "connector: empty is distinct from failed")
}

// MARK: - Intelligence slice: Scout trigger + dedup

do {
    var policy = ScoutTriggerPolicy()
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    policy.sessionStarted(at: t0)
    check(!policy.committed(texts: ["大家好"], at: t0.addingTimeInterval(20)),
          "scout: plain statement below threshold does not fire")
    check(policy.committed(texts: ["之前的方案定了没有？"], at: t0.addingTimeInterval(20)),
          "scout: signal after 15s fires")
    check(!policy.committed(texts: ["还有一个问题？"], at: t0.addingTimeInterval(60)),
          "scout: no second analysis while one is in flight")
    policy.analysisFinished()
    check(!policy.committed(texts: ["继续讨论"], at: t0.addingTimeInterval(40)),
          "scout: interval gate holds after analysis")
    check(policy.claimQuery("容灾 演练"), "scout: first claim of a query succeeds")
    check(!policy.claimQuery("容灾  演练"), "scout: same normalized query deduped")
    check(!policy.claimQuery("  "), "scout: blank query never claimed")
    policy.sessionStarted(at: t0.addingTimeInterval(3600))
    check(policy.claimQuery("容灾 演练"), "scout: dedup resets per session")
}

// MARK: - Intelligence slice: tentacle registry semantics

do {
    var registry = TentacleRegistryState()
    checkEqual(registry.register(id: "proactive-scout"), .registered,
               "tentacle: first registration registers")
    checkEqual(registry.register(id: "proactive-scout"), .replaced,
               "tentacle: same-id registration replaces instead of keeping stale")
    checkEqual(registry.ids.count, 1, "tentacle: replace does not accumulate")
    check(registry.unregister(id: "proactive-scout"), "tentacle: unregister works")
    check(!registry.unregister(id: "proactive-scout"),
          "tentacle: double unregister is a no-op")
    check(!registry.contains(id: "proactive-scout"), "tentacle: id gone after unregister")
}

// MARK: - Presentation slice: multi-screen geometry clamp

do {
    let main = PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1440, height: 900))
    let side = PetRect(origin: PetPoint(x: 1440, y: 0), size: PetSize(width: 1280, height: 800))
    let frame = PetRect(origin: PetPoint(x: 1300, y: 820), size: PetSize(width: 240, height: 310))
    // Mostly on main screen: clamped fully inside it.
    let clamped = PresentationGeometry.clamp(frame: frame, into: [main, side])
    check(clamped.maxX <= main.maxX - 8 + 0.001, "geometry: clamp keeps frame on its screen (x)")
    check(clamped.maxY <= main.maxY - 8 + 0.001, "geometry: clamp keeps frame on its screen (y)")
    // Stale origin from an unplugged display: nearest screen pulls it back.
    let lost = PetRect(origin: PetPoint(x: 5000, y: 3000), size: PetSize(width: 240, height: 310))
    let recovered = PresentationGeometry.clamp(frame: lost, into: [main])
    check(recovered.minX >= 8 && recovered.maxX <= main.maxX - 8 + 0.001,
          "geometry: off-screen frame recovered onto remaining screen")
    check(recovered.minY >= 8 && recovered.maxY <= main.maxY - 8 + 0.001,
          "geometry: recovered frame inside vertically")
    // Frame larger than the screen pins to the min edge, never negative.
    let huge = PetRect(origin: PetPoint(x: -100, y: -100), size: PetSize(width: 2000, height: 1200))
    let pinned = PresentationGeometry.clamp(frame: huge, into: [main])
    checkEqual(pinned.origin.x, 8, "geometry: oversized frame pins x")
    checkEqual(pinned.origin.y, 8, "geometry: oversized frame pins y")
    // No screens: frame untouched.
    checkEqual(PresentationGeometry.clamp(frame: frame, into: []), frame,
               "geometry: no screens is a no-op")
    // Overlay content: panel width minus both paddings (16pt clip fix).
    checkEqual(PresentationGeometry.overlayContentWidth(panelWidth: 720), 704,
               "geometry: overlay content width subtracts padding")
}

// MARK: - Presentation slice: scroll-follow policy

do {
    var follow = ScrollFollowState()
    check(follow.shouldAutoScroll(autoScrollEnabled: true), "scroll: pinned by default")
    follow.observe(distanceFromBottom: 220)
    check(!follow.shouldAutoScroll(autoScrollEnabled: true),
          "scroll: scrolling up pauses auto-scroll")
    follow.observe(distanceFromBottom: 400)
    check(!follow.isPinnedToBottom, "scroll: content growth does not re-pin")
    follow.observe(distanceFromBottom: 10)
    check(follow.shouldAutoScroll(autoScrollEnabled: true),
          "scroll: returning to bottom resumes auto-scroll")
    check(!follow.shouldAutoScroll(autoScrollEnabled: false),
          "scroll: preference off never auto-scrolls")
    follow.observe(distanceFromBottom: -5)
    check(follow.isPinnedToBottom, "scroll: overscroll past bottom stays pinned")
}

// MARK: - Presentation slice: pet physics

do {
    let bounds = PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1000, height: 700))
    var physics = PetPhysicsState(position: PetPoint(x: 500, y: 600), velocity: .zero)
    physics.throwWith(velocity: PetPoint(x: 300, y: 200))
    check(!physics.isResting, "physics: throw leaves rest")
    var landed = false
    var minSquash = 1.0
    for _ in 0..<600 {
        if physics.step(dt: 1.0 / 60.0, bounds: bounds) != nil { landed = true }
        minSquash = min(minSquash, physics.squash)
        if physics.isResting && physics.squashSettled { break }
    }
    check(landed, "physics: thrown pet hits the floor")
    check(minSquash < 0.95, "physics: landing squashes")
    check(physics.isResting, "physics: bounces settle to rest")
    checkEqual(physics.position.y, 0, "physics: rests on the floor")
    check(physics.position.x >= bounds.minX && physics.position.x <= bounds.maxX,
          "physics: stays inside walls")
    check(physics.squashSettled, "physics: squash spring settles at 1")

    // Wall bounce reverses horizontal velocity.
    var wall = PetPhysicsState(position: PetPoint(x: 990, y: 500), velocity: .zero)
    wall.throwWith(velocity: PetPoint(x: 900, y: 600))
    var bounced = false
    for _ in 0..<120 {
        _ = wall.step(dt: 1.0 / 60.0, bounds: bounds)
        if wall.velocity.x < 0 { bounced = true; break }
    }
    check(bounced, "physics: wall bounce reverses vx")
    check(wall.position.x <= bounds.maxX + 0.001, "physics: never past the wall")

    // A huge dt (stalled frame) is clamped, no tunnelling through floor.
    var stall = PetPhysicsState(position: PetPoint(x: 100, y: 40), velocity: .zero)
    stall.throwWith(velocity: PetPoint(x: 0, y: -1500))
    _ = stall.step(dt: 5, bounds: bounds)
    check(stall.position.y >= bounds.minY, "physics: clamped dt cannot tunnel")

    // Tentacle spring lags then converges on its anchor.
    var spring = TentacleSpring()
    spring.step(dt: 1.0 / 60.0, target: 20)
    check(spring.value > 0 && spring.value < 20, "spring: lags behind target")
    for _ in 0..<300 { spring.step(dt: 1.0 / 60.0, target: 20) }
    check(abs(spring.value - 20) < 0.5, "spring: converges on target")

    // Drag spring: carried pet lags the cursor, then settles on it.
    var drag = PetDragSpring(position: .zero)
    drag.step(dt: 1.0 / 60.0, target: PetPoint(x: 200, y: 0))
    check(drag.position.x > 0 && drag.position.x < 200,
          "drag spring: lags behind cursor")
    for _ in 0..<240 { drag.step(dt: 1.0 / 60.0, target: PetPoint(x: 200, y: 0)) }
    check(abs(drag.position.x - 200) < 1, "drag spring: settles on cursor")

    // Face slosh: acceleration shoves the face, bounded, then settles.
    var slosh = PetFaceSlosh()
    for _ in 0..<30 {
        slosh.step(dt: 1.0 / 60.0, bodyAcceleration: PetPoint(x: 4000, y: 0))
    }
    check(slosh.offset.x < 0, "slosh: face lags against acceleration")
    check(hypot(slosh.offset.x, slosh.offset.y) <= PetFaceSlosh.maxOffset + 0.001,
          "slosh: offset bounded inside dome")
    for _ in 0..<600 { slosh.step(dt: 1.0 / 60.0, bodyAcceleration: .zero) }
    check(slosh.isSettled, "slosh: settles back to centre")

    // Tentacle field: tips ripple with different phases, converge.
    var field = PetTentacleField()
    for _ in 0..<10 { field.step(dt: 1.0 / 60.0, targets: Array(repeating: 12.0, count: 6)) }
    check(field.offset(0) != field.offset(2),
          "tentacles: outer and inner tips move at different rates")
    for _ in 0..<600 { field.step(dt: 1.0 / 60.0, targets: Array(repeating: 12.0, count: 6)) }
    check(abs(field.offset(0) - 12) < 0.5 && abs(field.offset(5) - 12) < 0.5,
          "tentacles: all tips converge")

    // Easing: latch overshoots then lands exactly; crawl profile humps.
    check(PetEasing.easeOutBack(0) == 0 && PetEasing.easeOutBack(1) == 1,
          "easing: easeOutBack endpoints exact")
    check(PetEasing.easeOutBack(0.8) > 1, "easing: easeOutBack overshoots")
    check(PetEasing.crawlSpeedFactor(progress: 0.5)
          > PetEasing.crawlSpeedFactor(progress: 0),
          "easing: crawl cruises faster than it starts")

    // Blink: mostly open, dips shut smoothly.
    check(PetBlink.lidFactor(time: 1.0) == 1, "blink: open between blinks")
    check(PetBlink.lidFactor(time: 3.56) < 0.3, "blink: lids close")

    // Goo skin: springs settle on the rest outline; a kick dents
    // locally and wobbles back without exploding.
    var skin = GooSkin(center: PetPoint(x: 80, y: 60), radius: 30)
    let rest = GooSkin.restPoints(center: PetPoint(x: 80, y: 60), radius: 30,
                                  squashY: 1, breath: 1,
                                  lean: .zero, swell: 1)
    check(rest.count == GooSkin.count, "goo: rest outline has 28 points")
    skin.kick(at: 7, velocity: PetPoint(x: 0, y: -160))
    var dented = false
    for _ in 0..<240 {
        skin.step(dt: 1.0 / 60, rest: rest)
        let dev = zip(skin.points, rest)
            .map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0
        if dev > 1 { dented = true }
        check(dev < 30, "goo: skin deviation stays bounded")
    }
    check(dented, "goo: kick visibly dents the skin")
    let settledDev = zip(skin.points, rest)
        .map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0
    check(settledDev < 0.5, "goo: skin settles back on the outline")

    // Squash widens the outline; lean bulges toward the cursor.
    let squashed = GooSkin.restPoints(center: .zero, radius: 30,
                                      squashY: 0.8, breath: 1,
                                      lean: .zero, swell: 1)
    check((squashed.map(\.x).max() ?? 0) > 30, "goo: squash widens body")
    check((squashed.map(\.y).max() ?? 0) < 30, "goo: squash flattens body")
    let leaning = GooSkin.restPoints(center: .zero, radius: 30,
                                     squashY: 1, breath: 1,
                                     lean: PetPoint(x: 0.2, y: 0), swell: 1)
    check((leaning.map(\.x).max() ?? 0) > 31, "goo: lean bulges to cursor")

    // Strands probe out one after another and snap back in order.
    var strands = GooStrands()
    strands.setStuck(true)
    var sequential = false
    for _ in 0..<300 {
        strands.step(dt: 1.0 / 60)
        if strands.reach[0] > 0.6 && strands.reach[2] < 0.3 {
            sequential = true
        }
    }
    check(sequential, "goo: strands shoot out sequentially")
    check(strands.isSettled && strands.reach.allSatisfy { $0 > 0.98 },
          "goo: strands fully stuck")
    strands.setStuck(false)
    for _ in 0..<300 { strands.step(dt: 1.0 / 60) }
    check(strands.isSettled && strands.reach.allSatisfy { $0 < 0.02 },
          "goo: strands snap back in")
}

// MARK: - Tako completion: strands, mood, particles, platforms, pace

do {
    // Preview feelers reach part-way toward a candidate edge,
    // further the closer it is, and tuck back in when it goes.
    var feelers = GooStrands()
    feelers.setPreview(strength: 0.8)
    for _ in 0..<300 { feelers.step(dt: 1.0 / 60, clock: 1) }
    check(feelers.reach.allSatisfy { $0 > 0.4 && $0 < 0.95 },
          "strands: preview feelers reach part-way")
    check(!feelers.anyStuck, "strands: preview is not stuck")
    feelers.setPreview(strength: nil)
    for _ in 0..<300 { feelers.step(dt: 1.0 / 60) }
    check(feelers.reach.allSatisfy { $0 < 0.02 },
          "strands: feelers tuck back in")

    // Pulled off: strands snap one by one, middle last.
    var pulled = GooStrands()
    pulled.stick()
    for _ in 0..<300 { pulled.step(dt: 1.0 / 60) }
    check(pulled.allStuck, "strands: all stuck before pull")
    var snapped: [Int] = []
    for length in stride(from: 60.0, through: 160.0, by: 4.0) {
        snapped += pulled.step(
            dt: 1.0 / 60,
            lengths: [length, length, length])
    }
    checkEqual(snapped, [0, 2, 1], "strands: snap order, middle last")
    check(!pulled.anyStuck, "strands: none stuck after pull-off")
    for _ in 0..<300 { pulled.step(dt: 1.0 / 60) }
    check(pulled.reach.allSatisfy { $0 < 0.02 },
          "strands: snapped strands snap home")

    // Skin: splat flattens along the surface, puddle flatter,
    // tall stretches, kickAll and squashTowards stay bounded.
    let splat = GooSkin.restPoints(
        center: .zero, radius: 30, squashY: 1, breath: 1,
        lean: .zero, swell: 1,
        splatNormal: PetPoint(x: 1, y: 0), splatAmount: 1)
    check((splat.map(\.y).max() ?? 0) > 38,
          "goo: splat widens along the wall")
    check((splat.map(\.x).max() ?? 0) < 22,
          "goo: splat thins across the wall")
    let puddle = GooSkin.restPoints(
        center: .zero, radius: 30, squashY: 1, breath: 1,
        lean: .zero, swell: 1,
        splatNormal: PetPoint(x: 0, y: 1), splatAmount: 1, puddle: true)
    check((puddle.map(\.x).max() ?? 0) > 55,
          "goo: puddle spreads wide")
    check((puddle.map(\.y).max() ?? 0) < 16,
          "goo: puddle sits flat")
    let tall = GooSkin.restPoints(
        center: .zero, radius: 30, squashY: 1, breath: 1,
        lean: .zero, swell: 1, tall: 1)
    check((tall.map(\.y).max() ?? 0) > 30,
          "goo: yawn-stretch stands taller")
    var kicked = GooSkin(center: .zero, radius: 30)
    kicked.kickAll(strength: 160, phase: 1)
    kicked.squashTowards(side: PetPoint(x: 1, y: 0), strength: 150)
    let rest = GooSkin.restPoints(center: .zero, radius: 30,
                                  squashY: 1, breath: 1,
                                  lean: .zero, swell: 1)
    for _ in 0..<600 { kicked.step(dt: 1.0 / 60, rest: rest) }
    let dev = zip(kicked.points, rest)
        .map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0
    check(dev < 0.5, "goo: kicked skin settles back")

    // Face turn: side-on face shifts and the far eye narrows.
    let turned = PetFaceTurn.turned(x: -0.33, y: 0, turn: -0.55)
    check(turned.x < -0.33, "face: turn carries the face round")
    check(turned.squeeze < 1, "face: far eye narrows side-on")
    checkEqual(PetFaceTurn.turned(x: 0.2, y: 0, turn: 0).squeeze, 1,
               "face: front-on is unsqueezed")

    // Particles fall, slide and fade out.
    var particles = PetParticles()
    particles.spray(at: PetPoint(x: 80, y: 60), count: 4, speed: 200,
                    along: PetPoint(x: 0, y: 1),
                    randoms: [0.1, 0.4, 0.7, 0.9])
    particles.stain(at: PetPoint(x: 130, y: 60))
    particles.squirt(from: PetPoint(x: 80, y: 60),
                     awayFrom: PetPoint(x: 0, y: 60),
                     randoms: Array(repeating: 0.5, count: 32))
    check(particles.drops.count == 4 && particles.ink.count == 8,
          "particles: spray and squirt spawn")
    let stainY = particles.stains[0].position.y
    for _ in 0..<300 { particles.step(dt: 1.0 / 60) }
    check(particles.isEmpty, "particles: all fade out")
    check(stainY > 0, "particles: stain existed before fading")

    // Mood: poke never repeats, shake dizzies, acts gate on play.
    var mood = PetMoodMachine()
    var last: PetPokeReaction?
    var repeated = false
    for _ in 0..<40 {
        let reaction = mood.poke(randomUnit: 0.01)
        if reaction == last { repeated = true }
        last = reaction
    }
    check(!repeated, "mood: poke reaction never repeats")
    mood.celebrate()
    check(mood.isHappy && mood.pop > 0, "mood: celebrate is happy")
    var shaken = PetMoodMachine()
    var dizzy = false
    for i in 0..<40 {
        _ = shaken.tick(dt: 0.05, context: PetMoodContext(),
                        randomUnit: 0.5)
        if shaken.feedDragVelocityX(i % 2 == 0 ? 600 : -600) {
            dizzy = true
        }
    }
    check(dizzy && shaken.isDizzy, "mood: shaking while held dizzies")
    var idle = PetMoodMachine()
    var acts = 0
    for _ in 0..<2000 {
        if idle.tick(dt: 0.1,
                     context: PetMoodContext(mayPlayFree: true),
                     randomUnit: 0.37) != nil {
            acts += 1
        }
    }
    check(acts > 0, "mood: idle acts fall due when play is allowed")
    var quietMood = PetMoodMachine()
    var quietActs = 0
    for _ in 0..<2000 {
        if quietMood.tick(dt: 0.1, context: PetMoodContext(),
                          randomUnit: 0.37) != nil {
            quietActs += 1
        }
    }
    checkEqual(quietActs, 0, "mood: no idle acts when play is gated off")
    // Recording / quiet cancels play already in flight, not just
    // future acts (scene arm, puddle, peek all stop).
    var forbiddenMood = PetMoodMachine()
    _ = forbiddenMood.tick(
        dt: 46, context: PetMoodContext(mayPlayFree: true),
        randomUnit: 0.37)
    forbiddenMood.startPuddle()
    check(forbiddenMood.scene != nil && forbiddenMood.isPuddle,
          "mood: scene and puddle in flight before forbidden")
    _ = forbiddenMood.tick(
        dt: 0.1,
        context: PetMoodContext(playForbidden: true),
        randomUnit: 0.37)
    check(forbiddenMood.scene == nil && !forbiddenMood.isPuddle
              && !forbiddenMood.isPeeking,
          "mood: playForbidden cancels scene/puddle/peek")
    check(mood.heavyGoal(reaching: true, reading: false) > 0.3,
          "mood: reaching brings heavy lids")

    // Platforms: feet crossing a window top land on the highest.
    let low = PetPlatform(
        windowID: 1,
        frame: PetRect(origin: PetPoint(x: 100, y: 100),
                       size: PetSize(width: 400, height: 300)))
    let high = PetPlatform(
        windowID: 2,
        frame: PetRect(origin: PetPoint(x: 200, y: 200),
                       size: PetSize(width: 400, height: 300)))
    checkEqual(PetPlatforms.landing(
        feetX: 300, previousFeetY: 520, newFeetY: 480,
        platforms: [low, high])?.windowID, 2,
        "platforms: lands on the highest crossed top")
    check(PetPlatforms.landing(
        feetX: 50, previousFeetY: 520, newFeetY: 480,
        platforms: [low, high]) == nil,
        "platforms: beside the window is no landing")
    check(PetPlatforms.landing(
        feetX: 300, previousFeetY: 300, newFeetY: 280,
        platforms: [low]) == nil,
        "platforms: rising through a window is no landing")

    // Physics impacts tier: wall splat, floor spray/dizzy.
    var wallHit = PetPhysicsState(position: PetPoint(x: 990, y: 500),
                                  velocity: .zero)
    wallHit.throwWith(velocity: PetPoint(x: 900, y: 0))
    var wallImpact: PetImpact?
    for _ in 0..<60 {
        if let impact = wallHit.step(
            dt: 1.0 / 60,
            bounds: PetRect(origin: .zero,
                            size: PetSize(width: 1000, height: 700))) {
            wallImpact = impact
            break
        }
    }
    check(wallImpact?.kind == .wall, "physics: wall impact reported")
    check(wallImpact?.isSplat == true, "physics: hard wall hit splats")
    var floorHit = PetPhysicsState(position: PetPoint(x: 500, y: 20),
                                   velocity: .zero)
    floorHit.throwWith(velocity: PetPoint(x: 0, y: -1600))
    let floorImpact = floorHit.step(
        dt: 1.0 / 60,
        bounds: PetRect(origin: .zero,
                        size: PetSize(width: 1000, height: 700)))
    check(floorImpact?.kind == .floor, "physics: floor impact reported")
    check(floorImpact?.dizzying == true,
          "physics: very hard landing dizzies")

    // Pace tiers.
    checkEqual(PetFramePolicy.pace(
        behaviour: .thrown, isRecording: false, isHovered: false,
        isDropTargeted: false), .busy, "pace: thrown is busy")
    checkEqual(PetFramePolicy.pace(
        behaviour: .idle, isRecording: true, isHovered: false,
        isDropTargeted: false), .looking, "pace: recording looks")
    checkEqual(PetFramePolicy.pace(
        behaviour: .idle, isRecording: false, isHovered: false,
        isDropTargeted: false, isAttached: true), .ambient(12),
        "pace: attached sway is ambient")
    checkEqual(PetFramePolicy.pace(
        behaviour: .idle, isRecording: false, isHovered: false,
        isDropTargeted: false), .still, "pace: idle is still")
    checkEqual(PetFramePolicy.pace(
        behaviour: .sleeping, isRecording: false, isHovered: false,
        isDropTargeted: false), .ambient(8), "pace: sleeping is slow")
}

// MARK: - Presentation slice: pet behaviour machine

do {
    var lively = PetBehaviourContext()
    lively.activity = .lively
    var quiet = PetBehaviourContext()
    quiet.activity = .quiet
    var recording = lively
    recording.isRecording = true

    check(PetBehaviourMachine.mayMoveAutonomously(lively), "behaviour: lively may crawl")
    check(!PetBehaviourMachine.mayMoveAutonomously(quiet), "behaviour: quiet never crawls")
    check(!PetBehaviourMachine.mayMoveAutonomously(recording),
          "behaviour: recording never crawls")

    // Quiet pet idles forever without crawling.
    var machine = PetBehaviourMachine()
    var crawled = false
    for _ in 0..<2000 {
        if case .startCrawl = machine.tick(dt: 0.1, context: quiet, randomUnit: 0) {
            crawled = true
        }
    }
    check(!crawled, "behaviour: quiet machine never starts a crawl")

    // Lively pet eventually crawls, perches, then cools down.
    machine = PetBehaviourMachine()
    var action = machine.tick(dt: 1, context: lively, randomUnit: 0.001)
    check(action != .none, "behaviour: lively idle can start crawling")
    if case .startCrawl = action {
        // Recording starting mid-crawl stops it immediately.
        action = machine.tick(dt: 0.1, context: recording, randomUnit: 0.5)
        checkEqual(action, .stopCrawl, "behaviour: recording interrupts crawl")
        checkEqual(machine.state, .idle, "behaviour: interrupted crawl returns to idle")
        check(machine.crawlCooldown > 0, "behaviour: cooldown armed after crawl")
    } else {
        check(false, "behaviour: expected startCrawl")
    }

    // Crawl runs its bounded duration then perches.
    machine = PetBehaviourMachine()
    _ = machine.tick(dt: 1, context: lively, randomUnit: 0.001)
    var perched = false
    for _ in 0..<100 {
        if machine.tick(dt: 0.1, context: lively, randomUnit: 0.9) == .perch {
            perched = true
            break
        }
    }
    check(perched, "behaviour: crawl ends in a perch")
    checkEqual(machine.state, .perched, "behaviour: perched state")

    // Long inactivity sleeps; hover wakes.
    machine = PetBehaviourMachine()
    var slept = false
    for _ in 0..<200 {
        if machine.tick(dt: 1, context: quiet, randomUnit: 0.9) == .fallAsleep {
            slept = true
            break
        }
    }
    check(slept, "behaviour: long idle falls asleep")
    var hover = quiet
    hover.isHovered = true
    checkEqual(machine.tick(dt: 0.1, context: hover, randomUnit: 0.9), .wakeUp,
               "behaviour: hover wakes a sleeping pet")

    // Drag / throw / land / react transitions.
    machine.beginDrag()
    checkEqual(machine.state, .dragged, "behaviour: drag state")
    machine.beginThrow()
    checkEqual(machine.state, .thrown, "behaviour: thrown state")
    machine.landed()
    checkEqual(machine.state, .reacting, "behaviour: landing reacts")
    _ = machine.tick(dt: PetBehaviourMachine.reactDuration + 0.1,
                     context: lively, randomUnit: 0.9)
    checkEqual(machine.state, .idle, "behaviour: reaction returns to idle")

    // Switching to quiet cancels autonomy.
    machine = PetBehaviourMachine()
    _ = machine.tick(dt: 1, context: lively, randomUnit: 0.001)
    machine.cancelAutonomy()
    checkEqual(machine.state, .idle, "behaviour: cancelAutonomy stops crawl")
}

// MARK: - Presentation slice: head pat, hit test, frame policy, double-click

do {
    var pat = HeadPatDetector()
    var recognised = false
    // Scrub back and forth over the head.
    let xs: [Double] = [50, 70, 90, 70, 50, 70, 90, 70, 50]
    for (i, x) in xs.enumerated() {
        if pat.feed(x: x, time: Double(i) * 0.12, inHeadZone: true) {
            recognised = true
        }
    }
    check(recognised, "pat: scrubbing recognises a head pat")

    var pass = HeadPatDetector()
    var passRecognised = false
    for i in 0..<10 {
        if pass.feed(x: Double(i) * 12, time: Double(i) * 0.12, inHeadZone: true) {
            passRecognised = true
        }
    }
    check(!passRecognised, "pat: a single pass is not a pat")

    var outside = HeadPatDetector()
    var outsideRecognised = false
    for (i, x) in xs.enumerated() {
        if outside.feed(x: x, time: Double(i) * 0.12, inHeadZone: false) {
            outsideRecognised = true
        }
    }
    check(!outsideRecognised, "pat: scrubbing outside the head does not count")

    check(PetHitTest.isOnBody(normalizedX: 0.5, normalizedY: 0.60),
          "hit: dome centre is body")
    check(PetHitTest.isOnBody(normalizedX: 0.31, normalizedY: 0.58),
          "hit: ear cup is body")
    check(PetHitTest.isOnBody(normalizedX: 0.5, normalizedY: 0.85),
          "hit: tentacle band is body")
    check(!PetHitTest.isOnBody(normalizedX: 0.03, normalizedY: 0.05),
          "hit: top corner is click-through")
    check(!PetHitTest.isOnBody(normalizedX: 0.97, normalizedY: 0.97),
          "hit: bottom corner is click-through")
    check(PetHitTest.isOnHead(normalizedX: 0.5, normalizedY: 0.42),
          "hit: head zone covers dome top")
    check(!PetHitTest.isOnHead(normalizedX: 0.5, normalizedY: 0.85),
          "hit: tentacles are not head zone")

    checkEqual(PetFramePolicy.canvasInterval(behaviour: .thrown, isRecording: false,
                                             isHovered: false, isDropTargeted: false),
               1.0 / 60.0, "frames: thrown runs at 60fps")
    check(PetFramePolicy.canvasInterval(behaviour: .idle, isRecording: false,
                                        isHovered: false, isDropTargeted: false) >= 1.0 / 20.0,
          "frames: idle drops to <=20fps")
    check(PetFramePolicy.canvasInterval(behaviour: .sleeping, isRecording: false,
                                        isHovered: false, isDropTargeted: false) >= 1.0 / 10.0,
          "frames: sleeping drops to <=10fps")
    checkEqual(PetFramePolicy.tickInterval(behaviour: .idle), 1.0 / 20.0,
               "frames: idle tick is 20Hz")

    checkEqual(PetDoubleClickPolicy.decide(isActive: false, isFinalizing: false),
               .startRecording, "double-click: idle starts recording")
    checkEqual(PetDoubleClickPolicy.decide(isActive: true, isFinalizing: false),
               .confirmStop, "double-click: active asks before stopping")
    checkEqual(PetDoubleClickPolicy.decide(isActive: true, isFinalizing: true),
               .ignore, "double-click: finalizing ignores")
    checkEqual(PetActivityLevel.from(rawValue: "quiet"), .quiet,
               "activity: quiet raw value")
    checkEqual(PetActivityLevel.from(rawValue: nil), .lively,
               "activity: missing preference defaults lively")
    checkEqual(PetActivityLevel.from(rawValue: "bogus"), .lively,
               "activity: unknown preference defaults lively")
}


// MARK: - Session slice: state-machine entry policy (§4.2)

do {
    check(SessionPolicy.canStart(state: .idle, kind: .meeting, isImportingMedia: false),
          "session: idle can start meeting")
    check(SessionPolicy.canStart(state: .error("x"), kind: .memo, isImportingMedia: false),
          "session: error can start again")
    check(!SessionPolicy.canStart(state: .stopping, kind: .meeting, isImportingMedia: false),
          "session: stopping blocks new session (finalizing entry closed)")
    check(!SessionPolicy.canStart(state: .starting, kind: .meeting, isImportingMedia: false),
          "session: starting blocks second start")
    check(!SessionPolicy.canStart(state: .idle, kind: .meeting, isImportingMedia: true),
          "session: import in flight blocks capture start")
    check(!SessionPolicy.canStart(state: .idle, kind: .imported, isImportingMedia: false),
          "session: imported kind never starts live capture")
    check(SessionPolicy.canImport(state: .idle, isImportingMedia: false),
          "session: idle can import")
    check(!SessionPolicy.canImport(state: .recording, isImportingMedia: false)
          && !SessionPolicy.canImport(state: .stopping, isImportingMedia: false)
          && !SessionPolicy.canImport(state: .idle, isImportingMedia: true),
          "session: import blocked while active/finalizing/importing")
    check(SessionPolicy.canPause(.recording) && !SessionPolicy.canPause(.paused)
          && SessionPolicy.canResume(.paused) && !SessionPolicy.canResume(.recording)
          && SessionPolicy.canStop(.paused) && !SessionPolicy.canStop(.stopping),
          "session: pause/resume/stop only from their states")
    checkEqual(SessionPolicy.decideToggle(state: .idle, currentKind: .meeting,
                                          requestedKind: .memo, memoOnly: true,
                                          isImportingMedia: false),
               .start(.memo), "toggle: idle memo hot-key starts memo")
    checkEqual(SessionPolicy.decideToggle(state: .recording, currentKind: .meeting,
                                          requestedKind: .memo, memoOnly: true,
                                          isImportingMedia: false),
               .ignore, "toggle: memo hot-key never interrupts a meeting")
    checkEqual(SessionPolicy.decideToggle(state: .recording, currentKind: .memo,
                                          requestedKind: .memo, memoOnly: true,
                                          isImportingMedia: false),
               .stop, "toggle: memo hot-key stops its own memo")
    checkEqual(SessionPolicy.decideToggle(state: .paused, currentKind: .meeting,
                                          requestedKind: .meeting, memoOnly: false,
                                          isImportingMedia: false),
               .stop, "toggle: generic toggle stops paused session")
    checkEqual(SessionPolicy.decideToggle(state: .stopping, currentKind: .meeting,
                                          requestedKind: .meeting, memoOnly: false,
                                          isImportingMedia: false),
               .ignore, "toggle: stopping ignores toggles (no queued start)")
    checkEqual(CaptureTrackPlan.plan(kind: .memo, captureSystem: true,
                                     captureMic: false, hasMicrophoneDevice: true),
               CaptureTrackPlan(system: false, mic: true),
               "tracks: memo is mic-only regardless of toggles")
    checkEqual(CaptureTrackPlan.plan(kind: .meeting, captureSystem: true,
                                     captureMic: true, hasMicrophoneDevice: false),
               CaptureTrackPlan(system: true, mic: false),
               "tracks: meeting skips mic when no hardware")
    checkEqual(CaptureTrackPlan.plan(kind: .imported, captureSystem: true,
                                     captureMic: true, hasMicrophoneDevice: true),
               CaptureTrackPlan(system: false, mic: false),
               "tracks: imported captures nothing live")
}

// MARK: - Session slice: mic device-change decisions (P1-6)

do {
    func ctx(state: SessionState = .recording, desired: Bool = true,
             running: Bool = true, system: Bool = true,
             active: String? = "headset", new: String? = "builtin",
             available: Bool = true) -> MicTrackContext {
        MicTrackContext(state: state, micDesired: desired, micRunning: running,
                        systemRunning: system, activeDeviceID: active,
                        newDefaultDeviceID: new, newDefaultAvailable: available)
    }
    checkEqual(MicDeviceChangePolicy.decide(event: .defaultInputChanged, context: ctx()),
               .restartMicTrack, "device: headset unplugged recovers onto new default")
    checkEqual(MicDeviceChangePolicy.decide(event: .defaultInputChanged,
                                            context: ctx(new: "headset")),
               .ignore, "device: same default still running is ignored")
    checkEqual(MicDeviceChangePolicy.decide(event: .engineConfigurationChanged,
                                            context: ctx(new: "headset")),
               .restartMicTrack, "device: engine reconfiguration restarts even on same device")
    checkEqual(MicDeviceChangePolicy.decide(event: .deviceDisconnected,
                                            context: ctx(new: nil, available: false)),
               .markMicUnavailable, "device: no default left marks mic unavailable")
    checkEqual(MicDeviceChangePolicy.decide(event: .deviceDisconnected,
                                            context: ctx(running: false, new: nil, available: false)),
               .ignore, "device: already-down mic does not re-announce")
    checkEqual(MicDeviceChangePolicy.decide(event: .deviceConnected,
                                            context: ctx(running: false)),
               .restartMicTrack, "device: device back while mic down retries recovery")
    checkEqual(MicDeviceChangePolicy.decide(event: .defaultInputChanged,
                                            context: ctx(state: .paused)),
               .restartMicTrack, "device: paused session recovers so resume is not dead")
    checkEqual(MicDeviceChangePolicy.decide(event: .defaultInputChanged,
                                            context: ctx(state: .stopping)),
               .ignore, "device: finalizing session ignores device changes")
    checkEqual(MicDeviceChangePolicy.decide(event: .defaultInputChanged,
                                            context: ctx(state: .idle)),
               .ignore, "device: idle ignores device changes")
    checkEqual(MicDeviceChangePolicy.decide(event: .defaultInputChanged,
                                            context: ctx(desired: false, running: false)),
               .ignore, "device: system-only session ignores mic changes")
    checkEqual(MicDeviceChangePolicy.outcome(restartSucceeded: true, systemRunning: false),
               .recovered, "device outcome: restart success recovers")
    checkEqual(MicDeviceChangePolicy.outcome(restartSucceeded: false, systemRunning: true),
               .micUnavailableSystemContinues,
               "device outcome: failure keeps system track recording")
    checkEqual(MicDeviceChangePolicy.outcome(restartSucceeded: false, systemRunning: false),
               .micUnavailableNoTrack,
               "device outcome: memo failure keeps record, awaits device")
}

// MARK: - Session slice: imported kind + decode compatibility

do {
    check(LibraryFilter.imported.matches(.imported)
          && !LibraryFilter.imported.matches(.meeting)
          && !LibraryFilter.meeting.matches(.imported)
          && LibraryFilter.screenWatch.matches(.screenWatch)
          && !LibraryFilter.screenWatch.matches(.meeting)
          && LibraryFilter.all.matches(.imported)
          && LibraryFilter.all.matches(.screenWatch),
          "kind: imported filter matches only imported (all still matches)")
    checkEqual(RecordingKind.imported.displayName(L10n(mode: "zh")), "导入",
               "kind: imported zh label")
    checkEqual(RecordingKind.imported.displayName(L10n(mode: "en")), "Imported",
               "kind: imported en label")
    check(!RecordingKind.imported.isLiveCaptureKind
          && RecordingKind.meeting.isLiveCaptureKind
          && RecordingKind.memo.isLiveCaptureKind,
          "kind: only meeting/memo are live capture kinds")

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    func decodeKind(_ kindJSON: String) -> RecordingKind? {
        let json = """
        {"id":"r1",\(kindJSON)"title":"t","startedAt":"2026-12-23T10:00:00Z",
         "directoryName":"r1"}
        """
        return try? decoder.decode(Recording.self, from: Data(json.utf8)).kind
    }
    checkEqual(decodeKind("\"kind\":\"imported\","), .imported,
               "kind: imported round-trips from disk")
    checkEqual(decodeKind("\"kind\":\"meeting\","), .meeting,
               "kind: pre-existing imported-as-meeting records stay meeting (no migration)")
    checkEqual(decodeKind("\"kind\":\"futureKind\","), .meeting,
               "kind: unknown kind falls back to meeting, record still decodes")
    checkEqual(decodeKind(""), .meeting,
               "kind: missing kind (legacy) defaults to meeting")
}


// MARK: - PR #7 review: grace window, confirm-stop, pet busy

do {
    var grace = ScrollGraceWindow()
    check(!grace.isActive(now: 100), "grace: inactive before first change")
    check(grace.contentChanged(now: 100), "grace: first change opens window")
    check(grace.isActive(now: 100.44) && !grace.isActive(now: 100.46),
          "grace: window lasts 0.45s from first change")
    check(!grace.contentChanged(now: 100.3),
          "grace: continuous partials do not renew the window")
    check(!grace.isActive(now: 100.5),
          "grace: expiry not pushed by later partials (no starvation)")
    check(grace.contentChanged(now: 100.5) && grace.isActive(now: 100.9),
          "grace: change after expiry opens a fresh window")

    check(ConfirmStopPolicy.shouldClear(isActive: false, elapsed: 0),
          "confirmStop: clears when session no longer active")
    check(!ConfirmStopPolicy.shouldClear(isActive: true, elapsed: 9.9),
          "confirmStop: stays within timeout while active")
    check(ConfirmStopPolicy.shouldClear(isActive: true, elapsed: 10),
          "confirmStop: clears at 10s timeout")

    check(SessionPolicy.isSessionBusy(state: .starting, isImportingMedia: false)
          && SessionPolicy.isSessionBusy(state: .stopping, isImportingMedia: false)
          && SessionPolicy.isSessionBusy(state: .idle, isImportingMedia: true)
          && SessionPolicy.isSessionBusy(state: .paused, isImportingMedia: false)
          && !SessionPolicy.isSessionBusy(state: .idle, isImportingMedia: false)
          && !SessionPolicy.isSessionBusy(state: .error("x"), isImportingMedia: false),
          "busy: starting/stopping/importing count as busy for pet autonomy")
}

// MARK: - Perception: attach geometry (blueprint §2.9)

do {
    // CG (y-down) -> AppKit (y-up) conversion.
    let cg = PetRect(origin: PetPoint(x: 100, y: 50),
                     size: PetSize(width: 800, height: 600))
    let appKit = AttachGeometry.appKitFrame(fromCG: cg, primaryHeight: 900)
    checkEqual(appKit.origin, PetPoint(x: 100, y: 250),
               "attach: CG frame converts to AppKit y-up")

    let window = WindowCandidate(
        windowID: 42, pid: 100, appName: "腾讯会议", bundleID: "com.tencent.meeting",
        title: "周会", frame: PetRect(origin: PetPoint(x: 400, y: 300),
                                      size: PetSize(width: 900, height: 600)),
        layer: 0, isOnScreen: true, zIndex: 0)
    let sprite = PetSize(width: 160, height: 140)

    // Dropped beside the left edge, mid-height: snaps left, grip overlap.
    let leftDrop = PetRect(origin: PetPoint(x: 400 - 150, y: 530), size: sprite)
    let leftSnap = AttachGeometry.bestSnap(spriteFrame: leftDrop,
                                           candidates: [window], ownPID: 999)
    checkEqual(leftSnap?.edge, .left, "attach: drop near left edge snaps left")
    checkEqual(leftSnap?.spriteOrigin.x, 400 - 112,
               "attach: left placement body-hugs the edge")
    check(abs((leftSnap?.alongRatio ?? -1) - 0.5) < 0.01,
          "attach: mid-height drop ratio ~0.5")

    // Dropped on the top edge: sits on top.
    let topDrop = PetRect(origin: PetPoint(x: 770, y: 900 - 60), size: sprite)
    let topSnap = AttachGeometry.bestSnap(spriteFrame: topDrop,
                                          candidates: [window], ownPID: 999)
    checkEqual(topSnap?.edge, .top, "attach: drop near top edge snaps top")
    check(abs((topSnap?.spriteOrigin.y ?? 0) - 867.6) < 0.001,
          "attach: top placement body-hugs the top edge")

    // Deep inside the window / far away: no snap (free placement).
    let inside = PetRect(origin: PetPoint(x: 770, y: 530), size: sprite)
    check(AttachGeometry.bestSnap(spriteFrame: inside,
                                  candidates: [window], ownPID: 999) == nil,
          "attach: deep inside window does not snap")
    let far = PetRect(origin: PetPoint(x: 0, y: 0), size: sprite)
    check(AttachGeometry.bestSnap(spriteFrame: far,
                                  candidates: [window], ownPID: 999) == nil,
          "attach: far from every edge does not snap")

    // Own windows, palettes and tiny windows are never targets.
    var own = window; own.pid = 999
    check(AttachGeometry.bestSnap(spriteFrame: leftDrop,
                                  candidates: [own], ownPID: 999) == nil,
          "attach: own app window excluded")
    var palette = window; palette.layer = 3
    check(AttachGeometry.bestSnap(spriteFrame: leftDrop,
                                  candidates: [palette], ownPID: 999) == nil,
          "attach: non-zero layer excluded")
    var tiny = window
    tiny.frame = PetRect(origin: PetPoint(x: 400, y: 300),
                         size: PetSize(width: 200, height: 120))
    check(AttachGeometry.bestSnap(spriteFrame: leftDrop,
                                  candidates: [tiny], ownPID: 999) == nil,
          "attach: tiny window excluded")

    // Overlapping windows: the front one wins a near tie.
    var behind = window; behind.windowID = 7; behind.zIndex = 5
    let tie = AttachGeometry.bestSnap(spriteFrame: leftDrop,
                                      candidates: [behind, window], ownPID: 999)
    checkEqual(tie?.windowID, 42, "attach: front window wins near tie")

    // Follow: window moves/resizes, ratio preserved, grip kept.
    let moved = PetRect(origin: PetPoint(x: 100, y: 100),
                        size: PetSize(width: 600, height: 400))
    let followed = AttachGeometry.origin(edge: .left, ratio: 0.5,
                                         spriteSize: sprite, window: moved)
    checkEqual(followed, PetPoint(x: 100 - 112,
                                  y: 100 + 200 - 64.4),
               "attach: follow preserves ratio on move/resize")
    // Ratio extremes clamp so the sprite never slides past a corner.
    let corner = AttachGeometry.origin(edge: .right, ratio: 1,
                                       spriteSize: sprite, window: moved)
    check(corner.y <= moved.maxY - sprite.height * 0.65 + 0.001,
          "attach: ratio 1 clamps at top corner")

    // Follow clamp: window mostly off-screen rescues the pet.
    let screen = PetRect(origin: .zero, size: PetSize(width: 1440, height: 900))
    let offWindow = PetRect(origin: PetPoint(x: 1400, y: 300),
                            size: PetSize(width: 900, height: 600))
    let rescued = AttachGeometry.followOrigin(
        edge: .right, ratio: 0.5, spriteSize: sprite,
        window: offWindow, screens: [screen])
    check(rescued.x + sprite.width <= screen.maxX,
          "attach: follow clamps pet back on-screen")
    // Full-screen window edge: the grip-only overhang would leave
    // the pet mostly off-screen, so follow clamps it just inside
    // the screen edge, still hugging the window's edge.
    let full = PetRect(origin: .zero, size: PetSize(width: 1440, height: 900))
    let grip = AttachGeometry.followOrigin(
        edge: .right, ratio: 0.5, spriteSize: sprite,
        window: full, screens: [screen])
    check(grip.x + sprite.width <= screen.maxX && grip.x > screen.maxX - 200,
          "attach: full-screen edge clamps pet inside, hugging edge")
    // A half-visible overhang (window near but not at the screen
    // edge) is left exactly where the grip puts it.
    let nearEdge = PetRect(origin: PetPoint(x: 500, y: 300),
                           size: PetSize(width: 860, height: 600))
    let half = AttachGeometry.followOrigin(
        edge: .right, ratio: 0.5, spriteSize: sprite,
        window: nearEdge, screens: [screen])
    checkEqual(half.x, 1360 + 2 - 50,
               "attach: mostly-visible grip overhang left alone")

    // Presence classification: closed vs minimized/hidden vs
    // present vs suspended on another Space. A Space switch
    // must never detach (Carlton: swiping desktops pushed the
    // pet to the other desktop and detached it).
    func presence(infoExists: Bool = true, isOnScreen: Bool,
                  alpha: Double = 1, ownerHidden: Bool = false,
                  minimized: Bool? = nil,
                  spaceSwitch: Bool = false,
                  wasOffSpace: Bool = false)
        -> AttachedWindowPresence {
        AttachedWindowPresence.classify(
            signals: AttachedWindowSignals(
                infoExists: infoExists, isOnScreen: isOnScreen,
                alpha: alpha, ownerHidden: ownerHidden,
                minimized: minimized),
            spaceSwitchSincePresent: spaceSwitch,
            wasOffSpace: wasOffSpace)
    }
    checkEqual(presence(infoExists: false, isOnScreen: false), .gone,
               "attach: missing window info = gone")
    checkEqual(presence(infoExists: false, isOnScreen: false,
                        wasOffSpace: true), .gone,
               "attach: closed while on another Space = gone")
    checkEqual(presence(isOnScreen: true), .present,
               "attach: visible window = present")
    checkEqual(presence(isOnScreen: true, alpha: 0),
               .hiddenOrMinimized,
               "attach: transparent window = hidden")
    checkEqual(presence(isOnScreen: false, ownerHidden: true),
               .hiddenOrMinimized,
               "attach: hidden owner app = hidden")
    checkEqual(presence(isOnScreen: false, minimized: true),
               .hiddenOrMinimized,
               "attach: positively minimized = hidden")
    checkEqual(presence(isOnScreen: false, minimized: true,
                        spaceSwitch: true, wasOffSpace: true),
               .hiddenOrMinimized,
               "attach: minimized while away still detaches")
    checkEqual(presence(isOnScreen: false, spaceSwitch: true),
               .offSpace,
               "attach: off-screen after Space switch = suspended")
    checkEqual(presence(isOnScreen: false, wasOffSpace: true),
               .offSpace,
               "attach: still off-screen while suspended = suspended")
    checkEqual(presence(isOnScreen: false, minimized: false),
               .offSpace,
               "attach: not minimized (other Space/tab) = suspended")
    checkEqual(presence(isOnScreen: false), .missing,
               "attach: unexplained disappearance = missing (grace)")
    checkEqual(presence(isOnScreen: false, alpha: 0,
                        spaceSwitch: true),
               .hiddenOrMinimized,
               "attach: transparent off-screen = hidden, not suspended")

    // Returned-but-target-gone: back on the pet's Space after a
    // switch, target still missing => minimized/hidden while
    // away, detach. Still away, unsettled, tabbed, or no switch
    // after suspension => keep waiting.
    check(AttachSpacePolicy.shouldDetachReturnedTarget(
        wasOffSpace: true, panelOnActiveSpace: true,
        minimizedKnownNotMinimized: false,
        spaceChangedAfterSuspension: true,
        secondsSinceSpaceChange: 2),
        "space: returned, target gone = detach")
    check(!AttachSpacePolicy.shouldDetachReturnedTarget(
        wasOffSpace: true, panelOnActiveSpace: false,
        minimizedKnownNotMinimized: false,
        spaceChangedAfterSuspension: true,
        secondsSinceSpaceChange: 2),
        "space: still on another desktop = keep suspended")
    check(!AttachSpacePolicy.shouldDetachReturnedTarget(
        wasOffSpace: true, panelOnActiveSpace: true,
        minimizedKnownNotMinimized: false,
        spaceChangedAfterSuspension: true,
        secondsSinceSpaceChange: 0.2),
        "space: mid-transition readings do not detach")
    check(!AttachSpacePolicy.shouldDetachReturnedTarget(
        wasOffSpace: true, panelOnActiveSpace: true,
        minimizedKnownNotMinimized: true,
        spaceChangedAfterSuspension: true,
        secondsSinceSpaceChange: 2),
        "space: positively tabbed target keeps waiting")
    check(!AttachSpacePolicy.shouldDetachReturnedTarget(
        wasOffSpace: true, panelOnActiveSpace: true,
        minimizedKnownNotMinimized: false,
        spaceChangedAfterSuspension: false,
        secondsSinceSpaceChange: nil),
        "space: no switch after suspension = keep waiting")

    // Re-pin: target present here, panel left on old desktop.
    check(AttachSpacePolicy.shouldRepinPanels(
        targetPresent: true, panelOnActiveSpace: false,
        secondsSinceSpaceChange: 2, alreadyAttempted: false),
        "space: target carried across = re-pin panels")
    check(!AttachSpacePolicy.shouldRepinPanels(
        targetPresent: true, panelOnActiveSpace: true,
        secondsSinceSpaceChange: 2, alreadyAttempted: false),
        "space: panel already here = no re-pin")
    check(!AttachSpacePolicy.shouldRepinPanels(
        targetPresent: false, panelOnActiveSpace: false,
        secondsSinceSpaceChange: 2, alreadyAttempted: false),
        "space: target absent = no re-pin (suspended)")
    check(!AttachSpacePolicy.shouldRepinPanels(
        targetPresent: true, panelOnActiveSpace: false,
        secondsSinceSpaceChange: 0.2, alreadyAttempted: false),
        "space: re-pin waits for transition settle")
    check(!AttachSpacePolicy.shouldRepinPanels(
        targetPresent: true, panelOnActiveSpace: false,
        secondsSinceSpaceChange: 2, alreadyAttempted: true),
        "space: one re-pin attempt per switch")

    // Frame gate: compositor-transform samples (Mission
    // Control thumbnail, desktop swipe, tiling intermediate)
    // are held, never followed; the stable frame is frozen
    // and recovery is same-poll when the sample returns.
    let stable = PetRect(origin: PetPoint(x: 200, y: 150),
                         size: PetSize(width: 1000, height: 700))
    let fullScreen = PetRect(origin: .zero,
                             size: PetSize(width: 1512,
                                           height: 982))
    var gate = AttachFrameGate()
    // Ordinary move/resize: accepted at once.
    check(gate.decide(stable: stable,
                      sample: PetRect(
                          origin: PetPoint(x: 260, y: 180),
                          size: PetSize(width: 1000, height: 700)),
                      mousePressed: false, now: 0),
          "gate: ordinary window move accepted")
    check(gate.decide(stable: stable,
                      sample: PetRect(
                          origin: PetPoint(x: 200, y: 150),
                          size: PetSize(width: 900, height: 700)),
                      mousePressed: false, now: 0),
          "gate: aspect-changing resize accepted")
    // Mission Control thumbnail: deep uniform shrink, held
    // even under a press (clicking the thumbnail), and held
    // past the ordinary settle time.
    let thumb = PetRect(origin: PetPoint(x: 420, y: 380),
                        size: PetSize(width: 500, height: 350))
    check(!gate.decide(stable: stable, sample: thumb,
                       mousePressed: false, now: 10),
          "gate: MC thumbnail held")
    check(gate.isHolding, "gate: holding flag set in MC")
    check(!gate.decide(stable: stable, sample: thumb,
                       mousePressed: true, now: 11),
          "gate: pressing MC thumbnail does not adopt it")
    check(!gate.decide(stable: stable, sample: thumb,
                       mousePressed: false, now: 12),
          "gate: MC thumbnail held past ordinary settle")
    // Exit MC onto the same window: sample returns to the
    // stable frame and is accepted that very poll.
    check(gate.decide(stable: stable, sample: stable,
                      mousePressed: false, now: 12.1),
          "gate: MC exit recovery same poll")
    check(!gate.isHolding, "gate: holding cleared on recovery")
    // Desktop swipe: origin jumps with unchanged size, held;
    // bounce back to stable recovers at once.
    let swiped = PetRect(origin: PetPoint(x: 900, y: 150),
                         size: PetSize(width: 1000, height: 700))
    check(!gate.decide(stable: stable, sample: swiped,
                       mousePressed: false, now: 20),
          "gate: swipe offset held")
    check(gate.decide(stable: stable, sample: stable,
                      mousePressed: false, now: 20.3),
          "gate: swipe bounce-back accepted at once")
    // Same jump under a hand drag: accepted (window flick).
    check(gate.decide(stable: stable, sample: swiped,
                      mousePressed: true, now: 21),
          "gate: pressed origin jump is a hand drag")
    // Tiling landing: abrupt size change held through the
    // animation intermediates, accepted once stable.
    let tiled = PetRect(origin: PetPoint(x: 0, y: 0),
                        size: PetSize(width: 756, height: 982))
    check(!gate.decide(stable: stable, sample: tiled,
                       mousePressed: false, now: 30),
          "gate: tiling landing held while settling")
    check(!gate.decide(stable: stable, sample: tiled,
                       mousePressed: false, now: 30.3),
          "gate: tiling still settling")
    check(gate.decide(stable: stable, sample: tiled,
                      mousePressed: false, now: 30.5),
          "gate: tiling accepted after settle")
    // Transition intermediates keep resetting the settle
    // clock: a moving suspect frame is never accepted.
    var gate2 = AttachFrameGate()
    for (i, scale) in [0.9, 0.8, 0.7, 0.6].enumerated() {
        let mid = PetRect(
            origin: PetPoint(x: 200 + Double(i) * 60, y: 150),
            size: PetSize(width: 1000 * scale,
                          height: 700 * scale))
        check(!gate2.decide(stable: stable, sample: mid,
                            mousePressed: false,
                            now: 40 + Double(i) * 0.4),
              "gate: transition intermediate \\(i) held")
    }
    // Full-screen landing: deep scale but screen-sized, so
    // it settles at the ordinary rate, not the MC rate.
    var gate3 = AttachFrameGate()
    check(!gate3.decide(stable: stable, sample: fullScreen,
                        mousePressed: false, screens: [fullScreen],
                        now: 50),
          "gate: fullscreen landing held while settling")
    check(gate3.decide(stable: stable, sample: fullScreen,
                       mousePressed: false, screens: [fullScreen],
                       now: 50.5),
          "gate: fullscreen accepted after ordinary settle")
    // Genuine deep zoom (not MC): eventually accepted.
    var gate4 = AttachFrameGate()
    check(!gate4.decide(stable: stable, sample: thumb,
                        mousePressed: false, now: 60),
          "gate: deep zoom held at first")
    check(gate4.decide(stable: stable, sample: thumb,
                       mousePressed: false, now: 64.1),
          "gate: deep zoom accepted after deep settle")
    // Panel behaviour: transient + ignoresCycle at every
    // level (hidden in Mission Control), Space association
    // only from joinsAllSpaces.
    let single = AttachPanelBehaviorPolicy.behavior(
        joinsAllSpaces: false)
    check(single.transient && single.ignoresCycle
          && single.fullScreenAuxiliary
          && !single.joinsAllSpaces,
          "panels: attached behaviour transient, single Space")
    let all = AttachPanelBehaviorPolicy.behavior(
        joinsAllSpaces: true)
    check(all.transient && all.ignoresCycle && all.joinsAllSpaces,
          "panels: free behaviour transient, all Spaces")

    // Attached pet neither crawls nor sleeps; follow tick is faster.
    var attachedContext = PetBehaviourContext()
    attachedContext.isAttached = true
    check(!PetBehaviourMachine.mayMoveAutonomously(attachedContext),
          "attach: attached pet does not crawl")
    var machine = PetBehaviourMachine()
    var action = PetBehaviourAction.none
    for _ in 0..<200 {
        action = machine.tick(dt: 1, context: attachedContext, randomUnit: 0)
    }
    check(action != .fallAsleep && machine.state == .idle,
          "attach: attached pet does not fall asleep")
    checkEqual(PetFramePolicy.tickInterval(behaviour: .idle, isAttached: true),
               1.0 / 30.0, "attach: follow tick cadence")
}

// MARK: - Perception: window matching / normalization

do {
    checkEqual(WindowMatching.cleaned("  周会 \u{3000} 纪要  "), "周会 纪要",
               "match: whitespace incl full-width collapses")
    checkEqual(WindowMatching.cleanedTitle("容灾方案 - Google Chrome",
                                           appName: "Google Chrome"),
               "容灾方案", "match: trailing app suffix stripped")
    checkEqual(WindowMatching.cleanedTitle("Google Chrome",
                                           appName: "Google Chrome"),
               "Google Chrome", "match: title equal to app kept")
    let a = AttachedWindowContext(appName: "腾讯会议",
                                  bundleID: "com.tencent.meeting",
                                  windowTitle: "周会")
    checkEqual(a.sourceLabel, "腾讯会议 · 周会", "match: source label app + title")
    let noTitle = AttachedWindowContext(appName: "腾讯会议", windowTitle: "")
    checkEqual(noTitle.sourceLabel, "腾讯会议",
               "match: source label falls back to app alone")
    check(WindowMatching.sameWindow(a, noTitle),
          "match: empty title (no permission) still same window")
    let other = AttachedWindowContext(appName: "腾讯会议",
                                      bundleID: "com.tencent.meeting",
                                      windowTitle: "评审会")
    check(!WindowMatching.sameWindow(a, other),
          "match: different title is a different binding")
    let otherApp = AttachedWindowContext(appName: "飞书",
                                         bundleID: "com.bytedance.feishu",
                                         windowTitle: "周会")
    check(!WindowMatching.sameWindow(a, otherApp),
          "match: different bundle id never matches")
}

// MARK: - Perception: OCR cleaning / dedup

do {
    let cleaned = OCRTextCleaner.clean(lines: [
        "  容灾演练计划  ", "", "容灾演练计划", "· — ·", "x",
        "RTO 目标 30 分钟", "议", "RTO目标30分钟",
    ])
    checkEqual(cleaned, "容灾演练计划\nRTO 目标 30 分钟\n议",
               "ocr: trim/dedupe/noise-drop, lone CJK kept")

    let first = ScreenTextEntry(capturedAt: Date(timeIntervalSince1970: 0),
                                appName: "腾讯会议", windowTitle: "周会",
                                text: "第一页\nRTO 30 分钟")
    let sameFrame = ScreenTextEntry(capturedAt: Date(timeIntervalSince1970: 60),
                                    appName: "腾讯会议", windowTitle: "周会",
                                    text: "第一页 RTO30分钟")
    let merged = OCRTextCleaner.merging(sameFrame, into: [first])
    check(!merged.changed && merged.entries.count == 1,
          "ocr: re-OCR of same frame does not stack")
    let richer = ScreenTextEntry(capturedAt: Date(timeIntervalSince1970: 120),
                                 appName: "腾讯会议", windowTitle: "周会",
                                 text: "第一页\nRTO 30 分钟\nRPO 5 分钟")
    let grown = OCRTextCleaner.merging(richer, into: [first])
    check(grown.changed && grown.entries.count == 1
          && grown.entries[0].text.contains("RPO"),
          "ocr: richer frame replaces contained earlier text")
    let nextSlide = ScreenTextEntry(capturedAt: Date(timeIntervalSince1970: 180),
                                    appName: "腾讯会议", windowTitle: "周会",
                                    text: "第二页 切换步骤")
    checkEqual(OCRTextCleaner.merging(nextSlide, into: [first]).entries.count, 2,
               "ocr: different slide appends")

    // Window-hash dedup keeps exact semantics at daily-record
    // scale (300 entries): exact dup dropped, contained dropped,
    // richer replaces, mid-text containment found via stride index.
    func entry(_ text: String, _ t: TimeInterval) -> ScreenTextEntry {
        ScreenTextEntry(capturedAt: Date(timeIntervalSince1970: t),
                        appName: "微信", windowTitle: "聊天", text: text)
    }
    let longA = String(repeating: "项目进度预算风险讨论纪要内容说明文字", count: 40)
    let longB = String(repeating: "另一窗口的聊天记录回复建议拟稿上下文", count: 40)
    let midContained = String(longA.dropFirst(200).prefix(300))
    let dedupedAll = OCRTextCleaner.deduped([
        entry(longA, 0), entry(longB, 1), entry(longA, 2),
        entry(midContained, 3), entry(longB + "新增补充", 4),
    ])
    checkEqual(dedupedAll.count, 2,
               "ocr: deduped drops exact + mid-contained, richer replaces")
    check(dedupedAll[1].text.hasSuffix("新增补充"),
          "ocr: deduped replacement keeps richer text in place")
    // Scan-order semantics: an earlier replaceable entry wins
    // over a later entry that contains the new text.
    let ordered = OCRTextCleaner.merging(
        entry("短句甲加乙", 2),
        into: [entry("短句甲", 0),
               entry("短句甲加乙加丙完整版内容", 1)])
    check(ordered.changed && ordered.entries.count == 2
          && ordered.entries[0].text == "短句甲加乙",
          "ocr: merging scan order preserved (replace before dup)")
}

// MARK: - Perception: minutes source/screen-text composition + compat

do {
    let source = AttachedWindowContext(appName: "腾讯会议", windowTitle: "周会")
    let entry = ScreenTextEntry(
        capturedAt: Date(timeIntervalSince1970: 1_767_225_600),
        appName: "腾讯会议", windowTitle: "周会", text: "RTO 30 分钟")
    let tz = TimeZone(secondsFromGMT: 8 * 3600)!
    let composed = MinutesSourceComposer.applying(
        source: source, screenTexts: [entry],
        to: "> 核心结论\n\n## 议题\n内容", isChinese: true, timeZone: tz)
    check(composed.hasPrefix("> 来源：腾讯会议 · 周会\n"),
          "minutes: source header prepended")
    check(composed.contains("## 画面文字")
          && composed.contains("> 来源：腾讯会议 · 周会 · 2026-01-01 08:00")
          && composed.contains("RTO 30 分钟"),
          "minutes: screen-text section with attribution")
    let twice = MinutesSourceComposer.applying(
        source: source, screenTexts: [entry], to: composed,
        isChinese: true, timeZone: tz)
    checkEqual(twice, composed, "minutes: composition idempotent")
    checkEqual(MinutesSourceComposer.strippingManaged(from: composed),
               "> 核心结论\n\n## 议题\n内容",
               "minutes: managed parts strip back to LLM body")
    checkEqual(MinutesSourceComposer.applying(
        source: nil, screenTexts: [], to: "正文", isChinese: true), "正文",
        "minutes: no source/no OCR leaves document untouched")
    checkEqual(MinutesSourceComposer.contextBlock(
        source: nil, screenTexts: [], isChinese: true), "",
        "minutes: empty context block keeps prompt unchanged")
    check(MinutesSourceComposer.contextBlock(
        source: source, screenTexts: [entry], isChinese: true)
        .contains("来源窗口：腾讯会议 · 周会"),
        "minutes: context block carries source")

    // Recording compat: legacy JSON without sourceContext decodes;
    // new field round-trips.
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let legacy = """
    {"id":"r1","kind":"meeting","title":"t","startedAt":"2026-12-23T10:00:00Z",
     "directoryName":"r1"}
    """
    let legacyRec = try? decoder.decode(Recording.self, from: Data(legacy.utf8))
    check(legacyRec != nil && legacyRec?.sourceContext == nil,
          "compat: legacy recording decodes with nil source")
    var rec = Recording(id: "r2", kind: .meeting, title: "t",
                        startedAt: Date(timeIntervalSince1970: 0),
                        endedAt: nil, directoryName: "r2")
    rec.sourceContext = source
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let roundTrip = (try? encoder.encode(rec)).flatMap {
        try? decoder.decode(Recording.self, from: $0)
    }
    checkEqual(roundTrip?.sourceContext?.sourceLabel, "腾讯会议 · 周会",
               "compat: sourceContext round-trips")
    check(LibraryMarkdown.document(recording: rec, segments: [])
            .contains("> 来源：腾讯会议 · 周会"),
          "compat: markdown export carries source line")
}

// MARK: - Cross-track echo dedup （外放回声）

do {
    let sys = final("我们需要在周五之前完成容灾演练。", track: .system, start: 10, end: 13)

    // Identical echo, mic lagging the system track slightly.
    check(CrossTrackEchoFilter.isEcho(
        mic: final("我们需要在周五之前完成容灾演练。", track: .mic, start: 10.3, end: 13.2),
        reference: [sys]),
        "echo: identical mic sentence suppressed")

    // Punctuation / casing differences normalize away.
    let sysEN = final("We need the failover drill done by Friday.",
                      track: .system, start: 10, end: 13)
    check(CrossTrackEchoFilter.isEcho(
        mic: final("we need the failover drill done by friday",
                   track: .mic, start: 10.2, end: 13.1),
        reference: [sysEN]),
        "echo: punctuation/case-only difference suppressed")
    checkEqual(CrossTrackEchoFilter.similarity(
        "We need the drill, by Friday!", "we need the drill by friday"),
        1.0, "echo: normalized similarity ignores punctuation/case")

    // Degraded echo ASR: homophone substitution + dropped tail.
    check(CrossTrackEchoFilter.isEcho(
        mic: final("这个方案的风险主要在数据同步延时和网络带宽两个方",
                   track: .mic, start: 10.4, end: 15.2),
        reference: [final("这个方案的风险主要在数据同步延迟和网络带宽两个方面。",
                          track: .system, start: 10, end: 15)]),
        "echo: degraded ASR echo suppressed")

    // Partial overlap: mic fragment contained in a longer system
    // utterance (live system partial as reference).
    check(CrossTrackEchoFilter.isEcho(
        mic: final("接下来看演练结果", track: .mic, start: 5, end: 7),
        reference: [partial("今天我们讨论容灾方案。接下来看演练结果，最后确认时间",
                            track: .system, start: 0, end: 12)]),
        "echo: mic fragment of system utterance suppressed")

    // Partial overlap with shifted boundaries / extra tail words.
    check(CrossTrackEchoFilter.isEcho(
        mic: final("需要在周五之前完成演练确认一下", track: .mic, start: 10.2, end: 13.4),
        reference: [final("我们需要在周五之前完成演练", track: .system, start: 10, end: 13)]),
        "echo: shifted partial overlap suppressed")

    // Mic VAD merged two sentences the system track split.
    check(CrossTrackEchoFilter.isEcho(
        mic: final("我们先看演练结果然后确认下一步安排", track: .mic, start: 10.3, end: 14.2),
        reference: [
            final("我们先看演练结果", track: .system, start: 10, end: 12),
            final("然后确认下一步安排", track: .system, start: 12.2, end: 14),
        ]),
        "echo: mic-merged system sentences suppressed")

    // Real person speaking different words at the same time: kept.
    check(!CrossTrackEchoFilter.isEcho(
        mic: final("演练的时间我觉得可以推迟到下周再安排", track: .mic, start: 10.5, end: 13),
        reference: [sys]),
        "echo: simultaneous different speech kept")

    // Short backchannel over the remote speaker: kept even though
    // the words appear in the system sentence.
    check(!CrossTrackEchoFilter.isEcho(
        mic: final("好的没问题", track: .mic, start: 10.5, end: 11.2),
        reference: [final("好的没问题那我们就按这个方案继续推进下去",
                          track: .system, start: 10, end: 14)]),
        "echo: short backchannel kept")

    // Person repeating the remote words after they finished
    // (outside the echo window): kept.
    check(!CrossTrackEchoFilter.isEcho(
        mic: final("我们需要在周五之前完成容灾演练。", track: .mic, start: 17, end: 20),
        reference: [sys]),
        "echo: repeat after window kept")

    // Mic sentence before the system sentence cannot be its echo.
    check(!CrossTrackEchoFilter.isEcho(
        mic: final("我们需要在周五之前完成容灾演练。", track: .mic, start: 5, end: 8),
        reference: [sys]),
        "echo: mic leading system kept")

    // Headphones / no system track: no reference, zero impact.
    let ownSpeech = final("我先说一下我的想法和接下来的安排", track: .mic, start: 10, end: 13)
    check(!CrossTrackEchoFilter.isEcho(mic: ownSpeech, reference: []),
          "echo: no reference is a no-op")
    checkEqual(CrossTrackEchoFilter.partitionMicSegments(
        [ownSpeech], reference: []).kept.map { $0.text },
        [ownSpeech.text], "echo: mic-only session keeps everything")

    // Mic segment containing the echo plus the user's own words:
    // kept whole rather than eating real speech.
    check(!CrossTrackEchoFilter.isEcho(
        mic: final("演练结果已经出来了我们明天再确认细节", track: .mic, start: 10.2, end: 14),
        reference: [final("演练结果已经出来了", track: .system, start: 10, end: 12)]),
        "echo: echo plus own words kept")

    // System segments themselves are never suppressed.
    checkEqual(CrossTrackEchoFilter.partitionMicSegments(
        [sys], reference: [sys]).kept.count, 1,
        "echo: system track passes through")

    // Mixed mic batch: echo dropped, own sentence kept, order kept.
    let echoSeg = final("我们需要在周五之前完成容灾演练。", track: .mic, start: 10.3, end: 13.2)
    let ownSeg = final("我补充一个关于网络带宽的问题", track: .mic, start: 13.5, end: 15)
    let partitioned = CrossTrackEchoFilter.partitionMicSegments(
        [echoSeg, ownSeg], reference: [sys])
    checkEqual(partitioned.kept.map { $0.text }, [ownSeg.text],
               "echo: mixed batch keeps own sentence")
    checkEqual(partitioned.suppressed.map { $0.text }, [echoSeg.text],
               "echo: mixed batch suppresses echo sentence")

    // Retro-removal: mic echo committed before the system final.
    let retroIDs = CrossTrackEchoFilter.echoSegmentIDs(
        in: [echoSeg, ownSeg, sys], reference: [sys])
    checkEqual(retroIDs, [echoSeg.id],
               "echo: retro removal targets only the mic echo")

    // A tiny verbatim slice of a long system utterance may be
    // the user saying a common phrase: kept (containment ratio).
    check(!CrossTrackEchoFilter.isEcho(
        mic: final("下周三之前完成交付", track: .mic, start: 10.5, end: 12),
        reference: [final("我们先回顾上周的进展然后确认下周三之前完成交付这个目标有没有风险以及需要哪些支持",
                          track: .system, start: 10, end: 18)]),
        "echo: tiny contained phrase kept")

    // Whisper purge: entries the removed echo dominates go, the
    // user's own words around it stay.
    check(CrossTrackEchoFilter.isMostlyEchoText(
        "我们需要在周五之前完成容灾演练。", removed: [echoSeg]),
        "echo: whisper entry that is the echo purged")
    check(!CrossTrackEchoFilter.isMostlyEchoText(
        "我想问一下我们需要在周五之前完成容灾演练这个安排能不能推迟一周再确认",
        removed: [echoSeg]),
        "echo: whisper entry with own words kept")

    // Notice throttling.
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    check(CrossTrackEchoFilter.shouldShowNotice(lastShownAt: nil, now: t0),
          "echo: first notice shows")
    check(!CrossTrackEchoFilter.shouldShowNotice(
        lastShownAt: t0, now: t0.addingTimeInterval(30)),
        "echo: notice throttled within window")
    check(CrossTrackEchoFilter.shouldShowNotice(
        lastShownAt: t0, now: t0.addingTimeInterval(61)),
        "echo: notice re-shows after throttle window")

    // Similarity sanity: different sentences score far below threshold.
    check(CrossTrackEchoFilter.similarity(
        "我们需要在周五之前完成容灾演练", "演练的时间我觉得可以推迟到下周再安排") < 0.5,
        "echo: different sentences score low")
}


// MARK: - Pet panel / aux menu placement (v0.14.4 feedback 1+7)

do {
    let screen = PetRect(origin: .zero,
                         size: PetSize(width: 1440, height: 900))
    let sprite = PetSize(width: 160, height: 140)

    // Tight panel: sprite centred, no menu slab above the body.
    checkEqual(PetPanelGeometry.panelSize,
               PetSize(width: 240, height: 168),
               "panel: fixed tight size")
    checkEqual(PetPanelGeometry.spriteOrigin, PetPoint(x: 40, y: 14),
               "panel: sprite centred in panel")

    // Body-aware clamp: pushed to the top, the visual body hugs
    // the visible top while transparent margin hangs off-screen.
    let top = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: 600, y: 5000), screens: [screen])
    let visualTop = top.y + PetPanelGeometry.visualRect.origin.y
        + PetPanelGeometry.visualRect.size.height
    checkEqual(visualTop, 900 - 4, "panel: body hugs screen top")
    check(top.y + PetPanelGeometry.panelSize.height > 900,
          "panel: transparent top margin may leave the screen")
    // Bottom/left/right hug the same way.
    let bottom = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: 600, y: -5000), screens: [screen])
    checkEqual(bottom.y + PetPanelGeometry.visualRect.origin.y, 4,
               "panel: feet hug screen bottom")
    let left = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: -5000, y: 400), screens: [screen])
    checkEqual(left.x + PetPanelGeometry.visualRect.origin.x, 4,
               "panel: body hugs screen left")
    let right = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: 5000, y: 400), screens: [screen])
    checkEqual(right.x + PetPanelGeometry.visualRect.origin.x
               + PetPanelGeometry.visualRect.size.width, 1440 - 4,
               "panel: body hugs screen right")
    // Origin bounds agree with the clamp extremes.
    let bounds = PetPanelGeometry.originBounds(screen: screen)
    checkEqual(bounds.maxY, top.y, "panel: origin bounds ceiling = clamp")
    checkEqual(bounds.minY, bottom.y, "panel: origin bounds floor = clamp")
    checkEqual(bounds.minX, left.x, "panel: origin bounds left = clamp")
    checkEqual(bounds.maxX, right.x, "panel: origin bounds right = clamp")

    // Aux placement: attached at the top edge, the card goes
    // below the pet, fully on-screen, not covering it. (The
    // menu itself is a native NSMenu now; AppKit places it.)
    let menuSize = PetSize(width: PetAuxGeometry.width,
                           height: 340)
    let topSprite = PetRect(origin: PetPoint(x: 640, y: 746),
                            size: sprite)
    let below = PetAuxGeometry.place(contentSize: menuSize,
                                     sprite: topSprite,
                                     screens: [screen])
    checkEqual(below.side, .below, "aux: top-edge card opens below")
    checkEqual(below.frame.intersectionArea(with: topSprite), 0,
               "aux: card does not cover the pet")
    check(below.frame.minX >= 8 && below.frame.maxX <= 1440 - 8
          && below.frame.minY >= 8 && below.frame.maxY <= 900 - 8,
          "aux: card fully inside visible screen")

    // Bottom edge: menu above. Left/right edges: clamped in,
    // still no pet overlap.
    let bottomSprite = PetRect(origin: PetPoint(x: 640, y: 14),
                               size: sprite)
    let above = PetAuxGeometry.place(contentSize: menuSize,
                                     sprite: bottomSprite,
                                     screens: [screen])
    checkEqual(above.side, .above, "aux: bottom-edge card opens above")
    checkEqual(above.frame.intersectionArea(with: bottomSprite), 0,
               "aux: above card does not cover the pet")
    for (name, origin) in [("left", PetPoint(x: -36, y: 380)),
                           ("right", PetPoint(x: 1316, y: 380)),
                           ("corner", PetPoint(x: 1316, y: 746))] {
        let s = PetRect(origin: origin, size: sprite)
        let placed = PetAuxGeometry.place(contentSize: menuSize,
                                          sprite: s, screens: [screen])
        checkEqual(placed.frame.intersectionArea(with: s), 0,
                   "aux: \(name)-edge card avoids the pet")
        check(placed.frame.minX >= 8 && placed.frame.maxX <= 1432
              && placed.frame.minY >= 8 && placed.frame.maxY <= 892,
              "aux: \(name)-edge card fully on-screen")
    }

    // Multi-screen: pet on the second display keeps its menu
    // on that display.
    let second = PetRect(origin: PetPoint(x: 1440, y: 0),
                         size: PetSize(width: 1280, height: 800))
    let farSprite = PetRect(origin: PetPoint(x: 2000, y: 646),
                            size: sprite)
    let far = PetAuxGeometry.place(contentSize: menuSize,
                                   sprite: farSprite,
                                   screens: [screen, second])
    check(far.frame.minX >= 1440 && far.frame.maxX <= 2720 - 8
          && far.frame.maxY <= 800 - 8,
          "aux: card stays on the pet's screen")

    // Small screen: capped + scrollable instead of clipped.
    let tiny = PetRect(origin: .zero,
                       size: PetSize(width: 800, height: 320))
    let capped = PetAuxGeometry.place(
        contentSize: menuSize,
        sprite: PetRect(origin: PetPoint(x: 320, y: 90), size: sprite),
        screens: [tiny])
    check(capped.scrollable, "aux: oversize card scrolls on small screen")
    check(capped.frame.size.height <= 320 - 16,
          "aux: capped card fits visible height")

    checkEqual(PetAuxContentSize.chip.width, 232,
               "aux: fixed chip width")
    checkEqual(PetAuxContentSize.cardWidth, 216,
               "aux: card width inside shadow margins")
}

// MARK: - Attach inside/outside perch (feedback 4)

do {
    let screen = PetRect(origin: .zero,
                         size: PetSize(width: 1440, height: 900))
    let sprite = PetSize(width: 160, height: 140)
    func side(_ edge: AttachEdge, _ window: PetRect,
              screens: [PetRect] = [screen],
              previous: AttachSide? = nil) -> AttachSide {
        AttachGeometry.placementSide(edge: edge, ratio: 0.5,
                                     spriteSize: sprite,
                                     window: window, screens: screens,
                                     previous: previous)
    }
    // Window flush with each screen edge: perch inside.
    let flushLeft = PetRect(origin: .zero,
                            size: PetSize(width: 900, height: 900))
    checkEqual(side(.left, flushLeft), .inside,
               "side: flush left edge perches inside")
    checkEqual(side(.top, flushLeft), .inside,
               "side: flush top edge perches inside")
    checkEqual(side(.bottom, flushLeft), .inside,
               "side: flush bottom edge perches inside")
    let flushRight = PetRect(origin: PetPoint(x: 540, y: 0),
                             size: PetSize(width: 900, height: 900))
    checkEqual(side(.right, flushRight), .inside,
               "side: flush right edge perches inside")
    // Room outside: perch outside (all four edges).
    let centred = PetRect(origin: PetPoint(x: 400, y: 250),
                          size: PetSize(width: 640, height: 400))
    for edge in [AttachEdge.left, .right, .top, .bottom] {
        checkEqual(side(edge, centred), .outside,
                   "side: room outside \(edge) perches outside")
    }
    // A sliver of desktop is not room: inside.
    let sliver = PetRect(origin: PetPoint(x: 60, y: 250),
                         size: PetSize(width: 640, height: 400))
    checkEqual(side(.left, sliver), .inside,
               "side: 60pt sliver is not outside room")
    // Shared monitor seam stays on the target window's display:
    // never push the pet onto the neighbouring monitor just because
    // another display touches that edge.
    let neighbour = PetRect(origin: PetPoint(x: 1440, y: 0),
                            size: PetSize(width: 1280, height: 900))
    checkEqual(side(.right, flushRight, screens: [screen, neighbour]),
               .inside,
               "side: shared monitor seam keeps pet inside target display")
    // Hysteresis: near-threshold gap keeps the previous side.
    let borderline = PetRect(origin: PetPoint(x: 100, y: 250),
                             size: PetSize(width: 640, height: 400))
    checkEqual(side(.left, borderline, previous: .inside), .inside,
               "side: hysteresis holds inside")
    checkEqual(side(.left, borderline, previous: .outside), .outside,
               "side: hysteresis holds outside")

    // Inside origins mirror the grip across the edge.
    let inLeft = AttachGeometry.origin(edge: .left, side: .inside,
                                       ratio: 0.5, spriteSize: sprite,
                                       window: flushLeft)
    checkEqual(inLeft.x, -48,
               "side: inside-left body hugs the edge")
    let inRight = AttachGeometry.origin(edge: .right, side: .inside,
                                        ratio: 0.5, spriteSize: sprite,
                                        window: flushRight)
    checkEqual(inRight.x + sprite.width, 1440 + 48,
               "side: inside-right body hugs the edge")
    let inTop = AttachGeometry.origin(edge: .top, side: .inside,
                                      ratio: 0.5, spriteSize: sprite,
                                      window: flushLeft)
    check(abs(inTop.y + sprite.height - 943.6) < 0.001,
          "side: inside-top dome hugs the edge (no blank gap)")
    let inBottom = AttachGeometry.origin(edge: .bottom, side: .inside,
                                         ratio: 0.5, spriteSize: sprite,
                                         window: flushLeft)
    check(abs(inBottom.y - -32.4) < 0.001,
          "side: inside-bottom body hugs the edge")
    // Body-to-edge gap is hugGap on ALL edges and sides —
    // top-inside included (window flush with screen top,
    // under the menu bar: dome hugGap below the top edge).
    let hugWindow = PetRect(origin: PetPoint(x: 200, y: 150),
                            size: PetSize(width: 800, height: 600))
    let c = AttachGeometry.bodyCentre(spriteSize: sprite)
    let r = AttachGeometry.bodyRadius
    for edge in [AttachEdge.left, .right, .top, .bottom] {
        for side in [AttachSide.inside, .outside] {
            let o = AttachGeometry.origin(
                edge: edge, side: side, ratio: 0.5,
                spriteSize: sprite, window: hugWindow)
            let gap: Double
            switch (edge, side) {
            case (.left, .outside):
                gap = hugWindow.minX - (o.x + c.x + r)
            case (.left, .inside):
                gap = (o.x + c.x - r) - hugWindow.minX
            case (.right, .outside):
                gap = (o.x + c.x - r) - hugWindow.maxX
            case (.right, .inside):
                gap = hugWindow.maxX - (o.x + c.x + r)
            case (.top, .outside):
                gap = (o.y + c.y - r) - hugWindow.maxY
            case (.top, .inside):
                gap = hugWindow.maxY - (o.y + c.y + r)
            case (.bottom, .outside):
                gap = hugWindow.minY - (o.y + c.y + r)
            case (.bottom, .inside):
                gap = (o.y + c.y - r) - hugWindow.minY
            }
            check(abs(gap - AttachGeometry.hugGap) < 0.001,
                  "hug: \(edge)/\(side) gap == hugGap")
            // Strand anchor lands exactly on the edge line.
            let anchor = AttachGeometry.anchorOffset(
                edge: edge, side: side, spriteSize: sprite)
            let anchorOnEdge: Double
            switch edge {
            case .left: anchorOnEdge = o.x + anchor - hugWindow.minX
            case .right: anchorOnEdge = o.x + anchor - hugWindow.maxX
            case .top: anchorOnEdge = o.y + anchor - hugWindow.maxY
            case .bottom: anchorOnEdge = o.y + anchor - hugWindow.minY
            }
            check(abs(anchorOnEdge) < 0.001,
                  "hug: \(edge)/\(side) anchor on edge line")
        }
    }
    // bestSnap carries the side for a flush window.
    let drop = PetRect(origin: PetPoint(x: -60, y: 380), size: sprite)
    let candidate = WindowCandidate(
        windowID: 9, pid: 100, appName: "微信", bundleID: nil,
        title: "", frame: flushLeft, layer: 0, isOnScreen: true,
        zIndex: 0)
    let snap = AttachGeometry.bestSnap(spriteFrame: drop,
                                       candidates: [candidate],
                                       ownPID: 999, screens: [screen])
    checkEqual(snap?.side, .inside,
               "side: snap to flush window perches inside")
    // Magnet preview: feelers + pull grow as the edge nears,
    // and preview reach stays well past the body (regression:
    // body-hug anchor shrank feelers to hugGap and the magnet
    // vanished).
    check(AttachGeometry.magnetStrength(
        distance: AttachGeometry.snapThreshold) == 0,
          "magnet: zero strength at threshold")
    check(AttachGeometry.magnetStrength(distance: 0) == 1,
          "magnet: full strength on edge")
    check(AttachGeometry.magnetStrength(distance: 38) > 0.49
          && AttachGeometry.magnetStrength(distance: 38) < 0.51,
          "magnet: half strength halfway")
    // v0.14.5 feel, restored exactly at Carlton's request
    // (PR17's stronger/wider magnet was reverted).
    check(AttachGeometry.snapThreshold == 76,
          "magnet: v0.14.5 trigger range 76pt")
    check(AttachGeometry.magnetPull(distance: 76) == 0.15,
          "magnet: v0.14.5 lean at threshold")
    check(AttachGeometry.magnetPull(distance: 0) == 0.6,
          "magnet: v0.14.5 pull up close, cursor still in charge")
    check(AttachGeometry.magnetPull(distance: 20)
          > AttachGeometry.magnetPull(distance: 60),
          "magnet: pull grows nearer")
    check(AttachGeometry.feelerReach(strength: 0) == 16,
          "magnet: v0.14.5 feelers at first trigger")
    check(AttachGeometry.feelerReach(strength: 1) == 46,
          "magnet: v0.14.5 feelers up close")
    check(AttachGeometry.feelerReach(strength: 1)
          > AttachGeometry.hugGap * 10,
          "magnet: preview reach >> attached hug gap")
    for edge in [AttachEdge.left, .right, .top, .bottom] {
        for side in [AttachSide.inside, .outside] {
            let dir = AttachGeometry.feelerDirection(
                edge: edge, side: side)
            // Feeler points the same way as the attached
            // anchor sits from the body centre.
            let anchor = AttachGeometry.anchorOffset(
                edge: edge, side: side, spriteSize: sprite)
            let centre = (edge == .left || edge == .right)
                ? c.x : c.y
            check((anchor - centre) * dir > 0,
                  "magnet: \(edge)/\(side) feeler toward window")
        }
    }
}

// MARK: - Hover stability (feedback 2)

do {
    // Latch: enter on the body, stay through the outline band,
    // leave only beyond the expanded exit zone.
    var latch = PetHoverLatch()
    check(latch.update(normalizedX: 0.5, normalizedY: 0.54),
          "hover: enters on body centre")
    check(latch.update(normalizedX: 0.5 + 0.21 + 0.05,
                       normalizedY: 0.54),
          "hover: outline band keeps hover (hysteresis)")
    check(!latch.update(normalizedX: 0.98, normalizedY: 0.54),
          "hover: far outside exits")
    check(!latch.update(normalizedX: 0.5 + 0.21 + 0.05,
                        normalizedY: 0.54),
          "hover: outline band alone does not re-enter")

    // Lean: zero at the centre, continuous across it (no
    // left/right sign flip), bounded.
    let centre = PetLeanPolicy.vector(cursorOffset: .zero,
                                      gazeOffset: .zero)
    checkEqual(centre, .zero, "lean: centred cursor leans nowhere")
    var previous = PetLeanPolicy.vector(
        cursorOffset: PetPoint(x: -60, y: 0), gazeOffset: .zero)
    var maxStep = 0.0
    for x in stride(from: -59.0, through: 60.0, by: 1.0) {
        let v = PetLeanPolicy.vector(
            cursorOffset: PetPoint(x: x, y: 0), gazeOffset: .zero)
        maxStep = max(maxStep, abs(v.x - previous.x))
        previous = v
    }
    check(maxStep < 0.02,
          "lean: crossing the centre is continuous (max step \(maxStep))")
    check(abs(previous.x) <= 0.3, "lean: bounded strength")

    // Shy glance: one smooth sweep, sign fixed, no square wave.
    var signs: Set<Int> = []
    var lastX = 0.0
    var maxGlanceStep = 0.0
    for step in 0...100 {
        let t = PetHoverLook.start
            + Double(step) / 100 * PetHoverLook.duration
        guard let look = PetHoverLook.look(hoverTime: t,
                                           cursorSide: 40) else {
            continue
        }
        if abs(look.x) > 0.05 { signs.insert(look.x > 0 ? 1 : -1) }
        maxGlanceStep = max(maxGlanceStep, abs(look.x - lastX))
        lastX = look.x
    }
    checkEqual(signs.count, 1, "glance: direction never flips")
    check(maxGlanceStep < 0.08,
          "glance: smooth sweep (max step \(maxGlanceStep))")
    check(PetHoverLook.look(hoverTime: 0.05, cursorSide: 40) == nil,
          "glance: quiet before the glance window")
    check(PetHoverLook.look(hoverTime: 2.0, cursorSide: 40) == nil,
          "glance: back to gaze following after")
}


// MARK: - Continuous watching policy (feedback 3)

do {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    // Start gate (2026-12-24 attach stack-overflow regression):
    // only attached + enabled + not already running may start;
    // a permission refresh must never re-enter the starter.
    check(ContinuousWatchPolicy.shouldStart(
        attached: true, enabled: true, alreadyRunning: false),
        "continuous: start when attached+enabled+idle")
    for (name, attached, enabled, running) in [
        ("detached", false, true, false),
        ("disabled", true, false, false),
        ("already running", true, true, true),
    ] {
        check(!ContinuousWatchPolicy.shouldStart(
            attached: attached, enabled: enabled,
            alreadyRunning: running),
            "continuous: no start when \(name)")
    }
    // Generation gate: a stopped loop's generation is stale,
    // so it cannot clear a newer loop's handle.
    var gate = ContinuousWatchGate()
    let first = gate.begin()
    check(gate.isCurrent(first), "continuous gate: first current")
    gate.invalidate()
    check(!gate.isCurrent(first),
          "continuous gate: stopped generation stale")
    let second = gate.begin()
    check(gate.isCurrent(second) && !gate.isCurrent(first),
          "continuous gate: only newest generation current")
    check(ContinuousWatchPolicy.shouldCapture(
        now: t0, lastCaptureAt: nil, attached: true, paused: false,
        enabled: true, authorized: true),
        "continuous: first capture after attach")
    check(!ContinuousWatchPolicy.shouldCapture(
        now: t0.addingTimeInterval(5), lastCaptureAt: t0,
        attached: true, paused: false, enabled: true,
        authorized: true),
        "continuous: throttled inside interval")
    check(ContinuousWatchPolicy.shouldCapture(
        now: t0.addingTimeInterval(ContinuousWatchPolicy.interval),
        lastCaptureAt: t0, attached: true, paused: false,
        enabled: true, authorized: true),
        "continuous: captures at interval")
    check(!ContinuousWatchPolicy.shouldCapture(
        now: t0.addingTimeInterval(ContinuousWatchPolicy.interval),
        lastCaptureAt: t0, attached: true, paused: false,
        enabled: true, authorized: true, offSpace: true),
        "continuous: no capture while suspended on another Space")
    for (name, paused, enabled, authorized, attached) in [
        ("paused", true, true, true, true),
        ("disabled", false, false, true, true),
        ("unauthorized degrades listen-only", false, true, false, true),
        ("detached", false, true, true, false),
    ] {
        check(!ContinuousWatchPolicy.shouldCapture(
            now: t0, lastCaptureAt: nil, attached: attached,
            paused: paused, enabled: enabled, authorized: authorized),
            "continuous: no capture when \(name)")
    }

    // Material change: new slide / new messages yes; clock tick
    // in a dense frame no; identical/empty no.
    let slide1 = (1...10).map { "第\($0)行内容" }.joined(separator: "\n")
    check(ContinuousWatchPolicy.isMaterialChange(
        previous: "", next: slide1),
        "continuous: first frame is material")
    check(!ContinuousWatchPolicy.isMaterialChange(
        previous: slide1, next: slide1),
        "continuous: identical frame is not material")
    check(!ContinuousWatchPolicy.isMaterialChange(
        previous: slide1, next: ""),
        "continuous: empty frame is not material")
    let clockTick = slide1.replacingOccurrences(
        of: "第10行内容", with: "12:46")
    check(!ContinuousWatchPolicy.isMaterialChange(
        previous: slide1, next: clockTick),
        "continuous: one-line churn in dense frame is noise")
    let slide2 = (11...20).map { "第\($0)行内容" }.joined(separator: "\n")
    check(ContinuousWatchPolicy.isMaterialChange(
        previous: slide1, next: slide2),
        "continuous: new slide is material")
    check(ContinuousWatchPolicy.isMaterialChange(
        previous: "你好\n在吗", next: "你好\n在吗\n明天十点开会"),
        "continuous: new chat line in small frame is material")

    // Summary one-liner.
    checkEqual(ContinuousWatchPolicy.summary(
        of: "容灾演练计划\nRTO 30 分钟\nRPO 5 分钟"),
        "容灾演练计划 · RTO 30 分钟 · RPO 5 分钟",
        "continuous: summary joins lines")
    check(ContinuousWatchPolicy.summary(
        of: String(repeating: "长", count: 300)).count <= 84,
        "continuous: summary bounded")

    // Entry cap keeps the latest.
    let many = (0..<80).map {
        ScreenTextEntry(capturedAt: t0.addingTimeInterval(Double($0)),
                        appName: "A", windowTitle: "T",
                        text: "frame \($0)")
    }
    let capped = OCRTextCleaner.capped(many)
    checkEqual(capped.count, ContinuousWatchPolicy.maxSessionEntries,
               "continuous: session entries capped")
    checkEqual(capped.last?.text, "frame 79",
               "continuous: cap keeps latest")

    // Hybrid AX + OCR perception policy (L1) & DraftFillOutcome (L2).
    check(ContinuousWatchPolicy.shouldCapture(
        now: t0.addingTimeInterval(ContinuousWatchPolicy.axInterval + 0.1),
        lastCaptureAt: t0, attached: true, paused: false,
        enabled: true, authorized: true,
        minInterval: ContinuousWatchPolicy.axInterval),
        "hybrid: AX mode honors shorter axInterval")
    check(!ContinuousWatchPolicy.shouldCapture(
        now: t0.addingTimeInterval(1.0),
        lastCaptureAt: t0, attached: true, paused: false,
        enabled: true, authorized: true,
        minInterval: ContinuousWatchPolicy.axInterval),
        "hybrid: AX interval throttle still holds")
    check(!HybridPerceptionPolicy.isSubstantialAXText(
        ["微信", "发送"], windowTitle: "微信"),
        "hybrid: chrome-only AX lines fall back to OCR")
    check(HybridPerceptionPolicy.isSubstantialAXText(
        ["张三：下午三点对一下发布清单", "好的，我先整理文档再同步"], windowTitle: "项目群"),
        "hybrid: real chat AX lines count as substantial")
    check(DraftFillOutcome.filledAXValue.succeeded
          && DraftFillOutcome.filledPasteboard.succeeded
          && !DraftFillOutcome.inputNotFound.succeeded
          && !DraftFillOutcome.needsAccessibilityPermission.succeeded,
          "hybrid: DraftFillOutcome succeeded semantics")

    // Context block: continuous wording, timestamps, budget.
    let entry = ScreenTextEntry(
        capturedAt: Date(timeIntervalSince1970: 1_767_225_600),
        appName: "微信", windowTitle: "项目群", text: "明天十点开会")
    let block = MinutesSourceComposer.contextBlock(
        source: AttachedWindowContext(appName: "微信",
                                      windowTitle: "项目群"),
        screenTexts: [entry], isChinese: true)
    check(block.contains("持续本地 OCR"),
          "continuous: context block states continuous local OCR")
    check(block.contains("微信 · 项目群 · 2026-"),
          "continuous: context entries carry source + timestamp")
    let huge = (0..<40).map {
        ScreenTextEntry(capturedAt: t0, appName: "A", windowTitle: "T",
                        text: String(repeating: "字", count: 1000)
                            + " \($0)")
    }
    check(MinutesSourceComposer.contextBlock(
        source: nil, screenTexts: huge, isChinese: true).count < 14000,
        "continuous: context block stays within prompt budget")

    // Native menu model: grouped, no entry lost in any state.
    func menuIDs(_ flags: PetMenuFlags) -> [PetMenuItemID] {
        PetNativeMenu.entries(flags: flags).flatMap(\.allIDs)
    }
    let idleAttached = menuIDs(PetMenuFlags(
        attached: true, continuousWatching: true,
        canViewScreenRecord: true))
    checkEqual(Array(idleAttached.prefix(3)),
               [.startMeeting, .startMemo, .importMedia],
               "menu: session group first")
    for id in [PetMenuItemID.watchingHeader, .perceptionDetails,
               .detailSummary, .detailPrivacy, .viewScreenRecord,
               .pauseResumeWatching, .continuousToggle, .detach,
               .outfit, .outfitOccasions, .outfitCorgi,
               .outfitWhale, .outfitNone,
               .activity, .activityQuiet, .activityLively,
               .openMain] {
        check(idleAttached.contains(id),
              "menu: attached continuous keeps \(id)")
    }
    check(!idleAttached.contains(.lookOnce),
          "menu: continuous on hides look-once (pause instead)")
    let lookOnceIDs = menuIDs(PetMenuFlags(attached: true))
    check(lookOnceIDs.contains(.lookOnce)
          && lookOnceIDs.contains(.continuousToggle)
          && !lookOnceIDs.contains(.pauseResumeWatching),
          "menu: continuous off keeps look-once + toggle")
    let permIDs = menuIDs(PetMenuFlags(
        attached: true, permissionNeeded: true,
        continuousWatching: true))
    check(permIDs.contains(.detailPermissionHint)
          && permIDs.contains(.openPermissionSettings)
          && permIDs.contains(.restartApp),
          "menu: permission guidance folded into details + rows")
    let activeIDs = menuIDs(PetMenuFlags(
        isActive: true, whisperAvailable: true, attached: true,
        continuousWatching: true, canViewScreenRecord: true))
    checkEqual(Array(activeIDs.prefix(4)),
               [.sessionStatus, .pauseResumeSession,
                .stopSession, .whisper],
               "menu: recording group first with whisper")
    check(!activeIDs.contains(.startMemo),
          "menu: recording hides start rows")
    let freeIDs = menuIDs(PetMenuFlags(canViewScreenRecord: true))
    check(freeIDs.contains(.attachHint)
          && freeIDs.contains(.viewScreenRecord)
          && !freeIDs.contains(.detach),
          "menu: unattached hint + record entry, no detach")
    // Checked state: outfit + activity + continuous.
    let checkedEntries = PetNativeMenu.entries(flags: PetMenuFlags(
        attached: true, continuousWatching: true,
        outfitChoice: .whale, activityLevel: .quiet))
    func findEntry(_ id: PetMenuItemID,
                   in entries: [PetMenuEntry]) -> PetMenuEntry? {
        for entry in entries {
            if entry.id == id { return entry }
            if case .submenu(let children) = entry.kind,
               let found = findEntry(id, in: children) {
                return found
            }
        }
        return nil
    }
    check(findEntry(.outfitWhale, in: checkedEntries)?.checked == true
          && findEntry(.outfitCorgi, in: checkedEntries)?.checked == false,
          "menu: outfit checkmark follows choice")
    check(findEntry(.activityQuiet, in: checkedEntries)?.checked == true
          && findEntry(.activityLively, in: checkedEntries)?.checked == false,
          "menu: activity checkmark follows level")
    check(findEntry(.continuousToggle, in: checkedEntries)?.checked == true,
          "menu: continuous toggle checked when on")
    // Separators group the menu (session / attach / pet).
    let separatorCount = PetNativeMenu.entries(
        flags: PetMenuFlags(attached: true,
                            continuousWatching: true))
        .filter { $0.kind == .separator }.count
    checkEqual(separatorCount, 3, "menu: group separators incl. voice")
}

// MARK: - Pet wardrobe / border runner / char grab / prompt
// (Carlton's five-point feedback on PR #16)

do {
    // Mixed bounds: top/left/right from the full frame, bottom
    // from the visible frame (Dock). Menu bar 37, Dock 70.
    let full = PetRect(origin: .zero,
                       size: PetSize(width: 1440, height: 900))
    let visible = PetRect(origin: PetPoint(x: 0, y: 70),
                          size: PetSize(width: 1440, height: 793))
    let mixed = PetPanelGeometry.mixedBounds(full: full,
                                             visible: visible)
    checkEqual(mixed.minX, 0, "bounds: left is full frame")
    checkEqual(mixed.maxX, 1440, "bounds: right is full frame")
    checkEqual(mixed.maxY, 900, "bounds: top is full frame, no menu-bar strip")
    checkEqual(mixed.minY, 70, "bounds: bottom respects Dock")
    // All four sides hug consistently against the mixed rect:
    // same 4pt margin top (into the menu-bar strip) as sides,
    // feet above the Dock at the bottom.
    let top = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: 600, y: 5000), screens: [mixed])
    checkEqual(top.y + PetPanelGeometry.visualRect.origin.y
               + PetPanelGeometry.visualRect.size.height,
               900 - 4, "bounds: dome hugs full-frame top")
    let bottom = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: 600, y: -5000), screens: [mixed])
    checkEqual(bottom.y + PetPanelGeometry.visualRect.origin.y,
               70 + 4, "bounds: feet rest above Dock")
    let left = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: -5000, y: 400), screens: [mixed])
    checkEqual(left.x + PetPanelGeometry.visualRect.origin.x, 4,
               "bounds: body hugs left")
    let right = PetPanelGeometry.clampPanelOrigin(
        PetPoint(x: 5000, y: 400), screens: [mixed])
    checkEqual(right.x + PetPanelGeometry.visualRect.origin.x
               + PetPanelGeometry.visualRect.size.width,
               1440 - 4, "bounds: body hugs right")
    let bounds = PetPanelGeometry.originBounds(screen: mixed)
    checkEqual(bounds.maxY, top.y,
               "bounds: origin ceiling = top clamp")
    checkEqual(bounds.minY, bottom.y,
               "bounds: origin floor = bottom clamp")
    // Tightened visual rect: no spare headroom above the hat.
    checkEqual(PetPanelGeometry.visualRect,
               PetRect(origin: PetPoint(x: 80, y: 28),
                       size: PetSize(width: 80, height: 100)),
               "bounds: visual rect tight to dome/hat/feet")

    // Wardrobe pick: occasions follows the festivals.
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2026, month: 12, day: 18),
               .santa, "wardrobe: Santa from Dec 18")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2026, month: 12, day: 26),
               .santa, "wardrobe: Santa through Dec 26")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2026, month: 12, day: 17),
               Optional<PetOutfit>.none, "wardrobe: bare before Dec 18")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2026, month: 12, day: 27),
               .corgi, "wardrobe: corgi debut Dec 27")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2027, month: 1, day: 9),
               .corgi, "wardrobe: corgi debut window 14 days")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2027, month: 1, day: 10),
               Optional<PetOutfit>.none, "wardrobe: debut window ends")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2028, month: 1, day: 3),
               .corgi, "wardrobe: corgi every New Year Jan 1-7")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2028, month: 7, day: 1),
               Optional<PetOutfit>.none, "wardrobe: whale never automatic, summer bare")
    // Full-year festival calendar (lunar table 2026-2030).
    for (y, m, d, want, name) in [
        (2027, 2, 5, PetOutfit.springFestival, "Spring eve window"),
        (2027, 2, 6, .springFestival, "Spring Festival 2027"),
        (2027, 2, 12, .springFestival, "Spring +6"),
        (2027, 2, 20, .lantern, "Lantern 2027"),
        (2027, 2, 14, .valentine, "Valentine"),
        (2027, 6, 1, .children, "Children's Day"),
        (2027, 6, 9, .dragonBoat, "Dragon Boat 2027"),
        (2027, 9, 15, .midAutumn, "Mid-Autumn 2027"),
        (2027, 10, 31, .halloween, "Halloween"),
        (2030, 2, 3, .springFestival, "Spring Festival 2030"),
    ] as [(Int, Int, Int, PetOutfit, String)] {
        checkEqual(PetWardrobe.pick(choice: .occasions,
                                    year: y, month: m, day: d),
                   want, "wardrobe: \(name)")
    }
    checkEqual(PetWardrobe.pick(choice: .occasions, year: 2027,
                                month: 7, day: 20,
                                birthdayMonth: 7, birthdayDay: 20),
               .birthday, "wardrobe: birthday cake hat")
    checkEqual(PetWardrobe.pick(choice: .occasions, year: 2027,
                                month: 12, day: 25,
                                birthdayMonth: 12, birthdayDay: 25),
               .birthday, "wardrobe: birthday beats Santa")
    // Deep redesign: labour/national/women's/qixi/
    // thanksgiving back with silhouette forms; Qingming
    // stays deleted (solemn) and falls back to occasions.
    for (m, d, want, name) in [
        (3, 8, PetOutfit.womensDay, "Women's Day bouquet"),
        (5, 1, .labour, "Labour workwear"),
        (8, 8, .qixi, "Qixi magpie bridge"),
        (10, 1, .nationalDay, "National Day flag"),
        (11, 25, .thanksgiving, "Thanksgiving harvest"),
    ] as [(Int, Int, PetOutfit, String)] {
        checkEqual(PetWardrobe.pick(choice: .occasions,
                                    year: 2027, month: m, day: d),
                   want, "wardrobe: \(name)")
    }
    checkEqual(PetWardrobe.thanksgivingDay(year: 2027), 25,
               "wardrobe: Thanksgiving 4th Thursday 2027")
    checkEqual(PetWardrobe.pick(choice: .occasions,
                                year: 2027, month: 4, day: 5),
                   Optional<PetOutfit>.none,
                   "wardrobe: Qingming stays bare")
    checkEqual(PetOutfitChoice.from(rawValue: "qingming"),
               .occasions,
               "wardrobe: stored qingming -> occasions")
    checkEqual(PetOutfit.allCases.count, 16,
               "wardrobe: Tako three + thirteen festival outfits")
    // Santa loose-part physics (Tako Christmas constants).
    check(PetSantaPhysics.bendGoal(sleeping: true, sorry: false,
          pop: 0, happy: false, grabbed: false) > 1,
          "santa: sleeping bend droops")
    check(PetSantaPhysics.swingGoal(velocityX: 800, thinking: false,
          listening: false, working: false, clock: 0) < -0.4,
          "santa: swing lags drag direction")
    check(PetSantaPhysics.bellGoal(swing: 0.4, velocityX: 0) < 0,
          "santa: bell counter-swings")
    check(PetSantaPhysics.joltImpulse(accelerationY: 100).bell == 0
          && PetSantaPhysics.joltImpulse(
              accelerationY: 10000).bell > 0,
          "santa: jolt flicks bell only when hard")
    // Whale water particles.
    checkEqual(PetWhaleWater.splashDrops(count: 6).count, 6,
               "whale: splash drops both sides")
    check(PetWhaleWater.ripple(index: 0, elapsed: 0.4) != nil
          && PetWhaleWater.ripple(index: 2, elapsed: 0.1) == nil,
          "whale: ripples stagger")
    check(PetWhaleWater.spoutDrop(lane: 0, phase: 0.5,
          height: 1)!.y > PetWhaleWater.spoutDrop(
              lane: 0, phase: 0.05, height: 1)!.y,
          "whale: spout droplets arc up then fall")
    // Attach ceremony (Tako Enchant parameters).
    check(PetAttachCeremony.jellyScale(elapsed: 0) < -0.2
          && PetAttachCeremony.jellyScale(elapsed: 0.85) == 0,
          "ceremony: jelly ripple decays and ends")
    checkEqual(PetAttachCeremony.spreadDuration, 0.75,
               "ceremony: ink spread 0.75s")
    checkEqual(PetAttachCeremony.gripPoint(edge: .right, along: 0.25).x, 1,
               "ceremony: grip on right edge")
    checkEqual(PetAttachCeremony.gripPoint(edge: .top, along: 0.25).y, 1,
               "ceremony: grip on top edge")
    // Window-drag strain: gentle drag lags, never flings;
    // Tako shake (4 reversals >2pt in 1.1s) flings off;
    // violent accel builds strain to fling; released decays.
    var gentle = AttachDragStrain()
    var gentleFling: PetPoint? = nil
    for _ in 0..<60 {
        gentleFling = gentle.step(dx: 8, dy: 0, dt: 1.0/60,
                                  pressed: true) ?? gentleFling
    }
    check(gentleFling == nil && gentle.lag.x < -3,
          "strain: steady drag lags behind, stays attached")
    // Ordinary nudging into place (small back-and-forth,
    // Carlton 2026-12-24) must never detach.
    var nudge = AttachDragStrain()
    var nudgeFling: PetPoint? = nil
    for i in 0..<240 {
        let dx = [6.0, 4, -5, -3, 5, -6, 3, -4][i % 8]
        nudgeFling = nudge.step(dx: dx, dy: 1, dt: 1.0/60,
                                pressed: true) ?? nudgeFling
    }
    check(nudgeFling == nil,
          "strain: ordinary nudging never detaches")
    // Normal drag start/stop transients and a fast steady
    // drag with a hard stop stay attached.
    var normal = AttachDragStrain()
    var normalFling: PetPoint? = nil
    for i in 0..<180 {
        let dx = i < 10 ? Double(i) * 2
            : i < 90 ? 20.0
            : i < 100 ? Double(100 - i) * 2 : 0.0
        normalFling = normal.step(dx: dx, dy: 0, dt: 1.0/60,
                                  pressed: true) ?? normalFling
    }
    check(normalFling == nil,
          "strain: fast drag + hard stop stays attached")
    // Deliberate violent shake: long legs, many reversals.
    var shake = AttachDragStrain()
    var shakeFling: PetPoint? = nil
    for i in 0..<200 where shakeFling == nil {
        let leg = (i / 6) % 2 == 0
        shakeFling = shake.step(dx: leg ? 16 : -16,
                                dy: 0, dt: 1.0/60, pressed: true)
    }
    check(shakeFling != nil && shakeFling!.y > 300,
          "strain: hard shake throws it off upward")
    var violent = AttachDragStrain()
    var violentFling: PetPoint? = nil
    for i in 0..<120 where violentFling == nil {
        violentFling = violent.step(
            dx: i % 2 == 0 ? 60 : 4, dy: i % 3 == 0 ? 40 : -30,
            dt: 1.0/60, pressed: true)
    }
    check(violentFling != nil,
          "strain: violent accel flings off")
    var released = AttachDragStrain()
    _ = released.step(dx: 30, dy: 0, dt: 1.0/60, pressed: true)
    for _ in 0..<120 {
        _ = released.step(dx: 0, dy: 0, dt: 1.0/60, pressed: false)
    }
    check(released.lag == .zero && released.strain == 0,
          "strain: release settles lag and strain to zero")
    // Explicit choice always wins, any day.
    checkEqual(PetWardrobe.pick(choice: .whale,
                                year: 2026, month: 12, day: 25),
               .whale, "wardrobe: manual whale beats Santa day")
    checkEqual(PetOutfitChoice.allCases.count, 4,
               "wardrobe: menu choices occasions/corgi/whale/none only")
    checkEqual(PetOutfitChoice.from(rawValue: "santa"),
               .occasions, "wardrobe: stored santa -> occasions")
    checkEqual(PetOutfitChoice.from(rawValue: "springFestival"),
               .occasions, "wardrobe: stored festival -> occasions")
    checkEqual(PetWardrobe.pick(choice: .none,
                                year: 2026, month: 12, day: 25),
               Optional<PetOutfit>.none, "wardrobe: none is bare on Santa day")
    checkEqual(PetOutfitChoice.from(rawValue: "bogus"),
               .occasions, "wardrobe: unknown choice -> occasions")
    checkEqual(PetOutfitChoice.from(rawValue: nil),
               .occasions, "wardrobe: unset choice -> occasions")
    // Migration from the old hat setting keeps the choice.
    checkEqual(PetOutfitChoice.migrated(fromHatStyle: "auto"),
               .occasions, "wardrobe: migrate auto")
    checkEqual(PetOutfitChoice.migrated(fromHatStyle: "christmas"),
               .occasions, "wardrobe: migrate christmas -> occasions")
    checkEqual(PetOutfitChoice.migrated(fromHatStyle: "none"),
               PetOutfitChoice.none, "wardrobe: migrate none")
    checkEqual(PetOutfitChoice.migrated(fromHatStyle: nil), Optional<PetOutfitChoice>.none,
               "wardrobe: migrate absent is nil")
    check(PetOutfitPolicy.tilt(turn: 0.55, leanX: 0,
                               sleeping: false) > 0,
          "wardrobe: tilt follows side turn")
    check(PetOutfitPolicy.tilt(turn: -0.55, leanX: 0,
                               sleeping: false) < 0,
          "wardrobe: tilt flips with attach side")
    check(abs(PetOutfitPolicy.tilt(turn: 5, leanX: 5,
                                   sleeping: true)) <= 0.55,
          "wardrobe: tilt bounded")
    // Entrance timeline (Tako showOff beats).
    checkEqual(PetOutfitEntrance.popIn(elapsed: 0.2, at: 0.35), 0,
               "entrance: apron hidden before its beat")
    check(PetOutfitEntrance.popIn(elapsed: 0.55, at: 0.35) > 1,
          "entrance: pop overshoots")
    checkEqual(PetOutfitEntrance.popIn(elapsed: 1, at: 0.35), 1,
               "entrance: pop settles at 1")
    check(PetOutfitEntrance.whaleSplashAt
          < PetOutfitEntrance.whaleApronAt
          && PetOutfitEntrance.whaleApronAt
              < PetOutfitEntrance.whaleTailAt
          && PetOutfitEntrance.whaleTailAt
              < PetOutfitEntrance.whaleSpoutAt
          && PetOutfitEntrance.whaleSpoutAt
              < PetOutfitEntrance.whaleCelebrateAt,
          "entrance: whale beats in Tako order")
    check(PetOutfitEntrance.splash(elapsed: 0.1) != nil
          && PetOutfitEntrance.splash(elapsed: 0.9) == nil,
          "entrance: splash crown lives 0.8s")
    check(PetOutfitEntrance.landingSplash(speed: 300) == nil,
          "entrance: gentle landing, no splash")
    let hard = PetOutfitEntrance.landingSplash(speed: 1250)
    check(hard != nil && hard!.widthRadii > 3 && hard!.drops >= 8,
          "entrance: hard landing, wide splash, many drops")
    checkEqual(PetOutfitEntrance.spoutHeight(elapsed: 0,
                                             power: 1), 0,
               "entrance: spout starts at zero")
    check(PetOutfitEntrance.spoutHeight(elapsed: 0.24,
                                        power: 1) > 0.9,
          "entrance: spout shoots up fast")
    checkEqual(PetOutfitEntrance.spoutHeight(elapsed: 2,
                                             power: 1), 0,
               "entrance: spout sinks back")

    // Border runner parameters per mode.
    let watching = AttachBorderPolicy.runner(mode: .watching,
                                             reduceMotion: false)
    checkEqual(watching.period, 5, "border: watching period")
    checkEqual(watching.tail, 0.09, "border: watching tail")
    check(watching.animated, "border: watching animates")
    let active = AttachBorderPolicy.runner(mode: .active,
                                           reduceMotion: false)
    checkEqual(active.period, 2.2, "border: active period")
    checkEqual(active.tail, 0.16, "border: active longer tail")
    check(active.period < watching.period
          && active.tail > watching.tail,
          "border: active hurries vs watching")
    let paused = AttachBorderPolicy.runner(mode: .paused,
                                           reduceMotion: false)
    check(paused.animated && paused.period > watching.period,
          "border: paused runner visible but slow")
    check(!AttachBorderPolicy.runner(mode: .watching,
                                     reduceMotion: true).animated,
          "border: Reduce Motion parks runner")
    let window = AttachBorderPolicy.strokeWindow(t: 0.5,
                                                 tail: 0.09)
    check(abs((window.end - window.start) - 0.09) < 0.0001,
          "border: stroke window keeps tail length")
    checkEqual(window.end, 0.5, "border: runner head at t")

    // Prompt-on-attach: once ever, only when un-authorized.
    check(ScreenCapturePromptPolicy.shouldPromptOnAttach(
            authorized: false, askedBefore: false),
          "prompt: first attach un-authorized asks")
    check(!ScreenCapturePromptPolicy.shouldPromptOnAttach(
            authorized: false, askedBefore: true),
          "prompt: never re-asks after refusal")
    check(!ScreenCapturePromptPolicy.shouldPromptOnAttach(
            authorized: true, askedBefore: false),
          "prompt: authorized is zero-disturbance")

    // Character grab: gating, selection, trajectory.
    check(PetCharGrab.shouldPlay(activityLively: true,
                                 reduceMotion: false,
                                 isWatching: true),
          "grab: lively watching plays")
    check(!PetCharGrab.shouldPlay(activityLively: false,
                                  reduceMotion: false,
                                  isWatching: true),
          "grab: quiet activity off")
    check(!PetCharGrab.shouldPlay(activityLively: true,
                                  reduceMotion: true,
                                  isWatching: true),
          "grab: Reduce Motion off")
    check(!PetCharGrab.shouldPlay(activityLively: true,
                                  reduceMotion: false,
                                  isWatching: false),
          "grab: detached off")
    checkEqual(PetCharGrab.characterLimit(isRecording: false),
               PetCharGrab.maxCharacters, "grab: full count idle")
    check(PetCharGrab.characterLimit(isRecording: true)
          < PetCharGrab.maxCharacters,
          "grab: shrinks while recording")
    checkEqual(PetCharGrab.characters(from: "明天十点开会",
                                      limit: 6).count, 6,
               "grab: real OCR characters picked")
    checkEqual(PetCharGrab.characters(from: "a b\nc", limit: 6),
               ["a", "b", "c"],
               "grab: whitespace skipped")
    check(PetCharGrab.characters(from: "   ", limit: 6).isEmpty,
          "grab: blank frame picks nothing")
    checkEqual(PetCharGrab.extensionAmount(elapsed: 0), 0,
               "grab: tentacle starts in")
    checkEqual(PetCharGrab.extensionAmount(
                   elapsed: PetCharGrab.reachDuration), 1,
               "grab: tentacle fully out at reach end")
    check(PetCharGrab.extensionAmount(
              elapsed: PetCharGrab.totalDuration) < 0.05,
          "grab: tentacle retracted by the end")
    let center = PetPoint(x: 80, y: 64)
    let dir = PetPoint(x: 1, y: 0)
    check(PetCharGrab.grabPoint(center: center, direction: dir,
                                radius: 30).x > center.x + 60,
          "grab: reaches toward content side")
    check(PetCharGrab.particle(index: 0, count: 3, elapsed: 0,
                               center: center, direction: dir,
                               radius: 30) == nil,
          "grab: no particle before boarding")
    let mid = PetCharGrab.particle(
        index: 0, count: 3,
        elapsed: PetCharGrab.reachDuration + 0.3,
        center: center, direction: dir, radius: 30)
    check(mid != nil && mid!.position.x > center.x
          && mid!.alpha > 0 && mid!.scale < 1,
          "grab: particle flies home shrinking")
    let landed = PetCharGrab.particle(
        index: 0, count: 3,
        elapsed: PetCharGrab.totalDuration + 0.5,
        center: center, direction: dir, radius: 30)
    check(landed == nil, "grab: particle absorbed after flight")
    // Stagger: later characters board later.
    let early = PetCharGrab.reachDuration * 0.8 + 0.02
    check(PetCharGrab.particle(index: 0, count: 3, elapsed: early,
                               center: center, direction: dir,
                               radius: 30) != nil
          && PetCharGrab.particle(index: 2, count: 3,
                                  elapsed: early, center: center,
                                  direction: dir, radius: 30) == nil,
          "grab: characters stagger")
}


// MARK: - Attach stacking / follow cadence / watch status /
// daily screen record (Carlton's three-point + 所见 follow-up)

do {
    // Levels: attached+not dragging is ordinary level in the
    // target's Space; free or carried is above the menu bar,
    // all Spaces.
    checkEqual(AttachLevelPolicy.petLevel(attached: true,
                                          dragging: false),
               .attachedNormal, "stack: attached pet normal level")
    checkEqual(AttachLevelPolicy.petLevel(attached: true,
                                          dragging: true),
               .freeTop, "stack: carried pet back on top")
    checkEqual(AttachLevelPolicy.petLevel(attached: false,
                                          dragging: false),
               .freeTop, "stack: free pet keeps top level")
    checkEqual(AttachLevelPolicy.effectiveAttachedLevel(
        targetIsFrontmostApp: true,
        zOrderFrontToBack: [20, 10, 1],
        target: 1, ownWindowIDs: [10, 20]),
        .attachedFront,
        "stack: unoccluded frontmost target promotes attached level")
    checkEqual(AttachLevelPolicy.effectiveAttachedLevel(
        targetIsFrontmostApp: true,
        zOrderFrontToBack: [900, 20, 10, 1],
        target: 1, ownWindowIDs: [10, 20]),
        .attachedNormal,
        "stack: covering window keeps normal attached level")
    checkEqual(AttachLevelPolicy.effectiveAttachedLevel(
        targetIsFrontmostApp: false,
        zOrderFrontToBack: [1],
        target: 1, ownWindowIDs: [10, 20]),
        .attachedNormal,
        "stack: background target keeps normal attached level")
    check(!AttachLevelPolicy.petJoinsAllSpaces(attached: true,
                                               dragging: false),
          "stack: attached pet omits .canJoinAllSpaces (pinned to target Space)")
    check(AttachLevelPolicy.petJoinsAllSpaces(attached: false,
                                              dragging: false),
          "stack: free pet joins all Spaces")

    // Z-order front-to-back above target (target last):
    // [newWindow, aux, pet, border, target] is already correct
    // — the new window covers border/pet, no re-order (the
    // stamped-trace bug).
    checkEqual(AttachStackPolicy.orders(
        zOrderFrontToBack: [900, 30, 20, 10, 1], target: 1,
        border: 10, pet: 20, aux: 30),
        [], "stack: new front window covers, no re-order")
    // Target brought forward: border/pet/aux fell below it
    // (absent from above-list) — lift all three, back to front.
    checkEqual(AttachStackPolicy.orders(
        zOrderFrontToBack: [1], target: 1,
        border: 10, pet: 20, aux: 30),
        [.borderAboveTarget, .petAboveBorderOrTarget,
         .auxAbovePetOrBorderOrTarget],
        "stack: target forward lifts border/pet/chip")
    // Another window slipped between target and border.
    checkEqual(AttachStackPolicy.orders(
        zOrderFrontToBack: [30, 20, 10, 900, 1], target: 1,
        border: 10, pet: 20, aux: 30),
        [.borderAboveTarget, .petAboveBorderOrTarget,
         .auxAbovePetOrBorderOrTarget],
        "stack: interloper under border re-stacks all")
    // Only the pet slipped below the border.
    checkEqual(AttachStackPolicy.orders(
        zOrderFrontToBack: [30, 10, 1], target: 1,
        border: 10, pet: 20, aux: 30),
        [.petAboveBorderOrTarget,
         .auxAbovePetOrBorderOrTarget],
        "stack: pet below border lifted, chip follows")
    // Carried pet (nil) leaves the border stacked alone.
    checkEqual(AttachStackPolicy.orders(
        zOrderFrontToBack: [10, 1], target: 1,
        border: 10, pet: nil, aux: nil),
        [], "stack: carried pet does not disturb border")
    checkEqual(AttachStackPolicy.orders(
        zOrderFrontToBack: [1], target: 1,
        border: 10, pet: nil, aux: nil),
        [.borderAboveTarget],
        "stack: border alone lifted over target")

    // Follow cadence: busy polls every tick, idle throttles;
    // tick is display-rate only while attached+busy.
    checkEqual(AttachFollowPolicy.pollInterval(busy: true), 0,
               "follow: busy polls every tick")
    checkEqual(AttachFollowPolicy.pollInterval(busy: false), 0.1,
               "follow: idle poll throttled")
    checkEqual(PetFramePolicy.tickInterval(
        behaviour: .idle, isAttached: true, attachBusy: true),
        1.0 / 120.0, "follow: attached busy tick display-rate")
    checkEqual(PetFramePolicy.tickInterval(
        behaviour: .idle, isAttached: true, attachBusy: false),
        1.0 / 30.0, "follow: attached idle tick 30Hz")
    checkEqual(PetFramePolicy.tickInterval(
        behaviour: .idle, isAttached: false, attachBusy: false),
        1.0 / 20.0, "follow: free idle tick unchanged")

    // Watch status: explicit states with timestamps.
    let t0 = Date(timeIntervalSince1970: 1_767_225_600)
    checkEqual(ScreenWatchStatus.decide(
        attached: true, paused: false, authorized: true,
        continuousEnabled: true, attachedAt: t0,
        summary: nil, summaryAt: nil, entriesThisAttach: 0,
        framesRead: 0, lastAttemptAt: nil,
        consecutiveFailures: 0),
        .waitingFirstFrame(since: t0),
        "status: waiting carries since-when")
    checkEqual(ScreenWatchStatus.decide(
        attached: true, paused: false, authorized: true,
        continuousEnabled: true, attachedAt: t0,
        summary: nil, summaryAt: nil, entriesThisAttach: 0,
        framesRead: 4, lastAttemptAt: t0,
        consecutiveFailures: 0),
        .noTextYet(framesRead: 4, lastAttemptAt: t0),
        "status: frames read, no text yet")
    checkEqual(ScreenWatchStatus.decide(
        attached: true, paused: false, authorized: true,
        continuousEnabled: true, attachedAt: t0,
        summary: "应用程序", summaryAt: t0, entriesThisAttach: 2,
        framesRead: 9, lastAttemptAt: t0,
        consecutiveFailures: 0),
        .seen(summary: "应用程序", updatedAt: t0, entries: 2),
        "status: seen with update time + entry count")
    checkEqual(ScreenWatchStatus.decide(
        attached: true, paused: true, authorized: true,
        continuousEnabled: true, attachedAt: t0,
        summary: "x", summaryAt: t0, entriesThisAttach: 1,
        framesRead: 1, lastAttemptAt: t0,
        consecutiveFailures: 0),
        .paused, "status: paused wins")
    checkEqual(ScreenWatchStatus.decide(
        attached: true, paused: false, authorized: false,
        continuousEnabled: true, attachedAt: t0,
        summary: nil, summaryAt: nil, entriesThisAttach: 0,
        framesRead: 0, lastAttemptAt: nil,
        consecutiveFailures: 0),
        .unauthorized, "status: unauthorized listen-only")
    checkEqual(ScreenWatchStatus.decide(
        attached: true, paused: false, authorized: true,
        continuousEnabled: true, attachedAt: t0,
        summary: nil, summaryAt: nil, entriesThisAttach: 0,
        framesRead: 0, lastAttemptAt: t0,
        consecutiveFailures: 3),
        .failed(lastAttemptAt: t0),
        "status: repeated failure is explicit")
    checkEqual(ScreenWatchStatus.decide(
        attached: false, paused: false, authorized: true,
        continuousEnabled: true, attachedAt: nil,
        summary: nil, summaryAt: nil, entriesThisAttach: 0,
        framesRead: 0, lastAttemptAt: nil,
        consecutiveFailures: 0),
        .notAttached, "status: unattached")

    // Daily 所见 record: same-day reuse + bounded entries.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let morning = Date(timeIntervalSince1970: 1_767_225_600)
    check(ScreenWatchDailyPolicy.isSameDay(
        morning, morning.addingTimeInterval(3600),
        calendar: calendar),
        "daily: same local day reuses record")
    check(!ScreenWatchDailyPolicy.isSameDay(
        morning, morning.addingTimeInterval(86400),
        calendar: calendar),
        "daily: next day is a new record")
    let manyEntries = (0..<400).map {
        ScreenTextEntry(capturedAt: morning,
                        appName: "A", windowTitle: "T",
                        text: "entry \($0)")
    }
    let cappedDaily = ScreenWatchDailyPolicy.cappedDaily(manyEntries)
    checkEqual(cappedDaily.count,
               ScreenWatchDailyPolicy.maxEntriesPerDay,
               "daily: entries bounded per day")
    checkEqual(cappedDaily.last?.text, "entry 399",
               "daily: cap keeps latest")
    check(!RecordingKind.screenWatch.isLiveCaptureKind,
          "daily: screenWatch never starts capture")
    check(RecordingKind.meeting.isLiveCaptureKind
          && RecordingKind.memo.isLiveCaptureKind
          && !RecordingKind.imported.isLiveCaptureKind,
          "daily: live kinds unchanged")
}

// MARK: - Reply sprout policy + parser + menu

do {
    let t0 = Date(timeIntervalSince1970: 1_767_225_600)
    // First frame after attach is baseline, never a trigger.
    checkEqual(ReplySproutPolicy.decide(
        hasBaseline: false, now: t0, pendingSince: nil,
        suppressedUntil: nil),
        .baseline, "reply: first frame is baseline")
    // Material change arms the stability timer.
    checkEqual(ReplySproutPolicy.decide(
        hasBaseline: true, now: t0, pendingSince: nil,
        suppressedUntil: nil),
        .arm(delay: ReplySproutPolicy.stabilityDelay),
        "reply: change arms stability timer")
    // Busy chat: debounce caps at maxStabilityWait.
    checkEqual(ReplySproutPolicy.decide(
        hasBaseline: true,
        now: t0.addingTimeInterval(30),
        pendingSince: t0,
        suppressedUntil: nil),
        .arm(delay: 2), "reply: debounce capped")
    // Cooldown and dismiss-snooze suppress.
    checkEqual(ReplySproutPolicy.decide(
        hasBaseline: true, now: t0, pendingSince: nil,
        suppressedUntil: t0.addingTimeInterval(60)),
        .suppressed(until: t0.addingTimeInterval(60)),
        "reply: cooldown suppresses but keeps candidate")
    check(!ReplySproutPolicy.mayGenerate(
        now: t0,
        suppressedUntil: t0.addingTimeInterval(10)),
        "reply: mayGenerate respects suppression")
    check(ReplySproutPolicy.mayGenerate(
        now: t0, suppressedUntil: t0.addingTimeInterval(-1)),
        "reply: mayGenerate after suppression")
    check(ReplySproutPolicy.negativeCooldown
          > ReplySproutPolicy.cooldown,
          "reply: negative verdict cools down longer")
    // Context keeps the tail, bounded.
    let long = String(repeating: "旧", count: 5000) + "最新消息"
    let ctx = ReplySproutPolicy.contextText(from: long)
    check(ctx.count == ReplySproutPolicy.maxContextCharacters
          && ctx.hasSuffix("最新消息"),
          "reply: context bounded to tail")

    // Parser: explicit needed + reply only; anything else nil.
    let ok = ReplySuggestionParser.parse(
        #"{"needed": true, "reply": "好的，我确认下时间", "alternatives": ["收到，稍后回复你", "好的，我确认下时间", "可以，就这么定", "第四条"]}"#,
        sourceLabel: "微信 · 张三", now: t0)
    checkEqual(ok?.reply, "好的，我确认下时间",
               "reply: parser recommendation")
    checkEqual(ok?.alternatives, ["收到，稍后回复你", "可以，就这么定"],
               "reply: parser alternatives deduped+capped")
    check(ReplySuggestionParser.parse(
        #"{"needed": false}"#, sourceLabel: "微信") == nil,
        "reply: needed=false is silent")
    check(ReplySuggestionParser.parse(
        "不是 JSON", sourceLabel: "微信") == nil,
        "reply: garbage is silent")
    check(ReplySuggestionParser.parse(
        #"{"needed": true, "reply": "  "}"#,
        sourceLabel: "微信") == nil,
        "reply: empty reply is silent")
    let fenced = ReplySuggestionParser.parse(
        "```json\n{\"needed\": true, \"reply\": \"行\"}\n```",
        sourceLabel: "微信", now: t0)
    checkEqual(fenced?.reply, "行", "reply: fenced JSON parsed")
    let longReply = String(repeating: "长", count: 301)
    check(ReplySuggestionParser.parse(
        "{\"needed\": true, \"reply\": \"" + longReply + "\"}",
        sourceLabel: "微信") == nil,
        "reply: overlong reply rejected")

    // Menu: toggle present+checked while attached+continuous.
    func menuIDs(_ flags: PetMenuFlags) -> [PetMenuItemID] {
        PetNativeMenu.entries(flags: flags).flatMap(\.allIDs)
    }
    let attachedIDs = menuIDs(PetMenuFlags(
        attached: true, continuousWatching: true,
        replySprout: true))
    check(attachedIDs.contains(.replySproutToggle)
          && attachedIDs.contains(.detailReplyHint),
          "reply: menu toggle+hint while attached")
    let freeIDs2 = menuIDs(PetMenuFlags())
    check(!freeIDs2.contains(.replySproutToggle),
          "reply: no toggle while free")
    let checked = PetNativeMenu.entries(flags: PetMenuFlags(
        attached: true, continuousWatching: true,
        replySprout: true))
    func findEntry(_ entries: [PetMenuEntry],
                   _ id: PetMenuItemID) -> PetMenuEntry? {
        for e in entries {
            if e.id == id { return e }
            if case .submenu(let kids) = e.kind,
               let hit = findEntry(kids, id) { return hit }
        }
        return nil
    }
    check(findEntry(checked, .replySproutToggle)?.checked == true,
          "reply: menu toggle checked state")
}


// MARK: - Attach feel (v0.14.5 magnet/direction restored,
// top hug + char grab + ask kept from PR17)

do {
    let sprite = PetSize(width: 160, height: 140)
    let c = AttachGeometry.bodyCentre(spriteSize: sprite)
    // Strand feet sit exactly on the edge line: hugGap past
    // the body surface, on the border side of every edge —
    // the v0.14.5 anchor (PR17's 16pt past-the-line foot was
    // reverted with the magnet).
    for edge in [AttachEdge.left, .right, .top, .bottom] {
        for side in [AttachSide.inside, .outside] {
            let anchor = AttachGeometry.anchorOffset(
                edge: edge, side: side, spriteSize: sprite)
            let centre = (edge == .left || edge == .right)
                ? c.x : c.y
            check(abs(abs(anchor - centre)
                      - (AttachGeometry.bodyRadius
                         + AttachGeometry.hugGap)) < 0.001,
                  "direction: \(edge)/\(side) foot hugGap past body")
            let dir = AttachGeometry.feelerDirection(
                edge: edge, side: side)
            check((anchor - centre) * dir > 0,
                  "direction: \(edge)/\(side) foot toward border")
        }
    }
    // Top-inside follow: window flush with screen top under a
    // 37pt menu bar; dome stays hugGap below the window top,
    // no visible-frame rescue clamp pulls it down.
    let screen = PetRect(origin: .zero,
                         size: PetSize(width: 1440, height: 900))
    let flushTop = PetRect(origin: PetPoint(x: 0, y: 0),
                           size: PetSize(width: 1440, height: 863))
    let follow = AttachGeometry.followOrigin(
        edge: .top, side: .inside, ratio: 0.5,
        spriteSize: sprite, window: flushTop, screens: [screen])
    let domeGap = flushTop.maxY
        - (follow.y + c.y + AttachGeometry.bodyRadius)
    check(abs(domeGap - AttachGeometry.hugGap) < 0.001,
          "top: inside follow dome hugs window top edge")
    // Ask-pet menu row only while attached.
    func ids(_ flags: PetMenuFlags) -> [PetMenuItemID] {
        PetNativeMenu.entries(flags: flags).flatMap(\.allIDs)
    }
    check(ids(PetMenuFlags(attached: true,
                           askPetAvailable: true)).contains(.askPet),
          "ask: menu row while attached")
    check(!ids(PetMenuFlags(askPetAvailable: true)).contains(.askPet),
          "ask: no menu row while free")
    // Char grab is big enough to notice.
    check(PetCharGrab.maxCharacters >= 8
          && PetCharGrab.totalDuration >= 1.4,
          "grab: more characters, longer flight")
    check(PetCharGrab.grabPoint(center: PetPoint(x: 80, y: 64),
                                direction: PetPoint(x: 0, y: 1),
                                radius: 30).y > 64 + 70,
          "grab: tentacle reaches far toward content")
}

// MARK: - Pet chat policy (history privacy gate)

do {
    let messages = [
        PetChatMessage(role: .user, text: "q1"),
        PetChatMessage(role: .assistant, text: "a1"),
        PetChatMessage(role: .user, text: "q2"),
        PetChatMessage(role: .error, text: "boom"),
        PetChatMessage(role: .user, text: "q3"),
        PetChatMessage(role: .assistant, text: "a3"),
        PetChatMessage(role: .user, text: "q4 pending"),
    ]
    // Gate on + fresh frame: complete pairs only, errors and
    // the pending question excluded.
    let history = PetChatPolicy.history(
        messages: messages, screenContextAllowed: true)
    check(history.count == 2
          && history[0].question == "q1"
          && history[1].answer == "a3",
          "chat: history carries complete Q&A pairs")
    // Paused / gate off / no fresh frame: no old context is
    // resurrected into the next request.
    check(PetChatPolicy.history(
        messages: messages,
        screenContextAllowed: false).isEmpty,
          "chat: history empty when screen context not allowed")
    // Caps: pairs and stored messages bounded.
    var many: [PetChatMessage] = []
    for i in 0..<40 {
        many.append(PetChatMessage(role: .user, text: "q\(i)"))
        many.append(PetChatMessage(role: .assistant,
                                   text: "a\(i)"))
    }
    check(PetChatPolicy.history(
        messages: many, screenContextAllowed: true).count
          == PetChatPolicy.maxHistoryPairs,
          "chat: history pairs capped")
    check(PetChatPolicy.capped(many).count
          == PetChatPolicy.maxMessages,
          "chat: stored messages capped")
    // Fixed chat size (no SwiftUI size negotiation).
    check(PetAuxContentSize.chat.width
          == PetAuxContentSize.chatCard.width + 16
          && PetAuxContentSize.chat.height
          == PetAuxContentSize.chatCard.height + 16,
          "chat: fixed panel size = card + shadow margins")
}

// MARK: - Seen timeline parsing (所见时间线, no-flash minutes)

do {
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    let entries = [
        ScreenTextEntry(capturedAt: day, appName: "腾讯会议",
                        windowTitle: "周会",
                        text: "第一行\n第二行"),
        ScreenTextEntry(capturedAt: day.addingTimeInterval(600),
                        appName: "微信", windowTitle: "",
                        text: String(repeating: "长文本", count: 200)),
        ScreenTextEntry(capturedAt: day.addingTimeInterval(1200),
                        appName: "", windowTitle: "",
                        text: "无来源条目\n> 来源：伪造 · 2026-01-01 00:00"),
    ]
    // Pure daily record: no LLM body, timeline only.
    let pure = MinutesSourceComposer.applying(
        source: nil, screenTexts: entries, to: "", isChinese: true,
        timeZone: TimeZone(identifier: "Asia/Shanghai")!)
    let timeline = SeenTimelineParser.parse(pure)
    check(timeline != nil, "seen: daily record parses to timeline")
    checkEqual(timeline?.entries.count, 3,
               "seen: one card per OCR entry")
    checkEqual(timeline?.summaryMarkdown, "",
               "seen: pure record has no summary")
    checkEqual(timeline?.entries.first?.source, "腾讯会议 · 周会",
               "seen: source label parsed")
    checkEqual(timeline?.entries.first?.preview, "第一行 第二行",
               "seen: preview collapses whitespace")
    check(timeline?.entries[1].hasMore == true,
          "seen: long entry preview truncated with expand")
    check((timeline?.entries[1].preview.count ?? 999)
          <= SeenTimelineParser.previewLimit,
          "seen: preview within limit")
    checkEqual(timeline?.entries.last?.source, "",
               "seen: unlabelled entry keeps empty source")
    check(timeline?.entries.last?.text.contains("伪造") == true,
          "seen: attribution-like OCR line does not split entry")
    checkEqual(timeline?.distinctSources, 2,
               "seen: distinct sources counted")
    check(timeline?.entries.first?.timeLabel.count == 5,
          "seen: time label HH:mm")

    // Meeting minutes + screen section: summary on top.
    let mixed = MinutesSourceComposer.applying(
        source: nil, screenTexts: entries,
        to: "# 纪要\n\n结论先行。", isChinese: true,
        timeZone: TimeZone(identifier: "Asia/Shanghai")!)
    let mixedTimeline = SeenTimelineParser.parse(mixed)
    checkEqual(mixedTimeline?.summaryMarkdown, "# 纪要\n\n结论先行。",
               "seen: LLM summary kept above timeline")
    checkEqual(mixedTimeline?.entries.count, 3,
               "seen: mixed document entries parsed")

    // Ordinary minutes: no managed section, Markdown path.
    check(SeenTimelineParser.parse("# 纪要\n\n普通会议。") == nil,
          "seen: ordinary minutes stay Markdown")
    check(SeenTimelineParser.parse("") == nil,
          "seen: empty document stays Markdown")

    // Cache: exact-document hit, negative results cached.
    let cache = MinutesTimelineCache()
    check(cache.timeline(for: pure)?.entries.count == 3,
          "seen: cache parses on miss")
    check(cache.timeline(for: pure)?.entries.count == 3,
          "seen: cache hit on revisit")
    check(cache.timeline(for: "# 纪要") == nil,
          "seen: cache negative result")
}


// MARK: - Seen 300 + main window layout (2026-12-25)

do {
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    let many = (0..<400).map { i in
        ScreenTextEntry(
            capturedAt: day.addingTimeInterval(Double(i * 60)),
            appName: "App\(i % 5)", windowTitle: "",
            text: "unique screen entry number \(i) with enough text")
    }
    let composed = MinutesSourceComposer.applying(
        source: nil, screenTexts: many, to: "", isChinese: true,
        timeZone: TimeZone(identifier: "Asia/Shanghai")!)
    checkEqual(SeenTimelineParser.parse(composed)?.entries.count, 300,
               "seen300: timeline shows full 300 entries")
    checkEqual(MinutesSourceComposer.maxSectionEntries, 300,
               "seen300: section cap is 300")
    // LLM context stays character-budgeted despite 300 entries.
    let block = MinutesSourceComposer.contextBlock(
        source: nil, screenTexts: many, isChinese: true)
    check(block.count < 20000,
          "seen300: LLM context remains budget-bounded")

    check(MainWindowLayoutPolicy.sidebarCollapsed(windowWidth: 720),
          "layout: narrow window collapses sidebar")
    check(!MainWindowLayoutPolicy.sidebarCollapsed(windowWidth: 1200),
          "layout: wide window keeps sidebar")
    checkEqual(MainWindowLayoutPolicy.detailPadding(detailWidth: 500), 12,
               "layout: narrow detail tightens padding")
    checkEqual(MainWindowLayoutPolicy.detailPadding(detailWidth: 900), 20,
               "layout: wide detail keeps padding")
    check(MainWindowLayoutPolicy.panelPlacement(
            detailWidth: 668, panelWidth: 356) == .overlay,
          "layout: inspector overlays instead of squeezing at 940 window")
    check(MainWindowLayoutPolicy.panelPlacement(
            detailWidth: 1100, panelWidth: 356) == .side,
          "layout: inspector sits beside on wide detail")
    check(MainWindowLayoutPolicy.overlayPanelWidth(
            detailWidth: 500, panelWidth: 356) <= 468,
          "layout: overlay panel fits detail width")
    check(MainWindowLayoutPolicy.minWindowWidth
            - MainWindowLayoutPolicy.detailPadding(detailWidth: 720) * 2
            >= MainWindowLayoutPolicy.mainColumnMinWidth,
          "layout: minimum window fits main column")
}


// MARK: - Pet voice (name / wake / commands / speech policy)

do {
    // Name defaults + normalization.
    checkEqual(PetNamePolicy.normalized("", isChinese: true),
               "小鸣", "voice: zh default name")
    checkEqual(PetNamePolicy.normalized("  ", isChinese: false),
               "Xiaoming", "voice: en default name")
    checkEqual(PetNamePolicy.normalized(" 小  星 ", isChinese: true),
               "小 星", "voice: name whitespace collapsed")
    checkEqual(PetNamePolicy.wakePhrase(name: "小鸣"), "小鸣小鸣",
               "voice: wake phrase is the doubled name")
    check(PetNamePolicy.isWakeable("小鸣")
          && !PetNamePolicy.isWakeable("鸣"),
          "voice: wakeable needs two characters")

    // Pinyin keyword construction (wenetspeech token split).
    checkEqual(PinyinKeyword.tokens(forSyllable: "xiǎo"),
               ["x", "iǎo"], "voice: xiao splits initial/final")
    checkEqual(PinyinKeyword.tokens(forSyllable: "míng"),
               ["m", "íng"], "voice: ming splits initial/final")
    checkEqual(PinyinKeyword.tokens(forSyllable: "ài"),
               ["ài"], "voice: vowel-initial stays whole")
    checkEqual(PinyinKeyword.tokens(forSyllable: "zhī"),
               ["zh", "ī"], "voice: zh initial wins over z")
    checkEqual(
        PinyinKeyword.keywordLine(
            syllables: ["xiǎo", "míng", "xiǎo", "míng"],
            surface: "小鸣小鸣"),
        "x iǎo m íng x iǎo m íng @小鸣小鸣",
        "voice: keyword line for default wake phrase")
    checkEqual(PinyinKeyword.latinKeywordLine(name: "Reso"),
               "R E S O R E S O @RESORESO",
               "voice: latin name spots as spelled letters")
    check(PinyinKeyword.latinKeywordLine(name: "小鸣") == nil,
          "voice: latin line rejects CJK")

    // Transcript wake stripping.
    let phrases = WakeStripper.phrases(forName: "小鸣")
    check(phrases.contains("小鸣小鸣")
          && phrases.contains("小明小明"),
          "voice: strip phrases include homophones")
    check(WakeStripper.strip("小鸣小鸣", wakePhrases: phrases) == nil,
          "voice: bare wake phrase dropped")
    checkEqual(WakeStripper.strip("小鸣，小鸣，结束录制",
                                  wakePhrases: phrases),
               "结束录制", "voice: wake prefix stripped")
    checkEqual(WakeStripper.strip("小明小明帮我看看",
                                  wakePhrases: phrases),
               "帮我看看", "voice: homophone wake stripped")
    checkEqual(WakeStripper.strip("今天讨论小鸣小鸣这个词",
                                  wakePhrases: phrases),
               "今天讨论小鸣小鸣这个词",
               "voice: mid-sentence name kept")
    check(WakeStripper.strip(
        "小鸣小鸣结束录制", wakePhrases: phrases,
        dropPhrases: ["结束录制"]) == nil,
          "voice: routed command utterance dropped whole")
    check(WakeStripper.strip(
        "结束录制", wakePhrases: phrases,
        dropPhrases: ["结束录制"]) == nil,
          "voice: bare routed command dropped")

    // Fast-command routing.
    func route(_ text: String) -> PetCommand? {
        CommandRouter.route(text, petName: "小鸣").command
    }
    checkEqual(route("开始录制"), .startMeeting,
               "voice: start recording")
    checkEqual(route("小鸣小鸣，开始速记"), .startMemo,
               "voice: wake + memo")
    checkEqual(route("帮我结束录制吧"), .stopRecording,
               "voice: polite stop")
    checkEqual(route("暂停看画面"), .pauseWatching,
               "voice: pause watching beats pause")
    checkEqual(route("暂停"), .pauseRecording,
               "voice: bare pause is recording")
    checkEqual(route("别说了"), .stopSpeaking,
               "voice: stop speaking beats stop")
    checkEqual(route("去玩吧"), .goPlay, "voice: go play")
    checkEqual(route("回来"), .comeBack, "voice: come back")
    checkEqual(route("摘下来"), .detach, "voice: detach")
    checkEqual(route("打开主窗口"), .openMain,
               "voice: open main")
    checkEqual(route("关掉唤醒"), .disableWake,
               "voice: disable wake by voice")
    checkEqual(route("start recording"), .startMeeting,
               "voice: english start")
    check(route("帮我总结一下为什么结束录制按钮没有反应") == nil,
          "voice: long question mentioning a command stays a question")
    checkEqual(
        CommandRouter.route("小鸣小鸣，这条消息该怎么回？",
                            petName: "小鸣").question,
        "这条消息该怎么回？",
        "voice: question keeps wording minus wake phrase")

    // Listening state machine: wake, cooldown, timeout.
    var machine = VoiceInteractionMachine()
    check(!machine.wakeDetected(now: 0),
          "voice: wake ignored while off")
    machine.enable()
    check(machine.wakeDetected(now: 10),
          "voice: wake opens command window")
    check(!machine.wakeDetected(now: 11),
          "voice: wake ignored while listening")
    machine.finishCommand(now: 12, wakeEnabled: true)
    check(!machine.wakeDetected(now: 13),
          "voice: cooldown swallows echo")
    _ = machine.tick(now: 16, wakeEnabled: true)
    check(machine.wakeDetected(now: 16),
          "voice: wake works after cooldown")
    check(machine.tick(
        now: 16 + WakeTuning.commandTimeoutSeconds + 1,
        wakeEnabled: true),
          "voice: command window times out")
    var clickOnly = VoiceInteractionMachine()
    check(clickOnly.beginCommand(now: 0),
          "voice: click-voice works with wake off")
    clickOnly.finishCommand(now: 1, wakeEnabled: false)
    checkEqual(clickOnly.state, .off,
               "voice: click-only returns to off")

    // Speech policy: never into a live recording.
    check(SpeechPolicy.shouldSpeak(
        enabled: true, isRecording: false, isFinalizing: false),
          "voice: speaks when idle")
    check(!SpeechPolicy.shouldSpeak(
        enabled: true, isRecording: true, isFinalizing: false),
          "voice: silent while recording")
    check(!SpeechPolicy.shouldSpeak(
        enabled: false, isRecording: false, isFinalizing: false),
          "voice: toggle off silences")
    checkEqual(SpeechPolicy.spokenText("**好**，开始。"),
               "好，开始。", "voice: markdown stripped for TTS")
    let long = String(repeating: "这是一个很长的回答。", count: 40)
    check(SpeechPolicy.spokenText(long).count <= 141,
          "voice: spoken answer capped at sentence")

    // Wake model file picking (int8 preferred).
    let picked = WakeModelFiles.pick(names: [
        "encoder-epoch-12-avg-2-chunk-16-left-64.onnx",
        "encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx",
        "decoder-epoch-12-avg-2-chunk-16-left-64.onnx",
        "joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx",
        "tokens.txt", "keywords.txt",
    ])
    check(picked?.encoder.hasSuffix(".int8.onnx") == true
          && picked?.tokens == "tokens.txt",
          "voice: wake model files picked, int8 preferred")
    check(WakeModelFiles.pick(names: ["tokens.txt"]) == nil,
          "voice: incomplete wake model rejected")

    // Setup asset pin present and mirror-rewritable.
    check(SetupAssets.wakeWord.sizeBytes == 15_292_881
          && SetupAssets.wakeWord.sha256.count == 64,
          "voice: wake asset pinned with size + sha256")
    check(SetupAssets.wakeWord.resolvedURLString(useMirror: true)
            .hasPrefix("https://gh-proxy.com/https://github.com/"),
          "voice: wake asset uses mirror logic")

    // Wake tuning + gain (2026-12-25 real-device: normal
    // volume never woke at score 2.0 / threshold 0.25).
    check(WakeTuning.keywordsThreshold < 0.25
          && WakeTuning.keywordsScore > 2.0,
          "voice: wake tuning loosened for normal volume")
    checkEqual(WakeGainPolicy.gain(rms: 0.001), 1,
               "voice: silence is not boosted")
    check(WakeGainPolicy.gain(rms: 0.02) > 3.9
          && WakeGainPolicy.gain(rms: 0.02) < 4.1,
          "voice: quiet speech lifted to target RMS")
    checkEqual(WakeGainPolicy.gain(rms: 0.5), 1,
               "voice: loud speech passes through")
    checkEqual(WakeGainPolicy.gain(rms: 0.005),
               WakeGainPolicy.maxGain,
               "voice: gain capped")
    checkEqual(WakeGainPolicy.scaled([1000, -30000], gain: 4),
               [4000, -32768],
               "voice: gain scaling clamps to Int16")

    // Wake VAD gate + smoothed gain.
    var gate = WakeVADGate()
    check(!gate.shouldFeed(rms: 0.001, now: 0),
          "voice: silence not fed to spotter")
    check(gate.shouldFeed(rms: 0.02, now: 1),
          "voice: speech onset opens gate")
    check(gate.shouldFeed(rms: 0.001, now: 1.4),
          "voice: hangover keeps phrase tail")
    check(!gate.shouldFeed(rms: 0.001, now: 2),
          "voice: gate closes after hangover")
    var smoother = WakeGainSmoother()
    let firstGain = smoother.next(rms: 0.02)
    check(firstGain > 2 && firstGain < 4,
          "voice: gain attacks fast but not instantly")
    _ = smoother.next(rms: 0.02)
    let settled = smoother.next(rms: 0.02)
    check(settled > firstGain && settled <= 4.01,
          "voice: gain settles at target without overshoot")

    // TTS provider policy: reuse vs dedicated, endpoint
    // shapes, defaults, fallback-to-system inputs.
    let reused = TTSPolicy.remoteConfig(
        reuseLLM: true, ttsBaseURL: "", ttsAPIKey: "",
        llmBaseURL: "https://api.example.com/v1/",
        llmAPIKey: "k", model: "", voice: "")
    check(reused?.baseURL == "https://api.example.com/v1"
          && reused?.apiKey == "k"
          && reused?.model == TTSPolicy.defaultModel
          && reused?.voice == TTSPolicy.defaultVoice,
          "tts: reuse LLM config with model/voice defaults")
    check(TTSPolicy.remoteConfig(
        reuseLLM: false, ttsBaseURL: "  ", ttsAPIKey: "k",
        llmBaseURL: "https://api.example.com/v1",
        llmAPIKey: "k", model: "m", voice: "v") == nil,
          "tts: unconfigured dedicated endpoint falls back")
    checkEqual(TTSPolicy.speechEndpoint(
        baseURL: "https://api.openai.com/v1"),
        "https://api.openai.com/v1/audio/speech",
        "tts: endpoint appended to /v1 base")
    checkEqual(TTSPolicy.speechEndpoint(
        baseURL: "https://x.example/audio/speech/"),
        "https://x.example/audio/speech",
        "tts: full endpoint pasted whole is kept")
    checkEqual(TTSProvider.from("bogus"), .system,
               "tts: unknown provider falls back to system")

    // Static-page OCR economy: frame diff, heartbeat
    // backoff, similarity dedup, quantified over 10 minutes.
    let blank = [UInt8](repeating: 200, count: 48 * 27)
    var cursorBlink = blank
    cursorBlink[100] = 0
    cursorBlink[101] = 0
    check(!FrameDiffPolicy.isChanged(
        previous: blank, next: cursorBlink),
        "ocr: cursor blink is not a page change")
    var newLine = blank
    for i in (48 * 10)..<(48 * 12) { newLine[i] = 40 }
    check(FrameDiffPolicy.isChanged(
        previous: blank, next: newLine),
        "ocr: new text rows are a page change")
    check(FrameDiffPolicy.isChanged(previous: [], next: blank),
          "ocr: missing signature never suppresses OCR")

    // Simulate a static page polled every 10 s for 600 s:
    // before = OCR every poll (60); after = first OCR plus
    // heartbeat confirmations on the 10/20/40/60 ladder.
    var heartbeat = StaticHeartbeat()
    var ocrCount = 0
    var t = Date(timeIntervalSince1970: 0)
    heartbeat.noteOCR(at: t)
    ocrCount += 1
    for step in 1...60 {
        t = Date(timeIntervalSince1970: Double(step * 10))
        if heartbeat.heartbeatDue(now: t) {
            ocrCount += 1
            heartbeat.noteOCR(at: t)
        }
    }
    check(ocrCount <= 14,
          "ocr: static 10min OCR count \(ocrCount) vs 60 before")
    heartbeat.noteChange()
    checkEqual(heartbeat.currentInterval, 10,
               "ocr: change resets heartbeat to base cadence")

    let pageA = (1...20).map { "第\($0)行内容" }
        .joined(separator: "\n")
    let pageClock = pageA + "\n12:03"
    check(OCRSimilarity.isNearDuplicate(
        previous: pageA, next: pageClock),
        "ocr: clock tick is a near-duplicate, not stored")
    let pageB = (21...40).map { "第\($0)行内容" }
        .joined(separator: "\n")
    check(!OCRSimilarity.isNearDuplicate(
        previous: pageA, next: pageB),
        "ocr: new page is not a near-duplicate")

    // Menu voice group present with checked switches.
    let voiceIDs = PetNativeMenu.entries(flags: PetMenuFlags(
        wakeEnabled: true, speechEnabled: false))
        .flatMap(\.allIDs)
    check(voiceIDs.contains(.voiceTalk)
          && voiceIDs.contains(.wakeToggle)
          && voiceIDs.contains(.speechToggle),
          "voice: menu carries talk + both switches")
}

// MARK: - VoiceprintCore & InterruptedRecovery

do {
    let emptyProfile = SpeakerProfile(
        id: "empty-1", name: "Ghost", role: "", relationship: "",
        notes: "", centroid: [], sampleCount: 0
    )
    let aliceVec: [Float] = [1, 0, 0, 0]
    let bobVec: [Float] = [0, 1, 0, 0]
    let aliceProfile = SpeakerProfile(
        id: "alice", name: "Alice", role: "PM", relationship: "",
        notes: "Product lead", centroid: VoiceprintVector.l2Normalize(aliceVec), sampleCount: 3
    )

    check(VoiceprintPolicy.matchProfile(embedding: aliceVec, profiles: [emptyProfile]) == nil,
          "voiceprint: empty-centroid profile never matches")
    let hit = VoiceprintPolicy.matchProfile(embedding: [0.95, 0.1, 0, 0], profiles: [emptyProfile, aliceProfile])
    checkEqual(hit?.profile.id, "alice", "voiceprint: matches closest valid profile")
    check(VoiceprintPolicy.matchProfile(embedding: bobVec, profiles: [aliceProfile]) == nil,
          "voiceprint: orthogonal speaker below threshold does not match")

    // Weighted profile merge preserves sample-weighted centroid and combines metadata.
    let p1 = SpeakerProfile(
        id: "p1", name: "Alice", role: "", relationship: "Peer",
        notes: "Note A", centroid: VoiceprintVector.l2Normalize([1, 0, 0, 0]), sampleCount: 3
    )
    let p2 = SpeakerProfile(
        id: "p2", name: "Alice Backup", role: "Lead", relationship: "",
        notes: "Note B", centroid: VoiceprintVector.l2Normalize([0, 1, 0, 0]), sampleCount: 1
    )
    let mergeResult = VoiceprintPolicy.mergeProfiles(sourceID: "p2", targetID: "p1", in: [p1, p2])
    checkEqual(mergeResult.profiles.count, 1, "voiceprint: merge removes source profile")
    checkEqual(mergeResult.merged?.sampleCount, 4, "voiceprint: merge sums sample counts")
    checkEqual(mergeResult.merged?.role, "Lead", "voiceprint: merge backfills missing target role")
    check(mergeResult.merged?.notes.contains("Note A") == true && mergeResult.merged?.notes.contains("Note B") == true,
          "voiceprint: merge combines unique notes")
    check((mergeResult.merged?.centroid[0] ?? 0) > (mergeResult.merged?.centroid[1] ?? 1),
          "voiceprint: weighted merge tilts toward larger sample count")

    // Tag planning: propagates exact speakerID + similar temporary cluster on same track,
    // without stealing an already-enrolled distinct profile.
    let s1 = Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "hello", text: "hello",
                     speakerID: "sys-1", speakerName: "说话人 A")
    let s2 = Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "world", text: "world",
                     speakerID: "sys-2", speakerName: "说话人 B")
    let s3 = Segment(track: .system, start: 4, end: 6, language: "zh", rawText: "other", text: "other",
                     speakerID: "sys-3", speakerName: "说话人 C")
    let s4 = Segment(track: .system, start: 6, end: 8, language: "zh", rawText: "enrolled", text: "enrolled",
                     speakerID: "bob-id", speakerName: "Bob")
    let embs: [UUID: [Float]] = [
        s1.id: [0.98, 0.05, 0, 0],
        s2.id: [0.95, 0.12, 0, 0], // similar to s1, split into sys-2
        s3.id: [0, 0, 1, 0],       // different voice
        s4.id: [0.99, 0.01, 0, 0], // already enrolled to bob-id
    ]
    let plan = VoiceprintTagPlanner.plan(
        for: s1,
        in: [s1, s2, s3, s4],
        embeddingsBySegmentID: embs,
        enrolledProfileIDs: ["bob-id"],
        includeSimilarClusters: true
    )
    check(plan.matchedSegmentIDs.contains(s1.id) && plan.matchedSegmentIDs.contains(s2.id),
          "voiceprint: tag planner propagates to similar cluster on same track")
    check(!plan.matchedSegmentIDs.contains(s3.id),
          "voiceprint: tag planner excludes dissimilar speaker")
    check(!plan.matchedSegmentIDs.contains(s4.id),
          "voiceprint: tag planner never steals distinct enrolled profile")
    checkEqual(plan.similarPropagatedCount, 1,
               "voiceprint: reports count of similar propagated segments")
    checkEqual(plan.collectedEmbeddings.count, 2,
               "voiceprint: collects deduplicated embeddings for matched segments")

    // Speaker summary aggregates counts and ordering for the participants bar.
    let summary = VoiceprintTagPlanner.summarizeSpeakers(
        in: [s1, s2, s4,
             Segment(track: .system, start: 9, end: 10, language: "zh", rawText: "bob2", text: "bob2",
                     speakerID: "bob-id", speakerName: "Bob")],
        embeddingsBySegmentID: embs,
        profiles: [SpeakerProfile(id: "bob-id", name: "Bob", role: "Lead", relationship: "",
                                  notes: "", centroid: [0, 1, 0, 0], sampleCount: 2)],
        isChinese: true
    )
    checkEqual(summary.first?.speakerID, "bob-id", "voiceprint: summary sorts most active speaker first")
    checkEqual(summary.first?.segmentCount, 2, "voiceprint: summary counts utterances per speaker")
    check(summary.first?.isEnrolledProfile == true, "voiceprint: summary marks enrolled profiles")

    // Cross-recording library scanner propagates matched profile across whole cluster
    // while leaving already-enrolled profiles untouched.
    let shortInSameCluster = Segment(track: .system, start: 10, end: 11, language: "zh", rawText: "嗯", text: "嗯",
                                     speakerID: "sys-1", speakerName: "说话人 A")
    let scanMatches = VoiceprintLibraryScanner.scanRecording(
        segments: [s1, shortInSameCluster, s3, s4],
        embeddingsBySegmentID: embs,
        profiles: [aliceProfile,
                   SpeakerProfile(id: "bob-id", name: "Bob", role: "Lead", relationship: "",
                                  notes: "", centroid: [0, 1, 0, 0], sampleCount: 2)]
    )
    checkEqual(scanMatches[s1.id]?.id, "alice", "voiceprint: library scanner matches temp cluster to Alice")
    checkEqual(scanMatches[shortInSameCluster.id]?.id, "alice", "voiceprint: library scanner propagates to cluster sibling without embedding")
    check(scanMatches[s3.id] == nil, "voiceprint: library scanner skips dissimilar speaker")
    check(scanMatches[s4.id] == nil, "voiceprint: library scanner preserves existing enrolled profile")

    // Glossary diff extraction from inline transcript correction.
    let pair1 = GlossaryDiffHelper.extractPair(
        original: "今天我们讨论海珀BDR的部署方案",
        edited: "今天我们讨论HyperBDR的部署方案"
    )
    checkEqual(pair1?.wrong, "海珀BDR", "glossary: extracts wrong term prefix/suffix diff")
    checkEqual(pair1?.right, "HyperBDR", "glossary: extracts right term prefix/suffix diff")
    check(GlossaryDiffHelper.extractPair(original: "完全一样", edited: "完全一样") == nil,
          "glossary: identical text yields nil")
    check(GlossaryDiffHelper.extractPair(original: "前缀不同但中间很长很长很长超过二十四个字符的错误片段对比测试文本", edited: "前缀不同但中间修改后") == nil,
          "glossary: rejects overly long diff")

    // Intra-session tracker separates tracks & clusters distinct voices.
    let tracker = SessionSpeakerTracker()
    var t1 = Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "a", text: "a",
                     tempEmbedding: [1, 0, 0, 0])
    var t2 = Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "b", text: "b",
                     tempEmbedding: [0.95, 0.05, 0, 0])
    var t3 = Segment(track: .system, start: 4, end: 6, language: "zh", rawText: "c", text: "c",
                     tempEmbedding: [0, 1, 0, 0])
    tracker.resolve(segment: &t1, profiles: [], isChinese: true)
    tracker.resolve(segment: &t2, profiles: [], isChinese: true)
    tracker.resolve(segment: &t3, profiles: [], isChinese: true)
    checkEqual(t1.speakerID, "sys-1", "voiceprint: first unknown sys gets sys-1")
    checkEqual(t2.speakerID, "sys-1", "voiceprint: similar voice joins sys-1")
    checkEqual(t3.speakerID, "sys-2", "voiceprint: distinct voice gets sys-2")

    let micCapTracker = SessionSpeakerTracker()
    var micOne = Segment(track: .mic, start: 0, end: 2, language: "zh", rawText: "第一位发言", text: "第一位发言",
                         tempEmbedding: [1, 0, 0, 0])
    var micTwo = Segment(track: .mic, start: 2, end: 4, language: "zh", rawText: "第二位发言", text: "第二位发言",
                         tempEmbedding: [0, 1, 0, 0])
    var micThree = Segment(track: .mic, start: 4, end: 6, language: "zh", rawText: "第三位发言", text: "第三位发言",
                           tempEmbedding: [0, 0, 1, 0])
    micCapTracker.resolve(segment: &micOne, profiles: [], isChinese: true)
    micCapTracker.resolve(segment: &micTwo, profiles: [], isChinese: true)
    micCapTracker.resolve(segment: &micThree, profiles: [], isChinese: true)
    checkEqual(micOne.speakerID, "mic-1", "voiceprint: first mic cluster is assigned")
    checkEqual(micTwo.speakerID, "mic-2", "voiceprint: second mic cluster is assigned")
    checkEqual(micThree.speakerID, nil,
               "voiceprint: orthogonal third mic speaker stays unclassified at cap")

    // Interrupted recording recovery policy.
    let sortedParts = InterruptedRecordingRecoveryPolicy.sortMicPartFilenames([
        "mic-part10.m4a", "mic-part2.m4a", "mic.m4a", "mic-part3.m4a"
    ])
    checkEqual(sortedParts, ["mic.m4a", "mic-part2.m4a", "mic-part3.m4a", "mic-part10.m4a"],
               "recovery: sorts mic parts numerically")

    let unfinished = Recording(id: "r1", kind: .meeting, title: "M", startedAt: Date(timeIntervalSince1970: 1000),
                               endedAt: nil, directoryName: "r1")
    let finishedWithParts = Recording(id: "r2", kind: .meeting, title: "M2", startedAt: Date(timeIntervalSince1970: 1000),
                                      endedAt: Date(timeIntervalSince1970: 1200), directoryName: "r2")
    let screenWatch = Recording(id: "sw", kind: .screenWatch, title: "SW", startedAt: Date(timeIntervalSince1970: 1000),
                                endedAt: nil, directoryName: "sw")
    check(InterruptedRecordingRecoveryPolicy.needsRecovery(recording: unfinished, micPartFilenames: []),
          "recovery: endedAt == nil live capture needs recovery")
    check(InterruptedRecordingRecoveryPolicy.needsRecovery(recording: finishedWithParts, micPartFilenames: ["mic-part2.m4a"]),
          "recovery: leftover mic parts trigger recovery even when endedAt set")
    check(!InterruptedRecordingRecoveryPolicy.needsRecovery(recording: screenWatch, micPartFilenames: []),
          "recovery: screenWatch never flagged as interrupted recording")
    let endDate = InterruptedRecordingRecoveryPolicy.recoveredEndDate(
        startedAt: Date(timeIntervalSince1970: 1000),
        segments: [Segment(track: .mic, start: 1, end: 42.5, language: "en", rawText: "x", text: "x")],
        audioDuration: 55.0,
        fallbackModDate: nil
    )
    checkEqual(endDate, Date(timeIntervalSince1970: 1055),
               "recovery: prefers max of audio duration and segment end")

    // Aux panel avoids an open chat panel rect when placing beside the pet.
    let screen = PetRect(origin: .zero, size: PetSize(width: 1440, height: 900))
    let sprite = PetRect(origin: PetPoint(x: 640, y: 400), size: PetSize(width: 160, height: 140))
    let defaultPlace = PetAuxGeometry.place(contentSize: PetAuxContentSize.chip, sprite: sprite, screens: [screen])
    checkEqual(defaultPlace.side, .above, "aux: prefers above when unobstructed")
    let avoidedPlace = PetAuxGeometry.place(
        contentSize: PetAuxContentSize.chip,
        sprite: sprite,
        screens: [screen],
        avoiding: defaultPlace.frame
    )
    check(avoidedPlace.side != .above && avoidedPlace.frame.intersectionArea(with: defaultPlace.frame) == 0,
          "aux: moves off occupied side to avoid overlapping chat panel")

    // Speaker avatar badge formatting (surname initial, English initials, cluster tag, fallbacks).
    checkEqual(
        SpeakerAvatarFormatter.badgeText(speakerName: "张三", speakerID: "p1", track: .system, isChinese: true),
        "张", "avatar: Chinese name uses surname initial"
    )
    checkEqual(
        SpeakerAvatarFormatter.badgeText(speakerName: "Alice Wang", speakerID: "p2", track: .system, isChinese: false),
        "AW", "avatar: English full name uses two initials"
    )
    checkEqual(
        SpeakerAvatarFormatter.badgeText(speakerName: "Bob", speakerID: "p3", track: .system, isChinese: false),
        "B", "avatar: single English name uses uppercase initial"
    )
    checkEqual(
        SpeakerAvatarFormatter.badgeText(speakerName: "说话人 B", speakerID: "sys-2", track: .system, isChinese: true),
        "B", "avatar: cluster name extracts cluster letter"
    )
    checkEqual(
        SpeakerAvatarFormatter.badgeText(speakerName: "我方 A", speakerID: "mic-1", track: .mic, isChinese: true),
        "我", "avatar: primary mic cluster keeps 我"
    )
    checkEqual(
        SpeakerAvatarFormatter.badgeText(speakerName: nil, speakerID: nil, track: .system, isChinese: true),
        "S", "avatar: anonymous system track fallback"
    )

    // Short utterance protection + post-session fragment consolidation.
    let fragTracker = SessionSpeakerTracker()
    var mainA = Segment(track: .system, start: 0, end: 3.0, language: "zh", rawText: "今天讨论下周上线安排", text: "今天讨论下周上线安排",
                        tempEmbedding: [1, 0, 0, 0])
    var shortDip = Segment(track: .system, start: 3.2, end: 4.1, language: "zh", rawText: "好的", text: "好的",
                           tempEmbedding: [0.50, 0.86, 0, 0]) // cosine 0.50 reaches shortUtteranceAttachThreshold, < 0.54
    fragTracker.resolve(segment: &mainA, profiles: [], isChinese: true)
    fragTracker.resolve(segment: &shortDip, profiles: [], isChinese: true)
    checkEqual(shortDip.speakerID, "sys-1",
               "voiceprint: short utterance attaches to closest cluster instead of fragmenting")

    let c1 = Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "one", text: "one",
                     speakerID: "sys-1", speakerName: "说话人 A")
    let c2 = Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "two", text: "two",
                     speakerID: "sys-1", speakerName: "说话人 A")
    let c3 = Segment(track: .system, start: 4, end: 6, language: "zh", rawText: "three", text: "three",
                     speakerID: "sys-1", speakerName: "说话人 A")
    let tinyFrag = Segment(track: .system, start: 6, end: 7.5, language: "zh", rawText: "嗯嗯", text: "嗯嗯",
                           speakerID: "sys-9", speakerName: "说话人 9")
    var segList = [c1, c2, c3, tinyFrag]
    let fragEmbs: [UUID: [Float]] = [
        c1.id: [1, 0, 0, 0],
        c2.id: [0.98, 0.05, 0, 0],
        c3.id: [0.97, 0.08, 0, 0],
        tinyFrag.id: [0.52, 0.85, 0, 0], // cosine ~0.49 >= 0.45 -> merges into sys-1
    ]
    let mergedFrags = VoiceprintTagPlanner.consolidateFragmentClusters(
        in: &segList,
        embeddingsBySegmentID: fragEmbs,
        enrolledProfileIDs: []
    )
    checkEqual(mergedFrags, 1, "voiceprint: consolidates 1-line fragment into established cluster")
    checkEqual(segList[3].speakerID, "sys-1", "voiceprint: fragment adopts target cluster ID")

    // Filtered speaker playback window merges close ranges and steps across gaps.
    let f1 = Segment(track: .system, start: 1.0, end: 3.0, language: "zh", rawText: "a", text: "a")
    let f2 = Segment(track: .system, start: 3.3, end: 5.0, language: "zh", rawText: "b", text: "b") // 0.3s gap -> merges with f1
    let f3 = Segment(track: .system, start: 12.0, end: 14.0, language: "zh", rawText: "c", text: "c")
    let windows = PlaybackFilterWindow.mergedRanges(from: [f3, f1, f2])
    checkEqual(windows.count, 2, "playbackFilter: merges adjacent segments and separates distant ones")
    checkEqual(PlaybackFilterWindow.nextStep(at: 0.2, in: windows), .jumpTo(1.0),
               "playbackFilter: jumps forward to first filtered segment")
    checkEqual(PlaybackFilterWindow.nextStep(at: 3.5, in: windows), .stay,
               "playbackFilter: stays inside active merged range")
    checkEqual(PlaybackFilterWindow.nextStep(at: 6.0, in: windows), .jumpTo(12.0),
               "playbackFilter: skips unfiltered gap to next speaker utterance")
    checkEqual(PlaybackFilterWindow.nextStep(at: 14.5, in: windows), .finishAt(14.15),
               "playbackFilter: finishes cleanly after final filtered utterance")

    // Multi-provider TTS request & response codecs (MiMo, ElevenLabs, Qwen, MiniMax, OpenAI).
    let mimoSpec = TTSPolicy.buildRequestSpec(
        provider: .mimo,
        baseURL: "https://api.xiaomimimo.com/v1",
        apiKey: "mimo-key",
        model: "mimo-v2.5-tts",
        voice: "冰糖",
        text: "你好世界",
        styleInstruction: "温柔一点"
    )
    checkEqual(mimoSpec?.url, "https://api.xiaomimimo.com/v1/chat/completions",
               "tts: MiMo uses /chat/completions")
    checkEqual(mimoSpec?.headers["api-key"], "mimo-key",
               "tts: MiMo sends api-key header")
    let fakeWav = Data(repeating: 0x42, count: 128)
    let mimoJSON = try! JSONSerialization.data(withJSONObject: [
        "choices": [["message": ["audio": ["data": fakeWav.base64EncodedString()]]]]
    ])
    let mimoDecoded = TTSPolicy.decodeAudioResponse(data: mimoJSON, mode: .mimoChatAudioJSON)
    checkEqual(mimoDecoded.audio, fakeWav, "tts: decodes MiMo base64 audio payload")

    let elevenSpec = TTSPolicy.buildRequestSpec(
        provider: .elevenlabs,
        baseURL: "https://api.elevenlabs.io/v1",
        apiKey: "el-key",
        model: "eleven_multilingual_v2",
        voice: "voice123",
        text: "Hello"
    )
    checkEqual(elevenSpec?.url, "https://api.elevenlabs.io/v1/text-to-speech/voice123",
               "tts: ElevenLabs targets /text-to-speech/{voice_id}")
    checkEqual(elevenSpec?.headers["xi-api-key"], "el-key",
               "tts: ElevenLabs sends xi-api-key header")

    let qwenJSON = try! JSONSerialization.data(withJSONObject: [
        "output": ["audio": ["url": "https://example.com/qwen.wav"]]
    ])
    let qwenDecoded = TTSPolicy.decodeAudioResponse(data: qwenJSON, mode: .dashscopeAudioJSON)
    checkEqual(qwenDecoded.remoteURL?.absoluteString, "https://example.com/qwen.wav",
               "tts: extracts Qwen-TTS audio URL")

    let minimaxSpec = TTSPolicy.buildRequestSpec(
        provider: .minimax,
        baseURL: "https://api.minimaxi.com/v1",
        apiKey: "mm-key",
        model: "speech-02-hd",
        voice: "female-tianmei",
        text: "Hi",
        groupID: "grp-42"
    )
    checkEqual(minimaxSpec?.url, "https://api.minimaxi.com/v1/t2a_v2?GroupId=grp-42",
               "tts: MiniMax appends GroupId query parameter")
    let hexSample = Data(repeating: 0xAB, count: 80).map { String(format: "%02x", $0) }.joined()
    let minimaxJSON = try! JSONSerialization.data(withJSONObject: [
        "base_resp": ["status_code": 0],
        "data": ["audio": hexSample],
    ])
    let minimaxDecoded = TTSPolicy.decodeAudioResponse(data: minimaxJSON, mode: .minimaxAudioJSON)
    checkEqual(minimaxDecoded.audio?.count, 80, "tts: decodes MiniMax hex audio data")

    // Configurable data storage path resolution and non-destructive migration.
    checkEqual(DataStoragePaths.resolveRootURL(customPath: "").standardizedFileURL,
               DataStoragePaths.defaultRootURL.standardizedFileURL,
               "storage: empty path resolves to default Application Support root")
    let tempBase = FileManager.default.temporaryDirectory
        .appendingPathComponent("resona-storage-test-\(UUID().uuidString)", isDirectory: true)
    let srcDir = tempBase.appendingPathComponent("src", isDirectory: true)
    let dstDir = tempBase.appendingPathComponent("dst", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempBase) }
    try? FileManager.default.createDirectory(
        at: DataStoragePaths.recordingsURL(root: srcDir).appendingPathComponent("r1", isDirectory: true),
        withIntermediateDirectories: true
    )
    try? Data("{}".utf8).write(to: DataStoragePaths.voiceprintsURL(root: srcDir))
    try? Data("wrong\tright\n".utf8).write(to: DataStoragePaths.userGlossaryURL(root: srcDir))
    let migrated = (try? DataStoragePaths.migrateUserData(from: srcDir, to: dstDir)) ?? -1
    checkEqual(migrated, 3, "storage: migrates recording folder, voiceprints, and glossary")
    check(FileManager.default.fileExists(atPath: DataStoragePaths.voiceprintsURL(root: dstDir).path),
          "storage: voiceprints.json copied to target directory")

    // MARK: - Typing activity tracker (static drafts vs live typing)
    var typingTracker = TypingActivityTracker(graceSeconds: 4.0)
    let tt0 = Date(timeIntervalSince1970: 1_800_000_000)
    // Static non-empty placeholder / draft observed initially does not lock out Reply Sprout.
    check(!typingTracker.update(focusedText: "输入消息...", now: tt0),
          "typing: initial pre-filled draft/placeholder does not suppress")
    check(!typingTracker.update(focusedText: "输入消息...", now: tt0.addingTimeInterval(2)),
          "typing: unchanged draft remains non-blocking")
    // Empty focused box, then user begins typing -> actively typing.
    check(!typingTracker.update(focusedText: "", now: tt0.addingTimeInterval(3)),
          "typing: empty focused box is not typing")
    check(typingTracker.update(focusedText: "好", now: tt0.addingTimeInterval(4)),
          "typing: typing new characters activates grace window")
    check(typingTracker.update(focusedText: "好", now: tt0.addingTimeInterval(6)),
          "typing: stays active within 4s grace window")
    check(!typingTracker.update(focusedText: "好", now: tt0.addingTimeInterval(9)),
          "typing: grace expires cleanly when paused")
    // Clearing input box (message sent) immediately releases suppression.
    check(typingTracker.update(focusedText: "好的", now: tt0.addingTimeInterval(10)),
          "typing: editing text resumes active suppression")
    check(!typingTracker.update(focusedText: "", now: tt0.addingTimeInterval(10.5)),
          "typing: clearing box on send immediately unlocks")

    // MARK: - Continuous voice barge-in, speaker echo guard & turn extension
    // 1. Headphones environment: fast, responsive instant confirmation
    var hpBarge = BargeInDetector()
    hpBarge.noteSpeechStarted(at: 100.0, environment: .headphones)
    check(!hpBarge.shouldInterrupt(rms: 0.20, now: 100.1),
          "bargeIn(headphones): ignores initial 200ms grace")
    check(!hpBarge.shouldInterrupt(rms: 0.06, now: 100.25),
          "bargeIn(headphones): single frame alone does not trigger")
    check(hpBarge.shouldInterrupt(rms: 0.06, now: 100.46),
          "bargeIn(headphones): sustained user speech interrupts cleanly")

    // 2. Speakers without AEC: calibration + adaptive echo floor + Duck-and-Verify
    var spkBarge = BargeInDetector()
    spkBarge.noteSpeechStarted(at: 200.0, environment: .speakerNoAEC)
    checkEqual(spkBarge.evaluate(rms: 0.11, now: 200.2, isOutputPausedDuringProbe: true), .none,
               "bargeIn(speaker): stays silent during calibration window despite 0.11 bleed")
    checkEqual(spkBarge.evaluate(rms: 0.10, now: 200.6, isOutputPausedDuringProbe: true), .none,
               "bargeIn(speaker): settles monitoring with calibrated floor")
    // Normal TTS continuation around 0.11 never triggers even a duck probe (< 0.11 * 1.55)
    checkEqual(spkBarge.evaluate(rms: 0.11, now: 200.8, isOutputPausedDuringProbe: true), .none,
               "bargeIn(speaker): normal TTS echo below adaptive gate does not trigger duck")
    checkEqual(spkBarge.evaluate(rms: 0.11, now: 201.05, isOutputPausedDuringProbe: true), .none,
               "bargeIn(speaker): sustained TTS echo stays ignored")

    // Sudden peak crosses adaptive threshold -> enters Duck probe, then collapses -> false alarm cancelled!
    _ = spkBarge.evaluate(rms: 0.22, now: 201.20, isOutputPausedDuringProbe: true)
    let duckDecision = spkBarge.evaluate(rms: 0.22, now: 201.38, isOutputPausedDuringProbe: true)
    checkEqual(duckDecision, .beginDuckProbe,
               "bargeIn(speaker): loud spike starts duck verification probe")
    // Room reverb settles (<90ms), then mic goes quiet because TTS paused -> echo false alarm cancelled!
    _ = spkBarge.evaluate(rms: 0.05, now: 201.42, isOutputPausedDuringProbe: true)
    _ = spkBarge.evaluate(rms: 0.005, now: 201.52, isOutputPausedDuringProbe: true)
    let cancelDecision = spkBarge.evaluate(rms: 0.004, now: 201.74, isOutputPausedDuringProbe: true)
    checkEqual(cancelDecision, .cancelDuckProbe,
               "bargeIn(speaker): collapsing mic RMS during duck cancels false alarm cleanly")

    // Real human speech keeps RMS elevated even while speaker output is paused/ducked -> confirms!
    _ = spkBarge.evaluate(rms: 0.30, now: 202.30, isOutputPausedDuringProbe: true)
    let duckHuman = spkBarge.evaluate(rms: 0.30, now: 202.48, isOutputPausedDuringProbe: true)
    checkEqual(duckHuman, .beginDuckProbe,
               "bargeIn(speaker): real user voice initiates second duck probe after cooldown")
    checkEqual(spkBarge.evaluate(rms: 0.09, now: 202.55, isOutputPausedDuringProbe: true), .none,
               "bargeIn(speaker): ignores first 90ms settling window after duck")
    checkEqual(spkBarge.evaluate(rms: 0.08, now: 202.60, isOutputPausedDuringProbe: true), .none,
               "bargeIn(speaker): partial probe speech below 100ms continues verifying")
    let confirmDecision = spkBarge.evaluate(rms: 0.08, now: 202.67, isOutputPausedDuringProbe: true)
    checkEqual(confirmDecision, .confirmBargeIn,
               "bargeIn(speaker): sustained mic voice while output is paused confirms real interruption")

    // Post-TTS self-echo text filter
    check(
        TTSOutputEchoMatcher.isSelfEcho(
            heard: "请问有什么我可以帮您的吗",
            spokenUtterances: ["你好，请问有什么我可以帮您的吗？请直接告诉我。"]
        ),
        "echoGuard: filters ASR transcript echoed from Resona TTS output"
    )
    check(
        !TTSOutputEchoMatcher.isSelfEcho(
            heard: "帮我查飞书日程",
            spokenUtterances: ["你好，请问有什么我可以帮您的吗？"]
        ),
        "echoGuard: preserves real unrelated user query"
    )

    func cursorState(continuous: Bool = true, listening: Bool = false,
                     mic: Bool = true, speaking: Bool = false,
                     awaiting: Bool = false, partial: String = "") -> VoiceCursorState {
        VoiceCursorState.resolve(continuous: continuous, listening: listening, micRunning: mic,
                                 speaking: speaking, awaitingAnswer: awaiting, partial: partial)
    }
    checkEqual(cursorState(continuous: false, listening: true, partial: "打开"), .hidden,
               "voice cursor: never displays one-shot input or a cancelled turn")
    checkEqual(cursorState(listening: true), .listening, "voice cursor: ready for next command")
    checkEqual(cursorState(listening: true, partial: "打开日历"), .transcript("打开日历"),
               "voice cursor: shows live transcription")
    checkEqual(cursorState(listening: true, mic: false), .micUnavailable,
               "voice cursor: does not imply capture with no mic")
    checkEqual(cursorState(awaiting: true, partial: "打开日历"), .processing,
               "voice cursor: drops previous transcript while processing")
    checkEqual(cursorState(speaking: true), .speaking, "voice cursor: identifies speech output")
    checkEqual(cursorState(), .preparing, "voice cursor: does not imply listening during resume delay")

    var contMachine = VoiceInteractionMachine()
    check(contMachine.beginCommand(now: 10.0, timeout: WakeTuning.continuousTimeoutSeconds),
          "voice: continuous turn starts with extended timeout")
    contMachine.extendCommand(now: 25.0, minRemaining: 5.0)
    check(!contMachine.tick(now: 28.5, wakeEnabled: false),
          "voice: extended turn does not expire at original 28s deadline")
    check(contMachine.tick(now: 30.1, wakeEnabled: false),
          "voice: extended turn expires cleanly at 30s")
    checkEqual(CommandRouter.route("结束对话", petName: "小鸣").command, .endContinuousVoice,
               "voice: routes end-continuous-chat command")

    // MARK: - Wave A–D core improvements (fuzzy glossary, exports, silence, retention, deep-link, cross-QA, recluster)
    let fuzzyPairs = [("HyperBDR", "HyperBDR"), ("张山", "张三"), ("容灾", "容灾"), ("百炼", "百炼")]
    checkEqual(FuzzyGlossaryMatcher.apply(fuzzyPairs, to: "今天张山和李四一起讨论融灾与白练的接入"),
               "今天张三和李四一起讨论容灾与百炼的接入",
               "glossary: fuzzy normalized pinyin fixes unseen homophone terms")

    let exSegs = [
        Segment(track: .system, start: 1.2, end: 3.8, language: "en",
                rawText: "Hello", text: "Hello team", translation: "大家好", speakerName: "Alice")
    ]
    let srtOut = TranscriptExporter.srt(segments: exSegs)
    check(srtOut.contains("00:00:01,200 --> 00:00:03,800") && srtOut.contains("[Alice] Hello team") && srtOut.contains("大家好"),
          "export: SRT formats timing, speaker, and bilingual text")
    let vttOut = TranscriptExporter.vtt(segments: exSegs)
    check(vttOut.hasPrefix("WEBVTT\n") && vttOut.contains("00:00:01.200 --> 00:00:03.800") && vttOut.contains("<v Alice>Hello team"),
          "export: VTT formats header, dot decimals, and voice tags")
    let sampleRec = Recording(id: "r-exp", kind: .meeting, title: "周会记录",
                              startedAt: Date(timeIntervalSince1970: 1_760_000_000),
                              endedAt: Date(timeIntervalSince1970: 1_760_000_600),
                              directoryName: "r-exp")
    let docxParts = TranscriptExporter.docxXMLParts(
        recording: sampleRec, segments: exSegs, insight: nil, minutesMarkdown: "## 决策\n- 通过方案"
    )
    check(docxParts.contains(where: { $0.path == "word/document.xml" && $0.xml.contains("周会记录") && $0.xml.contains("Hello team") }),
          "export: DOCX builds OOXML parts with minutes and transcript")

    var silMon = SilenceMonitor(thresholdSeconds: 300, cooldownSeconds: 600)
    let st0 = Date(timeIntervalSince1970: 1_760_000_000)
    silMon.reset(at: st0)
    check(!silMon.checkSilence(isRecording: true, maxLevel: 0.001, now: st0.addingTimeInterval(299)),
          "silence: does not fire before threshold")
    check(silMon.checkSilence(isRecording: true, maxLevel: 0.001, now: st0.addingTimeInterval(301)),
          "silence: fires after threshold of dead air")
    check(!silMon.checkSilence(isRecording: true, maxLevel: 0.001, now: st0.addingTimeInterval(400)),
          "silence: respects cooldown after alerting")

    checkEqual(MeetingAlertPolicy.matchApp(bundleIDs: ["com.apple.Safari", "com.tencent.meeting"], isChinese: true),
               "腾讯会议", "meetingAlert: matches known desktop meeting bundle IDs")
    checkEqual(TimestampCitationPolicy.linkifyTimestamps(in: "核心决策 [04:15] 达成一致"),
               "核心决策 [⏱ 04:15](resona://seek/255) 达成一致",
               "minutes: linkifies bracketed timestamps to internal seek URLs")
    checkEqual(TimestampCitationPolicy.parseDeepLink(URL(string: "resona://recording/rec-1?t=128")!),
               .recording(id: "rec-1", seconds: 128),
               "deeplink: parses cross-recording jump URL with seek offset")

    let retNow = Date(timeIntervalSince1970: 1_800_000_000)
    let oldRec = Recording(id: "old", kind: .meeting, title: "Old",
                           startedAt: retNow.addingTimeInterval(-40 * 86_400),
                           endedAt: retNow.addingTimeInterval(-40 * 86_400),
                           directoryName: "old")
    var favOld = Recording(id: "fav", kind: .meeting, title: "Fav",
                           startedAt: retNow.addingTimeInterval(-40 * 86_400),
                           endedAt: retNow.addingTimeInterval(-40 * 86_400),
                           directoryName: "fav")
    favOld.isFavorite = true
    check(AudioRetentionPolicy.isEligibleForAudioCleanup(recording: oldRec, retentionDays: 30, now: retNow),
          "retention: prunes non-favorite recordings older than window")
    check(!AudioRetentionPolicy.isEligibleForAudioCleanup(recording: favOld, retentionDays: 30, now: retNow),
          "retention: protects starred recordings from audio cleanup")

    let qaChunks = LibrarySearchScorer.selectEvidence(
        question: "HyperBDR 报价谁跟进？",
        candidates: [
            (recording: oldRec, segments: [
                Segment(track: .mic, start: 42, end: 46, language: "zh", rawText: "HyperBDR 报价由李四周五发出", text: "HyperBDR 报价由李四周五发出", speakerName: "我")
            ], insight: nil, minutes: "")
        ]
    )
    checkEqual(qaChunks.first?.recordingID, "old",
               "libraryQA: scores and returns matching recording evidence chunk")

    let rcSeg1 = Segment(track: .system, start: 1, end: 3, language: "zh", rawText: "你好", text: "你好", speakerID: "sys-1", speakerName: "说话人 A")
    let rcSeg2 = Segment(track: .system, start: 4, end: 6, language: "zh", rawText: "好的", text: "好的", speakerID: "sys-2", speakerName: "说话人 B")
    var rcSegs = [rcSeg1, rcSeg2]
    let rcEmbs: [UUID: [Float]] = [
        rcSeg1.id: [1, 0, 0, 0],
        rcSeg2.id: [0.98, 0.19, 0, 0]
    ]
    let rcMerged = VoiceprintTagPlanner.reclusterRecording(
        segments: &rcSegs, embeddingsBySegmentID: rcEmbs, profiles: [], isChinese: true
    )
    check(rcMerged > 0 && rcSegs[0].speakerID == rcSegs[1].speakerID,
          "voiceprint: offline recluster merges similar temporary clusters cleanly")

    // MARK: - Curated Sherpa TTS presets (v2.0.4 verified assets)
    checkEqual(SherpaTTSPreset.allCases.count, 3, "tts: three curated Sherpa presets defined")
    checkEqual(SherpaTTSPreset.meloZhEn.asset.sha256.count, 64, "tts: MeloTTS asset has valid SHA-256")
    checkEqual(SherpaTTSPreset.fanchenC.speakerCount, 187, "tts: FanChen preset exposes 187 speakers")
    checkEqual(SherpaTTSPreset.aishell3.asset.sizeBytes, 31_559_701, "tts: AISHELL3 size pin matches archive")
    var ttsJobPhase = SetupPhase.idle
    check(ttsJobPhase.begin(.sherpaTTS("meloZhEn")), "setup: Sherpa TTS download job starts cleanly")
    check(ttsJobPhase.succeed(.sherpaTTS("meloZhEn")), "setup: Sherpa TTS download job completes cleanly")

    // MARK: - Intelligent Hub Core (AgentCore: Skill bootstrapper, origin guard, CLI allowlist, external args)
    let chPrompt = """
    为 其他 Agent 安装或更新 chatshub-reader v2.8.0。不查找开发目录或 .app，不配置 MCP。
    CHATSHUB_API_BASE_URL=http://127.0.0.1:6132
    ChatsHub 主服务实际监听：0.0.0.0:6132
    保留已有 CHATSHUB_API_TOKEN
    1. GET http://127.0.0.1:6132/health 确认 service 为 chatshub、skill.name、skill.version
    2. 调用 GET http://127.0.0.1:6132/api/v2/status 和 GET http://127.0.0.1:6132/api/v2/skill/chatshub-reader
    """
    let parsedCH = SkillPromptInstallParser.parse(chPrompt)
    checkEqual(parsedCH?.baseURL, "http://127.0.0.1:6132", "agent: parses ChatsHub base URL skipping 0.0.0.0 bind notice")
    checkEqual(parsedCH?.serviceName, "chatshub", "agent: parses ChatsHub service name")
    checkEqual(parsedCH?.skillName, "chatshub-reader", "agent: parses skill name")
    checkEqual(parsedCH?.version, "2.8.0", "agent: parses skill version")
    checkEqual(parsedCH?.statusPath, "/api/v2/status", "agent: parses status path")
    checkEqual(parsedCH?.skillPath, "/api/v2/skill/chatshub-reader", "agent: parses skill path")
    checkEqual(parsedCH?.tokenEnvName, "CHATSHUB_API_TOKEN", "agent: parses token env name")

    checkEqual(
        SkillSecurityPolicy.sha256Hex(utf8String: "abc"),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "agent: computes standard UTF-8 SHA-256 hex digest"
    )
    check(
        SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: "http://127.0.0.1:6132",
            pathOrQuery: "/api/v2/messages?q=hello",
            allowedPrefixes: ["/api/v2"]
        )?.absoluteString == "http://127.0.0.1:6132/api/v2/messages?q=hello",
        "agent: resolves relative path under allowed origin & prefix"
    )
    check(
        SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: "http://127.0.0.1:6132",
            pathOrQuery: "http://127.0.0.1:9999/api/v2/messages",
            allowedPrefixes: ["/api/v2"]
        ) == nil,
        "agent: blocks port/origin mismatch on full URL"
    )
    check(
        SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: "http://127.0.0.1:6132",
            pathOrQuery: "/admin/tokens",
            allowedPrefixes: ["/api/v2"]
        ) == nil,
        "agent: blocks path outside allowedPrefixes"
    )
    check(
        SkillSecurityPolicy.isCLIArgsAllowed(args: ["msg", "search", "--query", "上线"], allowedPrefixes: ["msg list", "msg search"]),
        "agent: permits allowlisted CLI subcommand args"
    )
    check(
        !SkillSecurityPolicy.isCLIArgsAllowed(args: ["msg", "search;rm -rf /"], allowedPrefixes: ["msg search"]),
        "agent: rejects shell metacharacters in CLI args"
    )
    check(
        !SkillSecurityPolicy.isCLIArgsAllowed(args: ["msg", "delete", "123"], allowedPrefixes: ["msg list", "msg search"]),
        "agent: rejects non-allowlisted CLI subcommand"
    )
    let sampleManifest = SkillManifest(
        id: "chatshub-reader", name: "chatshub-reader", version: "2.8.0",
        mode: .http, enabled: true, summary: "Search local chats across adapters",
        contentHash: "abc", installedAt: retNow,
        serviceName: "chatshub", baseURL: "http://127.0.0.1:6132"
    )
    let catalogSummary = SkillPromptCatalog.summaryBlock(skills: [sampleManifest], isChinese: true)
    check(catalogSummary.contains("chatshub-reader") && catalogSummary.contains("load_skill"),
          "agent: formats progressive-disclosure catalog summary")
    checkEqual(
        ExternalAgentCommandPolicy.resolvedArgs(template: ["--ask", "{prompt}"], prompt: "Summarize today"),
        ["--ask", "Summarize today"],
        "agent: substitutes {prompt} placeholder safely"
    )

    // Backward-compatible decoding of SkillManifest without scoutQueryPath & Scout URL interpolation
    let legacySkillJSON = """
    {
      "id": "legacy-skill",
      "name": "legacy-skill",
      "version": "1.0.0",
      "mode": "http",
      "enabled": true,
      "summary": "Legacy",
      "contentHash": "abc",
      "installedAt": 1700000000,
      "baseURL": "http://127.0.0.1:6132",
      "allowedPathPrefixes": ["/api/v2"],
      "allowAutoScout": true
    }
    """
    let decodedLegacy = try? JSONDecoder().decode(SkillManifest.self, from: Data(legacySkillJSON.utf8))
    check(decodedLegacy?.id == "legacy-skill" && decodedLegacy?.scoutQueryPath == "",
          "agent: decodes legacy SkillManifest JSON without scoutQueryPath")

    let scoutURL = SkillSecurityPolicy.resolveScoutQueryURL(
        baseURL: "http://127.0.0.1:6132",
        template: "/api/v2/messages?q={query}",
        allowedPrefixes: ["/api/v2"],
        query: "HyperBDR & 报销#1"
    )
    check(scoutURL?.absoluteString.hasPrefix("http://127.0.0.1:6132/api/v2/messages?q=") == true
          && !(scoutURL?.absoluteString.contains("#1") ?? true),
          "agent: safely encodes Scout query template inside bound origin & prefix")

    check(
        SkillSecurityPolicy.resolveScoutQueryURL(
            baseURL: "http://127.0.0.1:6132",
            template: "https://evil.example/api/v2/search?q={query}",
            allowedPrefixes: ["/api/v2"],
            query: "test"
        ) == nil,
        "agent: blocks external origin in Scout query template"
    )

    let scoutHitsJSON = """
    {
      "messages": [
        {"title": "研发群", "text": "HyperBDR 3.2 今晚发版", "url": "http://127.0.0.1:6132/msg/1"}
      ]
    }
    """
    let parsedHits = SkillScoutHitParser.parse(
        data: Data(scoutHitsJSON.utf8),
        fallbackTitle: "ChatsHub",
        limit: 3
    )
    checkEqual(parsedHits.first?.title, "研发群", "agent: parses SkillScoutHitParser message payload")
    checkEqual(parsedHits.first?.snippet, "HyperBDR 3.2 今晚发版", "agent: extracts snippet from SkillScoutHitParser")

    // MARK: - LLMURLPolicy, ErrorParser & OpenAI Responses Codec
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://agione.pro/hyperone/xapi/api", apiProtocol: .openaiResponses)?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/responses",
        "llm: appends /v1/responses when base URL omits /v1"
    )
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://agione.pro/hyperone/xapi/api", apiProtocol: .openai)?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/chat/completions",
        "llm: appends /v1/chat/completions when base URL omits /v1"
    )
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://agione.pro/hyperone/xapi/api", apiProtocol: .anthropic)?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/messages",
        "llm: appends /v1/messages when base URL omits /v1"
    )
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://agione.pro/hyperone/xapi/api/v1", apiProtocol: .openaiResponses)?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/responses",
        "llm: builds /responses URL from /v1 base without doubling /v1"
    )
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://agione.pro/hyperone/xapi/api/v1/responses", apiProtocol: .openaiResponses)?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/responses",
        "llm: deduplicates pasted full /responses endpoint URL"
    )
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://agione.pro/hyperone/xapi/api/v1/responses", apiProtocol: .openai)?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/chat/completions",
        "llm: strips mismatched endpoint suffix when switching protocols"
    )
    checkEqual(
        LLMURLPolicy.endpointURL(baseURL: "https://open.bigmodel.cn/api/paas/v4", apiProtocol: .openai)?.absoluteString,
        "https://open.bigmodel.cn/api/paas/v4/chat/completions",
        "llm: preserves non-v1 version segment (/v4) without injecting /v1"
    )
    checkEqual(
        LLMErrorParser.extractMessage(statusCode: 400, data: Data("{\"message\":\"Invalid request parameters.\"}".utf8)),
        "HTTP 400: Invalid request parameters.",
        "llm: extracts top-level gateway error message"
    )
    let respPayload = LLMResponsesCodec.buildPayload(
        model: "openai/gpt-6.1-terra/9ee5e",
        system: "Be concise.",
        messages: [.user("Hello")],
        stream: true
    )
    check((respPayload["instructions"] as? String) == "Be concise." && respPayload["temperature"] == nil,
          "llm: Responses payload uses instructions and omits reasoning-incompatible temperature")
    let respJSON = """
    {
      "output": [
        {
          "type": "message",
          "role": "assistant",
          "content": [{"type": "output_text", "text": "Hello back!"}]
        },
        {
          "type": "function_call",
          "call_id": "call_123",
          "name": "load_skill",
          "arguments": "{\\"skill_id\\":\\"chatshub-reader\\"}"
        }
      ]
    }
    """
    let parsedResp = LLMResponsesCodec.parseResponse(data: Data(respJSON.utf8))
    checkEqual(parsedResp?.text, "Hello back!", "llm: parses Responses output message text")
    checkEqual(parsedResp?.toolCalls.first?.name, "load_skill", "llm: parses Responses function_call item")

    // MARK: - Reasoning Effort + Inlined SKILL.md Catalog + Voice & Tako Chat Placement
    let respLow = LLMResponsesCodec.buildPayload(
        model: "openai/gpt-6.1-terra/9ee5e",
        system: "Be concise.",
        messages: [.user("Hello")],
        stream: true,
        reasoningEffort: "low"
    )
    checkEqual((respLow["reasoning"] as? [String: String])?["effort"], "low",
               "llm: sets reasoning.effort=low when requested")
    let respOff = LLMResponsesCodec.buildPayload(
        model: "openai/gpt-6.1-terra/9ee5e",
        system: "Be concise.",
        messages: [.user("Hello")],
        stream: true,
        reasoningEffort: "off"
    )
    check(respOff["reasoning"] == nil, "llm: omits reasoning when effort=off")

    let skillOne = SkillManifest(
        id: "chatshub-reader",
        name: "chatshub-reader",
        version: "2.8.0",
        mode: .http,
        enabled: true,
        summary: "Reads ChatsHub messages",
        contentHash: "abc",
        installedAt: Date(),
        serviceName: "ChatsHub",
        baseURL: "http://127.0.0.1:6132",
        allowedPathPrefixes: ["/api/v2/"],
        allowAutoScout: true
    )
    let inlinedOk = SkillPromptCatalog.inlinedCatalogBlock(
        skills: [skillOne],
        markdownBySkillID: ["chatshub-reader": "# API\nGET /api/v2/messages"],
        isChinese: true
    )
    check(inlinedOk.fullyInlined && inlinedOk.block.contains("GET /api/v2/messages"),
          "agent: inlines single compact SKILL.md to save load_skill turn")

    let bigMarkdown = String(repeating: "x", count: 6500)
    let inlinedTooBig = SkillPromptCatalog.inlinedCatalogBlock(
        skills: [skillOne],
        markdownBySkillID: ["chatshub-reader": bigMarkdown],
        isChinese: true
    )
    check(!inlinedTooBig.fullyInlined,
          "agent: falls back to progressive catalog when SKILL.md exceeds 6000 chars")

    let longReply = """
    ## 汇报概览
    今天共有 **3 项** 推进，查看 [详情](https://example.com)。
    """ + String(repeating: "已完成测试验证并通知相关负责人。", count: 16)
    let spoken = SpeechPolicy.spokenReplyText(longReply, maxChars: 900)
    check(!spoken.contains("**") && !spoken.contains("https://") && spoken.count > 160,
          "voice: spokenReplyText strips markdown and preserves full multi-sentence reply beyond 140 chars")

    var meter = PetVoiceMeter()
    for _ in 0..<6 { _ = meter.hear(rms: 0.002) }
    let quietSample = meter.hear(rms: 0.0025)
    check(!quietSample.voice && quietSample.level < 0.25,
          "voiceMeter: calm background noise stays below active voice threshold")
    let loudSample = meter.hear(rms: 0.08)
    check(loudSample.voice && loudSample.level > 0.4,
          "voiceMeter: clear human voice pushes meter level and triggers voice activity")

    checkEqual(
        PetVoiceTranscriptClipper.tailDisplay("1234567890", maxChars: 6),
        "…67890",
        "voiceTranscriptClipper: keeps trailing active speech characters"
    )

    let takoScreen = PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1440, height: 875))
    let desktopChat = PetDesktopChatPlacement.desktopFrame(
        nearPetPanelOrigin: PetPoint(x: 500, y: 700),
        rememberedOrigin: nil,
        screens: [takoScreen]
    )
    check(desktopChat.maxY <= takoScreen.maxY - PetDesktopChatPlacement.verticalMargin + 0.1
          && desktopChat.minX >= takoScreen.minX + PetDesktopChatPlacement.screenMargin - 0.1,
          "petChat: desktop panel stays clamped cleanly within visible screen margins")
    let seat = PetDesktopChatPlacement.seatOrigin(forChatFrame: desktopChat)
    check(abs((seat.x + PetDesktopChatPlacement.panelCenterOffset.x) - (desktopChat.minX + PetDesktopChatPlacement.seatOffsetFromLeft)) < 0.01
          && abs((seat.y + PetDesktopChatPlacement.panelCenterOffset.y) - (desktopChat.maxY - PetDesktopChatPlacement.seatOffsetFromTop)) < 0.01,
          "petChat: header corner seat centers scaled pet inside top-left 52pt bar reserve")

    let attachedWin = PetRect(origin: PetPoint(x: 100, y: 40), size: PetSize(width: 820, height: 800))
    let sideAttached = PetDesktopChatPlacement.sideAttachedFrame(windowFrame: attachedWin, visibleScreen: takoScreen)
    check(abs(sideAttached.minX - attachedWin.maxX) < 0.01
          && abs(sideAttached.minY - attachedWin.minY) < 0.01
          && abs(sideAttached.size.height - attachedWin.size.height) < 0.01,
          "petChat: attached panel welds flush to target right edge with exact top/bottom/height alignment")

    let alreadyRoomWindow = PetRect(origin: PetPoint(x: 100, y: 60), size: PetSize(width: 800, height: 760))
    let noMove = PetMakeRoomPlanner.plan(targetFrame: alreadyRoomWindow, visibleScreen: takoScreen)
    check(!noMove.changed, "makeRoom: skips move when right room already fits chat drawer")

    let fullWidthWindow = PetRect(origin: PetPoint(x: 180, y: 60), size: PetSize(width: 1200, height: 760))
    let narrowedPlan = PetMakeRoomPlanner.plan(targetFrame: fullWidthWindow, visibleScreen: takoScreen)
    check(narrowedPlan.changed
          && narrowedPlan.putFrame.origin.x < fullWidthWindow.origin.x
          && narrowedPlan.putFrame.size.width >= PetMakeRoomPlanner.minimumSharedTargetWidth
          && takoScreen.maxX - narrowedPlan.putFrame.maxX >= PetMakeRoomPlanner.defaultMinChatWidth,
          "makeRoom: slides/narrows window cleanly while respecting minimum target width & chat room")

    let movedRec = MovedWindowRecord(
        pid: 42, appName: "WeChat",
        homeX: 180, homeY: 60, homeWidth: 1200, homeHeight: 760,
        putX: narrowedPlan.putFrame.origin.x, putY: 60,
        putWidth: narrowedPlan.putFrame.size.width, putHeight: 760,
        movedAt: Date()
    )
    check(PetMakeRoomPlanner.isStillWherePut(current: narrowedPlan.putFrame, record: movedRec),
          "makeRoom: verifies window stayed where placed before moving back")
    let manuallyMoved = PetRect(origin: PetPoint(x: 320, y: 60), size: narrowedPlan.putFrame.size)
    check(!PetMakeRoomPlanner.isStillWherePut(current: manuallyMoved, record: movedRec),
          "makeRoom: refuses to overwrite window after user manually drags it elsewhere")

    // MARK: - V0.15 Core Audit Regression Tests

    let chunks = SpeechSentenceSplitter.split(
        "第一句话内容稍微完整一些了。Are you ready for the next part of this deployment? 第三句包含多个分句，看看能否按照最大长度限制进行拆分测试，以确保流式播放足够快。",
        maxChunkChars: 42
    )
    check(chunks.count >= 3, "speechSplitter: splits multi-sentence CJK + EN text into >= 3 chunks")
    check(chunks.allSatisfy { $0.count <= 42 }, "speechSplitter: honors maxChunkChars ceiling")
    check(SpeechSentenceSplitter.split("   \n  ").isEmpty, "speechSplitter: empty whitespace returns []")

    var voiceBarsMeter = PetVoiceMeter()
    checkEqual(voiceBarsMeter.bars.count, 5, "voiceMeter: maintains 5-bar rolling history")
    let baselineTail = voiceBarsMeter.bars[4]
    _ = voiceBarsMeter.hear(rms: 0.002)
    _ = voiceBarsMeter.hear(rms: 0.35)
    check(voiceBarsMeter.bars[4] > baselineTail && voiceBarsMeter.bars.allSatisfy { $0 >= 0.10 && $0 <= 1.0 },
          "voiceMeter: scrolling bars track latest RMS cleanly within [0.10, 1.0]")

    check(!HybridPerceptionPolicy.isSubstantialAXText(
        ["https://example.com/path", "刷新", "New Tab", "Chrome"],
        windowTitle: "Chrome"
    ), "perceptionAX: excludes URL bars, browser boilerplate chrome, and title-only lines")
    check(HybridPerceptionPolicy.isSubstantialAXText(
        ["张伟震：HyperBDR 快照校验已经恢复", "刘训：确认端口映射正常", "客户已反馈验证通过"],
        windowTitle: "WeChat"
    ), "perceptionAX: accepts genuine multi-line content")

    let enRec = Recording(
        id: "r-exp", kind: .meeting, title: "Weekly Sync",
        startedAt: Date(timeIntervalSince1970: 100), endedAt: nil, directoryName: "r-exp"
    )
    let namedSegs = [
        Segment(track: .system, start: 2, end: 5, language: "en",
                rawText: "Hello", text: "Hello", speakerName: "Alice")
    ]
    let mdEn = LibraryMarkdown.document(
        recording: enRec,
        segments: namedSegs,
        minutesMarkdown: "> Source: Zoom\n\n### Summary\nSynced deployment plan.",
        isChinese: false
    )
    check(mdEn.contains("## Smart Minutes") && mdEn.contains("Synced deployment plan.")
          && mdEn.contains("## Transcript") && mdEn.contains("**[00:02] Alice** Hello"),
          "libraryMarkdown: includes Smart Minutes, enrolled speaker names, and English headings")
    check(!mdEn.contains("> Source: Zoom\n\n## Smart Minutes"),
          "libraryMarkdown: strips redundant managed source header inside minutes section")

    checkEqual(TranscriptExporter.sanitizedFilename("2026/12:25 *评审? <Draft>\n", extension: "docx"),
               "2026-12-25 -评审- -Draft-.docx",
               "exporter: strips forbidden path/control characters")
    checkEqual(TranscriptExporter.sanitizedFilename("...", extension: "md"),
               "recording.md",
               "exporter: falls back to safe stem when filename empty")

    checkEqual(TTSProvider.elevenlabs.defaultVoice, "21m00Tcm4TlvDq8ikWAM",
               "tts: uses valid ElevenLabs default voice ID")
    check(AITaskRegistry.all.contains(where: { $0.id == "petChat" })
          && AITaskDescriptor.petChat.id != AITaskDescriptor.copilot.id,
          "aiRegistry: registers distinct petChat task separate from main copilot")
    var taskState = AITaskState.idle.applying(.start)
    check(taskState.isRunning, "aiState: running after start")
    taskState = taskState.applying(.reset)
    check(!taskState.isRunning && taskState.errorMessage == nil, "aiState: reset clears running state cleanly on cancel")

    let compiledGlossary = FuzzyGlossaryMatcher.compile([("张山", "张三"), ("", "容灾")])
    let rewritten = FuzzyGlossaryMatcher.apply(compiledGlossary, to: "今天张山测试融灾演练")
    checkEqual(rewritten, "今天张三测试容灾演练",
               "fuzzyGlossary: precompiled matcher rewrites exact and fuzzy homophones")
    // MARK: - Multi-screen attach, occlusion & flush border guards

    let screen1 = PetRect(origin: .zero, size: PetSize(width: 1440, height: 900))
    let visible1 = PetRect(origin: .zero, size: PetSize(width: 1440, height: 875))
    let screen2 = PetRect(origin: PetPoint(x: 1440, y: 0), size: PetSize(width: 1920, height: 1080))
    let visible2 = PetRect(origin: PetPoint(x: 1440, y: 0), size: PetSize(width: 1920, height: 1055))
    let attachSprite = PetSize(width: 160, height: 140)

    // 1. Invisible alpha=0 and macOS system windows are never attachable.
    let hiddenOverlay = WindowCandidate(
        windowID: 501, pid: 101, appName: "Chrome", bundleID: nil,
        title: "Hidden", frame: PetRect(origin: PetPoint(x: 100, y: 100),
                                        size: PetSize(width: 800, height: 600)),
        layer: 0, isOnScreen: true, zIndex: 0, alpha: 0)
    check(!AttachGeometry.isAttachable(hiddenOverlay, ownPID: 999),
          "attachFilter: transparent alpha=0 window excluded")

    let dockOverlay = WindowCandidate(
        windowID: 502, pid: 102, appName: "Dock", bundleID: "com.apple.dock",
        title: "", frame: PetRect(origin: .zero, size: PetSize(width: 1440, height: 900)),
        layer: 0, isOnScreen: true, zIndex: 0, alpha: 1)
    check(!AttachGeometry.isAttachable(dockOverlay, ownPID: 999),
          "attachFilter: Dock compositor window excluded")

    // 2. Occluded background window cannot steal snap behind front window.
    let frontApp = WindowCandidate(
        windowID: 601, pid: 201, appName: "Chrome", bundleID: nil,
        title: "Front", frame: PetRect(origin: PetPoint(x: 50, y: 50),
                                       size: PetSize(width: 1000, height: 800)),
        layer: 0, isOnScreen: true, zIndex: 0, alpha: 1)
    let occludedBg = WindowCandidate(
        windowID: 602, pid: 202, appName: "Finder", bundleID: nil,
        title: "Behind", frame: PetRect(origin: PetPoint(x: 150, y: 100),
                                        size: PetSize(width: 400, height: 600)),
        layer: 0, isOnScreen: true, zIndex: 1, alpha: 1)
    let overFrontSprite = PetRect(origin: PetPoint(x: 550 - 80, y: 330), size: attachSprite)
    check(AttachGeometry.bestSnap(spriteFrame: overFrontSprite,
                                  candidates: [frontApp, occludedBg],
                                  ownPID: 999) == nil,
          "attachOcclusion: occluded background edge behind front window never steals snap")

    // Adjacent split-screen windows do NOT occlude each other along the shared seam.
    let leftTile = WindowCandidate(
        windowID: 603, pid: 203, appName: "Left", bundleID: nil,
        title: "", frame: PetRect(origin: .zero, size: PetSize(width: 720, height: 875)),
        layer: 0, isOnScreen: true, zIndex: 0, alpha: 1)
    let rightTile = WindowCandidate(
        windowID: 604, pid: 204, appName: "Right", bundleID: nil,
        title: "", frame: PetRect(origin: PetPoint(x: 720, y: 0), size: PetSize(width: 720, height: 875)),
        layer: 0, isOnScreen: true, zIndex: 1, alpha: 1)
    let seamSprite = PetRect(origin: PetPoint(x: 720 - 80, y: 350), size: attachSprite)
    let seamSnap = AttachGeometry.bestSnap(
        spriteFrame: seamSprite, candidates: [leftTile, rightTile],
        ownPID: 999, screens: [screen1])
    checkEqual(seamSnap?.windowID, 603,
               "attachOcclusion: adjacent split-screen front tile still snaps cleanly")

    // 3. Dual-monitor flush window keeps pet + border on host screen.
    let maxWinOn1 = PetRect(origin: .zero, size: PetSize(width: 1440, height: 875))
    let sideDual = AttachGeometry.placementSide(
        edge: .right, ratio: 0.5, spriteSize: attachSprite,
        window: maxWinOn1, screens: [screen1, screen2])
    checkEqual(sideDual, .inside,
               "dualScreen: maximized window right edge perches inside Display 1")
    let followedDual = AttachGeometry.followOrigin(
        edge: .right, side: sideDual, ratio: 0.5, spriteSize: attachSprite,
        window: maxWinOn1, screens: [screen1, screen2])
    check(followedDual.x < 1440,
          "dualScreen: follow origin stays on Display 1 instead of jumping to Display 2")

    // Genuinely spanning window reaching well onto Display 2 (>24pt) picks Display 2 for right edge.
    let spanningWin = PetRect(origin: PetPoint(x: 600, y: 100),
                              size: PetSize(width: 1400, height: 600))
    checkEqual(AttachGeometry.targetScreen(forEdge: .right, ratio: 0.5,
                                           window: spanningWin,
                                           screens: [screen1, screen2]),
               screen2,
               "dualScreen: wide spanning window uses Display 2 for right edge")

    // 4. AttachBorderGeometry clamps outsets at monitor seams & marks flush edges inward.
    let borderMax1 = AttachBorderGeometry.layout(
        outlineRect: maxWinOn1,
        screens: [screen1, screen2],
        visibleScreens: [visible1, visible2])
    check(borderMax1.panelFrame.maxX <= 1440.001 && borderMax1.panelFrame.minX >= -0.001,
          "attachBorder: maximized Display 1 window never spills onto Display 2")
    checkEqual(borderMax1.windowRectInPanel.origin, .zero,
               "attachBorder: zero outset keeps local window rect aligned to origin")
    checkEqual(borderMax1.inwardEdges, [.left, .right, .top, .bottom],
               "attachBorder: flush edges tuck ink inward cleanly")

    let floatingWin = PetRect(origin: PetPoint(x: 1600, y: 150),
                              size: PetSize(width: 800, height: 600))
    let borderFloat2 = AttachBorderGeometry.layout(
        outlineRect: floatingWin,
        screens: [screen1, screen2],
        visibleScreens: [visible1, visible2])
    checkEqual(borderFloat2.inwardEdges, [],
               "attachBorder: floating window on Display 2 keeps outward ink band")
    checkEqual(borderFloat2.windowRectInPanel.origin, PetPoint(x: 16, y: 16),
               "attachBorder: floating window preserves 16pt outset margin")

    let nearSeamWin = PetRect(origin: PetPoint(x: 200, y: 150),
                              size: PetSize(width: 1228, height: 600)) // 12pt from seam at x=1440
    let borderNearSeam = AttachBorderGeometry.layout(
        outlineRect: nearSeamWin,
        screens: [screen1, screen2],
        visibleScreens: [visible1, visible2])
    check(borderNearSeam.panelFrame.maxX <= 1440.001,
          "attachBorder: window 12pt from monitor seam clamps right outset cleanly without spilling onto Display 2")
    checkEqual(borderNearSeam.inwardEdges, [],
               "attachBorder: keeps outward mode when >= flushThreshold")

    // MARK: - Speakerphone Echo Gate & Traditional->Simplified Echo Filter

    checkEqual(CrossTrackEchoFilter.toSimplified("萬與專業叢東絲兩嚴喪個臨為麗"),
               "万与专业丛东丝两严丧个临为丽",
               "echoFilter: converts traditional Chinese characters to simplified")

    let sysSeg = Segment(
        track: .system, start: 10.0, end: 13.0, language: "zh",
        rawText: "今天我们来看一下这个视频的整体架构设计",
        text: "今天我们来看一下这个视频的整体架构设计"
    )
    let tradMicEcho = Segment(
        track: .mic, start: 10.3, end: 13.2, language: "zh",
        rawText: "今天我們來看一下這個視頻的整體架構設計",
        text: "今天我們來看一下這個視頻的整體架構設計"
    )
    check(CrossTrackEchoFilter.isEcho(mic: tradMicEcho, reference: [sysSeg]),
          "echoFilter: traditional mic echo still matches simplified system reference")

    check(SpeakerphoneEchoGate.shouldSuppressMicPreview(
        systemActiveRecently: true, micLevel: 0.06, systemLevel: 0.12),
          "echoGate: suppresses low-energy mic preview while system audio is active")
    check(!SpeakerphoneEchoGate.shouldSuppressMicPreview(
        systemActiveRecently: true, micLevel: 0.25, systemLevel: 0.12),
          "echoGate: allows loud near-field user speech over system audio")
    check(!SpeakerphoneEchoGate.shouldSuppressMicPreview(
        systemActiveRecently: false, micLevel: 0.05, systemLevel: 0.0),
          "echoGate: never suppresses mic when system audio is silent")

    // MARK: - Video Watch Mode Pure Core Tests

    check(BrowserWatchTargetPolicy.isBrowserOrVideoHost(
        appName: "Google Chrome", bundleID: "com.google.Chrome"),
          "videoWatch: Chrome recognized as browser host")
    check(BrowserWatchTargetPolicy.isBrowserOrVideoHost(
        appName: "Safari", bundleID: nil),
          "videoWatch: Safari recognized by app name")
    check(!BrowserWatchTargetPolicy.isBrowserOrVideoHost(
        appName: "微信", bundleID: "com.tencent.xinWeChat"),
          "videoWatch: WeChat is not classified as video browser host")

    check(BrowserWatchTargetPolicy.isWatchVideoIntent("帮我看这个视频并总结"),
          "videoWatch: recognizes Chinese watch-video command")
    check(BrowserWatchTargetPolicy.isWatchVideoIntent("watch this video"),
          "videoWatch: recognizes English watch-video command")
    check(!BrowserWatchTargetPolicy.isWatchVideoIntent("今天天气不错"),
          "videoWatch: rejects unrelated chat prompt")

    check(VideoKeyframePolicy.shouldCaptureKeyframe(
        lastCaptureOffset: nil, currentOffset: 0, existingCount: 0, frameChanged: false),
          "videoWatch: always captures initial keyframe")
    check(!VideoKeyframePolicy.shouldCaptureKeyframe(
        lastCaptureOffset: 2.0, currentOffset: 7.0, existingCount: 1, frameChanged: true),
          "videoWatch: enforces min 8s interval between keyframes")
    check(VideoKeyframePolicy.shouldCaptureKeyframe(
        lastCaptureOffset: 2.0, currentOffset: 11.0, existingCount: 1, frameChanged: true),
          "videoWatch: captures changed frame after min interval")
    check(!VideoKeyframePolicy.shouldCaptureKeyframe(
        lastCaptureOffset: 2.0, currentOffset: 20.0, existingCount: 1, frameChanged: false),
          "videoWatch: skips unchanged frame")

    check(VideoSilenceStopPolicy.shouldEnterCountdown(
        isWatching: true, hasTranscriptContent: true,
        continuousSilenceSeconds: 11.0, countdownDismissed: false),
          "videoWatch: triggers silence countdown after video ends")
    check(!VideoSilenceStopPolicy.shouldEnterCountdown(
        isWatching: true, hasTranscriptContent: false,
        continuousSilenceSeconds: 15.0, countdownDismissed: false),
          "videoWatch: does not auto-stop before any transcript is captured")

    let sampleFrame = VideoKeyframeNote(
        offsetSeconds: 65,
        capturedAt: Date(),
        appName: "Google Chrome",
        windowTitle: "Architecture Talk",
        pageURL: "https://example.com/talk",
        ocrText: "System Design\nAgent Runtime",
        visualCaption: "Slide showing multi-agent diagram",
        imageFilename: "kf-001.jpg"
    )
    checkEqual(sampleFrame.formattedTimestamp, "01:05",
               "videoWatch: formats keyframe timestamp cleanly")
    let builtPrompt = VideoAnalysisComposer.buildAnalysisUserPrompt(
        title: "Architecture Talk",
        appName: "Google Chrome",
        pageURL: "https://example.com/talk",
        transcript: "[01:05] 这里讲解多智能体调度",
        keyframes: [sampleFrame],
        isChinese: true
    )
    check(builtPrompt.contains("https://example.com/talk")
          && builtPrompt.contains("[01:05]")
          && builtPrompt.contains("Slide showing multi-agent diagram")
          && builtPrompt.contains("这里讲解多智能体调度"),
          "videoWatch: composer fuses URL, keyframe timeline, and transcript")

    // Browser attach menu includes watchVideo while keeping all existing entries intact.
    let browserMenuIDs = PetNativeMenu.entries(flags: PetMenuFlags(
        isVideoWatching: false, isBrowserTarget: true, attached: true))
        .flatMap(\.allIDs)
    check(browserMenuIDs.contains(.watchVideo) && browserMenuIDs.contains(.askPet),
          "videoWatch: attached browser menu includes watchVideo action")
}

// MARK: - Audio Pipeline Core (Meetily-inspired DSP, Gap Alignment, 30ms VAD Chunking, Smart AEC Policy)

do {
    // 1. 80 Hz Butterworth high-pass filter removes DC / low-frequency rumble while passing 1 kHz voice band.
    var hpf = BiquadHighPassFilter(sampleRate: 48_000, cutoffHz: 80.0)
    var rumble = (0..<2400).map { i -> Float in
        0.4 + 0.3 * sinf(Float(i) * 2.0 * .pi * 25.0 / 48_000.0)
    }
    rumble.withUnsafeMutableBufferPointer { buf in
        hpf.processInPlace(buf.baseAddress!, count: buf.count)
    }
    let tailRumbleRMS = sqrt(rumble.suffix(960).reduce(0.0) { $0 + Double($1 * $1) } / 960.0)
    check(tailRumbleRMS < 0.05, "audioPipeline: 80Hz HPF suppresses DC and 25Hz rumble")

    hpf.reset()
    var voice = (0..<2400).map { i -> Float in
        0.25 * sinf(Float(i) * 2.0 * .pi * 1000.0 / 48_000.0)
    }
    voice.withUnsafeMutableBufferPointer { buf in
        hpf.processInPlace(buf.baseAddress!, count: buf.count)
    }
    let tailVoiceRMS = sqrt(voice.suffix(960).reduce(0.0) { $0 + Double($1 * $1) } / 960.0)
    check(tailVoiceRMS > 0.16, "audioPipeline: 80Hz HPF preserves 1kHz speech energy")

    // 2. Noise-gated AGC boosts quiet speech without boosting room noise, and limits peaks safely.
    var dsp = MicAudioDSP(sampleRate: 48_000, channels: 1)
    for _ in 0..<8 {
        var quietSpeech = (0..<960).map { i -> Float in
            0.03 * sinf(Float(i) * 2.0 * .pi * 1000.0 / 48_000.0)
        }
        quietSpeech.withUnsafeMutableBufferPointer { buf in
            dsp.processPlanar(channels: [buf.baseAddress!], frameCount: buf.count)
        }
    }
    check(dsp.currentGain > 1.8, "audioPipeline: AGC boosts quiet speech above noise gate")

    for _ in 0..<16 {
        var noiseFloor = (0..<960).map { i -> Float in
            0.002 * sinf(Float(i) * 2.0 * .pi * 1000.0 / 48_000.0)
        }
        noiseFloor.withUnsafeMutableBufferPointer { buf in
            dsp.processPlanar(channels: [buf.baseAddress!], frameCount: buf.count)
        }
    }
    check(dsp.currentGain < 1.15, "audioPipeline: AGC decays gain back near unity on room noise")
    checkEqual(MicAudioDSP.softLimit(0.5), 0.5, "audioPipeline: softLimit leaves normal peaks untouched")
    check(MicAudioDSP.softLimit(3.0) <= MicAudioDSP.hardCeiling
          && MicAudioDSP.softLimit(-3.0) >= -MicAudioDSP.hardCeiling,
          "audioPipeline: softLimit caps extreme peaks below hardCeiling")

    // 3. Gap alignment detects drop/pause gaps (>=0.25s) and clamps fill duration at 3s.
    var aligner = AudioGapAligner()
    checkEqual(aligner.silenceFramesBeforeBuffer(sampleRate: 48_000, frameCount: 4800, nowSeconds: 10.0), 0,
               "audioPipeline: gap aligner inserts 0 frames on initial buffer")
    checkEqual(aligner.silenceFramesBeforeBuffer(sampleRate: 48_000, frameCount: 4800, nowSeconds: 10.12), 0,
               "audioPipeline: gap aligner ignores normal jitter < 0.25s")
    checkEqual(aligner.silenceFramesBeforeBuffer(sampleRate: 16_000, frameCount: 1600, nowSeconds: 10.72), 8000,
               "audioPipeline: gap aligner pads 0.5s gap with 8000 frames @ 16kHz")
    checkEqual(aligner.silenceFramesBeforeBuffer(sampleRate: 16_000, frameCount: 1600, nowSeconds: 25.0), 48_000,
               "audioPipeline: gap aligner clamps huge gap at 3.0s (48000 frames @ 16kHz)")
    aligner.reset()
    checkEqual(aligner.silenceFramesBeforeBuffer(sampleRate: 16_000, frameCount: 1600, nowSeconds: 30.0), 0,
               "audioPipeline: gap aligner reset clears anchor")

    // 4. Fixed 30ms chunk accumulator aligns arbitrary buffers to 960-byte (480-sample @ 16kHz) frames.
    var acc = FixedPCMChunkAccumulator()
    checkEqual(acc.append(Data(repeating: 1, count: 500)).count, 0,
               "audioPipeline: chunker holds <960B remainder")
    let firstEmit = acc.append(Data(repeating: 2, count: 500))
    checkEqual(firstEmit.count, 1, "audioPipeline: chunker emits 1 exact 30ms frame across boundary")
    checkEqual(firstEmit.first?.count, 960, "audioPipeline: emitted frame is 960 bytes (480 samples)")
    let secondEmit = acc.append(Data(repeating: 3, count: 1000))
    checkEqual(secondEmit.count, 1, "audioPipeline: chunker carries 40B remainder into next 960B frame")
    checkEqual(acc.flush()?.count, 80, "audioPipeline: flush returns remaining tail bytes")
    check(acc.flush() == nil, "audioPipeline: second flush returns nil")

    func pcm16(_ samples: [Int16]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            data.append(UInt8(bits & 0xff))
            data.append(UInt8(bits >> 8))
        }
        return data
    }

    func pcm16Samples(_ data: Data) -> [Int16] {
        var result: [Int16] = []
        result.reserveCapacity(data.count / 2)
        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for offset in stride(from: 0, to: data.count - data.count % 2, by: 2) {
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                result.append(Int16(bitPattern: bits))
            }
        }
        return result
    }

    func rms(_ samples: [Int16]) -> Double {
        sqrt(samples.reduce(0.0) { $0 + pow(Double($1) / 32768.0, 2) } / Double(max(1, samples.count)))
    }

    let offlineSampleCount = 32_768 + 777
    let silence = pcm16(Array(repeating: Int16(0), count: offlineSampleCount))
    var silenceGain = OfflineSystemGain()
    let silenceOutput = silenceGain.process(silence) + silenceGain.flush()
    checkEqual(silenceOutput, silence, "offlineGain: silence bypasses byte-for-byte")

    let dc = pcm16(Array(repeating: Int16(1200), count: offlineSampleCount))
    var dcGain = OfflineSystemGain()
    checkEqual(dcGain.process(dc) + dcGain.flush(), dc, "offlineGain: DC bypasses byte-for-byte")

    var noiseState: UInt32 = 0x13579bdf
    let noise = pcm16((0..<offlineSampleCount).map { _ in
        noiseState = noiseState &* 1664525 &+ 1013904223
        return Int16(truncatingIfNeeded: (noiseState >> 17) & 0x07ff) - 1024
    })
    var noiseGain = OfflineSystemGain()
    checkEqual(noiseGain.process(noise) + noiseGain.flush(), noise, "offlineGain: stationary noise bypasses byte-for-byte")

    let normal = pcm16((0..<offlineSampleCount).map { index in
        Int16((0.12 * sin(Double(index) * 2.0 * .pi * 440.0 / 16_000.0) * 32767.0).rounded())
    })
    var normalGain = OfflineSystemGain()
    checkEqual(normalGain.process(normal) + normalGain.flush(), normal, "offlineGain: normal loudness bypasses byte-for-byte")

    let quiet = pcm16((0..<offlineSampleCount).map { index in
        let envelope = 0.5 + 0.5 * sin(Double(index) * 2.0 * .pi * 2.0 / 16_000.0)
        return Int16((0.0021 * envelope * sin(Double(index) * 2.0 * .pi * 440.0 / 16_000.0) * 32767.0).rounded())
    })
    var oneChunkGain = OfflineSystemGain()
    let oneChunkOutput = oneChunkGain.process(quiet) + oneChunkGain.flush()
    var splitGain = OfflineSystemGain()
    var splitOutput = Data()
    var cursor = 0
    for size in [31, 997, 4095, 777, 16384, 513, 2048, 8191] {
        guard cursor < quiet.count else { break }
        let end = min(quiet.count, cursor + size)
        splitOutput.append(splitGain.process(Data(quiet[cursor..<end])))
        cursor = end
    }
    if cursor < quiet.count {
        splitOutput.append(splitGain.process(Data(quiet[cursor..<quiet.count])))
    }
    splitOutput.append(splitGain.flush())
    checkEqual(splitOutput, oneChunkOutput, "offlineGain: arbitrary input chunks are invariant")
    let quietSamples = pcm16Samples(quiet)
    let boostedSamples = pcm16Samples(oneChunkOutput)
    checkEqual(oneChunkOutput.count, quiet.count, "offlineGain: preserves input byte length")
    check(rms(boostedSamples) > rms(quietSamples) * 8.0, "offlineGain: boosts -53.7dBFS-like speech")
    check(boostedSamples.allSatisfy { abs(Double($0) / 32768.0) <= 0.9701 },
          "offlineGain: output peak stays below 0.97")

    var normalPeakSamples = Array(pcm16Samples(normal).prefix(32_768))
    normalPeakSamples[0] = Int16.min
    let normalPeak = pcm16(normalPeakSamples)
    var quietGroup = Data()
    for _ in 0..<4 {
        quietGroup.append(quiet.prefix(65_536))
    }
    var transitionGain = OfflineSystemGain()
    _ = transitionGain.process(quietGroup)
    let transitionOutput = transitionGain.process(normalPeak) + transitionGain.flush()
    checkEqual(transitionOutput, normalPeak, "offlineGain: normal peak window bypasses prior gain")

    let shortFragment = Data(quiet.prefix(777))
    var shortAfterSpeechGain = OfflineSystemGain()
    _ = shortAfterSpeechGain.process(quietGroup)
    let shortOutput = shortAfterSpeechGain.process(shortFragment) + shortAfterSpeechGain.flush()
    checkEqual(shortOutput, shortFragment, "offlineGain: short tail bypasses prior gain")

    let steadyQuiet = pcm16((0..<(32_768 * 4)).map { index in
        Int16((0.0021 * sin(Double(index) * 2.0 * .pi * 440.0 / 16_000.0) * 32767.0).rounded())
    })
    var steadyQuietGain = OfflineSystemGain()
    checkEqual(steadyQuietGain.process(steadyQuiet) + steadyQuietGain.flush(), steadyQuiet,
               "offlineGain: isolated steady quiet tone bypasses")

    let quietWindow = Data(quiet.prefix(65_536))
    let normalWindow = Data(normal.prefix(65_536))
    var gatedInput = quietWindow
    gatedInput.append(normalWindow)
    gatedInput.append(normalWindow)
    gatedInput.append(normalWindow)
    var gatedGain = OfflineSystemGain()
    checkEqual(gatedGain.process(gatedInput) + gatedGain.flush(), gatedInput,
               "offlineGain: four-window gate bypasses isolated quiet window")

    var tailGain = OfflineSystemGain()
    let tailInput = Data(quiet.prefix(777))
    let tailOutput = tailGain.process(tailInput) + tailGain.flush()
    checkEqual(tailOutput.count, tailInput.count, "offlineGain: sub-window flush preserves length")

    var feeder = OfflineSystemASRFeeder()
    let feederInput = Data(quiet.prefix(65_536 + 778))
    let feederOutput = (feeder.process(feederInput) + feeder.flush()).reduce(into: Data()) { result, chunk in
        result.append(chunk)
    }
    checkEqual(feederOutput.count, feederInput.count, "offlineGain: feeder flush preserves tail length")
    var directGain = OfflineSystemGain()
    let directOutput = directGain.process(feederInput) + directGain.flush()
    checkEqual(feederOutput, directOutput, "offlineGain: feeder matches direct gain output")
    check(feeder.flush().isEmpty, "offlineGain: feeder flush is idempotent")

    // 5. Smart hardware AEC route policy avoids macOS VoiceProcessingIO ducking in .auto mode
    // so video/media playback volume stays untouched during meeting recording.
    check(!AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .auto, outputTransport: .builtInSpeaker, captureSystem: true),
          "audioPipeline: auto AEC disabled on built-in speakers to prevent media ducking")
    check(!AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .auto, outputTransport: .externalSpeakerOrDisplay, captureSystem: true),
          "audioPipeline: auto AEC disabled on external speakers to prevent media ducking")
    check(!AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .auto, outputTransport: .wiredHeadphones, captureSystem: true),
          "audioPipeline: auto AEC disabled on wired headphones")
    check(!AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .auto, outputTransport: .bluetooth, captureSystem: true),
          "audioPipeline: auto AEC disabled on bluetooth audio")
    check(!AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .auto, outputTransport: .builtInSpeaker, captureSystem: false),
          "audioPipeline: auto AEC disabled for mic-only session")
    check(AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .on, outputTransport: .wiredHeadphones, captureSystem: false),
          "audioPipeline: forced .on AEC overrides route")
    check(!AudioOutputRoutePolicy.shouldEnableHardwareAEC(
        mode: .off, outputTransport: .builtInSpeaker, captureSystem: true),
          "audioPipeline: forced .off AEC overrides route")
}

// MARK: - Meetily-Inspired Intelligence, Templates, Reasoning Guard, Checkpoints & Whisper Cleanup

do {
    // 1. ReasoningSanitizer strips closed think/thinking blocks, outer fences, and flags dangling markers.
    let closedThink = "<think>internal thought\nstep 2</think>\n```markdown\n> TL;DR\n\n## Decisions\n- Ship v1\n```"
    let cleaned = ReasoningSanitizer.cleanMarkdown(closedThink, allowUnclosed: false)
    checkEqual(cleaned.markdown, "> TL;DR\n\n## Decisions\n- Ship v1",
               "reasoningSanitizer: strips closed <think> and outer markdown fence")
    check(cleaned.strippedReasoning && !cleaned.hasUnterminatedReasoning,
          "reasoningSanitizer: reports clean closure after stripping think block")

    let danglingFinal = "> Partial header\n<think>incomplete thoughts"
    let flagged = ReasoningSanitizer.cleanMarkdown(danglingFinal, allowUnclosed: false)
    check(flagged.hasUnterminatedReasoning,
          "reasoningSanitizer: detects unclosed <think> on finalization")
    let hiddenLive = ReasoningSanitizer.cleanMarkdown(danglingFinal, allowUnclosed: true)
    checkEqual(hiddenLive.markdown, "> Partial header",
               "reasoningSanitizer: hides open <think> during streaming")

    // 2. LLMContextEstimator: CJK + Latin estimation and overlapping sentence-boundary chunking.
    let sampleLong = (1...60).map { "第 \($0) 条会议讨论：关于网关超时的方案对比与灰度计划。" }.joined(separator: " ")
    let estTokens = LLMContextEstimator.roughTokenCount(sampleLong)
    check(estTokens > 600, "contextEstimator: estimates substantial tokens for long CJK text")
    let chunks = LLMContextEstimator.chunkText(sampleLong, maxTokens: 280, overlapTokens: 40)
    check(chunks.count >= 3, "contextEstimator: splits oversized text into multiple overlapping chunks")
    check(chunks.allSatisfy { !$0.isEmpty }, "contextEstimator: produces non-empty chunks")

    // 3. OllamaContextParser reads context_length and num_ctx cleanly.
    let ollamaJSON = #"{"model_info":{"qwen2.context_length":32768},"parameters":"temperature 0.7\nnum_ctx 16384"}"#.data(using: .utf8)!
    checkEqual(OllamaContextParser.extractContextLength(fromJSONData: ollamaJSON, modelName: "qwen2.5:7b"), 32768,
               "ollamaContext: extracts model_info.*.context_length")
    let numCtxJSON = #"{"parameters":"num_ctx 8192"}"#.data(using: .utf8)!
    checkEqual(OllamaContextParser.extractContextLength(fromJSONData: numCtxJSON, modelName: "custom-model"), 8192,
               "ollamaContext: extracts PARAMETER num_ctx fallback")

    // 4. DominantLanguageDetector detects Chinese, English, Japanese, and tie cases.
    let zhSegs = [Segment(track: .system, start: 0, end: 2, language: "", rawText: "", text: "今天我们重点对齐下季度的研发排期和发布节奏")]
    let zhDet = DominantLanguageDetector.detect(segments: zhSegs)
    checkEqual(zhDet.language, .zhHans, "langDetect: detects Simplified Chinese")

    let enSegs = [Segment(track: .system, start: 0, end: 2, language: "", rawText: "", text: "Let us finalize the deployment rollout timeline for next sprint.")]
    let enDet = DominantLanguageDetector.detect(segments: enSegs)
    checkEqual(enDet.language, .en, "langDetect: detects English")

    let jaSegs = [Segment(track: .system, start: 0, end: 2, language: "", rawText: "", text: "次回のリリース計画について確認しましょう。")]
    let jaDet = DominantLanguageDetector.detect(segments: jaSegs)
    checkEqual(jaDet.language, .ja, "langDetect: detects Japanese")

    // 5. CustomTemplateStore parses valid JSON templates and rejects empty names.
    let validTpl = CustomTemplateStore.sampleTemplateJSON().data(using: .utf8)!
    let parsedTpl = try? CustomTemplateStore.decodeAndValidate(data: validTpl)
    check(parsedTpl?.sections.count == 3 && parsedTpl?.sections[2].format == .table,
          "customTemplates: validates JSON schema and snake_case item_format")
    let badTpl = #"{"name":"","sections":[]}"#.data(using: .utf8)!
    check((try? CustomTemplateStore.decodeAndValidate(data: badTpl)) == nil,
          "customTemplates: rejects empty template name/sections")

    // 6. MinutesTranslationCache deterministic fingerprinting.
    let fp1 = MinutesTranslationCache.fingerprint(transcript: "abc", templateID: "default", focusPrompt: "", model: "gpt-4o")
    let fp2 = MinutesTranslationCache.fingerprint(transcript: "abc", templateID: "default", focusPrompt: "focus", model: "gpt-4o")
    check(fp1 != fp2, "minutesCache: fingerprint changes when focusPrompt changes")

    // 7. WhisperHallucinationFilter cleans known boilerplate and repeat loops.
    checkEqual(WhisperHallucinationFilter.clean("Thank you for watching."), "",
               "whisperFilter: drops common end-card hallucination")
    checkEqual(WhisperHallucinationFilter.clean("okay okay okay okay okay okay"), "okay okay",
               "whisperFilter: collapses excessive repeated tokens")
    checkEqual(WhisperHallucinationFilter.clean("我们下周三发布 2.0 版本"), "我们下周三发布 2.0 版本",
               "whisperFilter: preserves genuine speech intact")

    // 8. LLMURLPolicy resolves Ollama & OpenAI model listing endpoints cleanly.
    checkEqual(
        LLMURLPolicy.modelsListingURL(baseURL: "http://localhost:11434/v1", provider: "ollama")?.absoluteString,
        "http://localhost:11434/api/tags",
        "llmURL: resolves Ollama /api/tags URL"
    )
    checkEqual(
        LLMURLPolicy.ollamaShowURL(baseURL: "http://127.0.0.1:11434/v1/chat/completions")?.absoluteString,
        "http://127.0.0.1:11434/api/show",
        "llmURL: resolves Ollama /api/show URL"
    )
    checkEqual(
        LLMURLPolicy.modelsListingURL(baseURL: "https://agione.pro/hyperone/xapi/api", provider: "custom")?.absoluteString,
        "https://agione.pro/hyperone/xapi/api/v1/models",
        "llmURL: resolves OpenAI-compat /v1/models URL"
    )

    // 9. RollingCheckpointPolicy sorts checkpoint chunks numerically.
    let sortedCkpts = RollingCheckpointPolicy.sortedChunkFilenames(
        ["mic-ckpt-010.m4a", "mic-ckpt-002.m4a", "mic-ckpt-000.m4a", "system-ckpt-001.m4a"],
        prefix: "mic"
    )
    checkEqual(sortedCkpts, ["mic-ckpt-000.m4a", "mic-ckpt-002.m4a", "mic-ckpt-010.m4a"],
               "checkpoints: sorts prefix checkpoint chunks numerically and filters other tracks")
    let incompleteRec = Recording(id: "r1", kind: .meeting, title: "Test", startedAt: Date(), endedAt: Date(), directoryName: "r1")
    check(InterruptedRecordingRecoveryPolicy.needsRecovery(recording: incompleteRec, micPartFilenames: [], hasCheckpoints: true),
          "recovery: treats unmerged checkpoint files as needing recovery even when endedAt is set")

    // 10. Freefall-inspired DesktopAgentCore + watchVideo CommandRouter tests.
    checkEqual(DesktopLineParser.parse("open_url \"https://www.bilibili.com\""),
               .openURL("https://www.bilibili.com"),
               "desktopParser: parses open_url")
    check(DesktopLineParser.parse("open_url \"file:///etc/passwd\"") == nil,
          "desktopParser: blocks non-http/https schemes")
    checkEqual(DesktopLineParser.parse("1. press #12"),
               .pressElement(12),
               "desktopParser: strips numbered list prefix and parses press #id")
    checkEqual(DesktopLineParser.parse("click 320.5 480"),
               .clickPoint(x: 320.5, y: 480),
               "desktopParser: parses pixel click coordinates")
    checkEqual(DesktopLineParser.parse("type #3 \"SwiftUI\\n\""),
               .typeElement(elementID: 3, text: "SwiftUI\n"),
               "desktopParser: parses type into element ID with unescaped newline")
    checkEqual(DesktopLineParser.parse("scroll down 8"),
               .scroll(direction: "down", lines: 8),
               "desktopParser: parses scroll direction and lines")
    checkEqual(DesktopLineParser.parse("watch_video"),
               .watchVideo,
               "desktopParser: parses watch_video verb")
    checkEqual(DesktopLineParser.parse("confirm \"Delete draft\""),
               .confirm("Delete draft"),
               "desktopParser: parses confirm gate")
    checkEqual(DesktopLineParser.parse("done \"Finished\""),
               .done("Finished"),
               "desktopParser: parses done summary")

    let streamBuf = DesktopLineStreamBuffer()
    let partial1 = streamBuf.push(delta: "open_app \"Saf")
    check(partial1.isEmpty, "desktopStream: buffers incomplete line before newline")
    let partial2 = streamBuf.push(delta: "ari\"\nattach_browser\nwait ")
    checkEqual(partial2, [.openApp("Safari"), .attachBrowser],
               "desktopStream: emits completed lines immediately as newline arrives")
    let flushedTail = streamBuf.push(delta: "800") + streamBuf.finish()
    checkEqual(flushedTail, [.wait(ms: 800)],
               "desktopStream: flushes final partial command on finish")

    let bilibiliPlan = InstantDesktopRouter.routeVideoSearchAndWatch("帮我搜一个关于 SwiftUI 并发的视频，自己看完并总结")
    check(bilibiliPlan?.platform == .bilibili && bilibiliPlan?.wantsWatchAndSummarize == true,
          "desktopRouter: routes CJK video search + watch intent to Bilibili")
    checkEqual(bilibiliPlan?.query, "SwiftUI 并发",
               "desktopRouter: extracts clean video topic query")
    checkEqual(bilibiliPlan?.followUpPrompt, nil,
               "desktopRouter: pure watch-and-summarize keeps followUpPrompt nil")
    check(bilibiliPlan?.searchURL.hasPrefix("https://search.bilibili.com/all?keyword=") == true,
          "desktopRouter: constructs Bilibili search URL")

    let compoundPlan = InstantDesktopRouter.routeVideoSearchAndWatch(
        "帮我找一个 关于神经网络的学习视频，然后汇总下神经网络的技术部分，应该如何学习。"
    )
    checkEqual(compoundPlan?.platform, .bilibili,
               "desktopRouter: compound CJK video + learning request picks Bilibili")
    checkEqual(compoundPlan?.query, "神经网络",
               "desktopRouter: compound request strips follow-up clause from search keyword")
    checkEqual(compoundPlan?.wantsWatchAndSummarize, false,
               "desktopRouter: compound learning question answers immediately instead of waiting for video finish")
    checkEqual(compoundPlan?.followUpPrompt, "汇总下神经网络的技术部分，应该如何学习",
               "desktopRouter: preserves follow-up knowledge question")

    let explicitWatchCompound = InstantDesktopRouter.routeVideoSearchAndWatch(
        "帮我去B站找一个 Transformer 原理视频，看完并整理公式推导"
    )
    checkEqual(explicitWatchCompound?.query, "Transformer 原理",
               "desktopRouter: explicit watch compound keeps clean query")
    checkEqual(explicitWatchCompound?.wantsWatchAndSummarize, true,
               "desktopRouter: explicit 看完 enables Video Watch even on compound request")

    let ytPlan = InstantDesktopRouter.routeVideoSearchAndWatch("search youtube for Rust async video and summarize")
    check(ytPlan?.platform == .youtube && ytPlan?.wantsWatchAndSummarize == true,
          "desktopRouter: routes YouTube search + watch intent")
    checkEqual(ytPlan?.query, "Rust async",
               "desktopRouter: cleans English YouTube search query")
    checkEqual(ytPlan?.followUpPrompt, nil,
               "desktopRouter: English watch-and-summarize keeps followUpPrompt nil")

    checkEqual(InstantDesktopRouter.routeInstantCommand("打开 B站"),
               [.openURL("https://www.bilibili.com"), .wait(ms: 1000), .attachBrowser, .done("已打开 b站")],
               "desktopRouter: resolves 0-ms open site command")
    checkEqual(InstantDesktopRouter.routeInstantCommand("帮我打开 Google Chrome"),
               [.openApp("Google Chrome"), .done("已打开 Google Chrome")],
               "desktopRouter: resolves 0-ms open app command")
    checkEqual(InstantDesktopRouter.routeInstantCommand("帮我刷新页面"),
               [.pressKey("cmd+r"), .done("")],
               "desktopRouter: resolves browser reload shortcut")

    check(InstantDesktopRouter.canHandleWithoutLLM("帮我搜一个AI视频看完总结"),
          "instantRouter: identifies 0-ms video search+watch shortcut")
    check(!InstantDesktopRouter.canHandleWithoutLLM("刚才会议里谁负责接口联调？"),
          "instantRouter: routes non-shortcut questions cleanly to LLM brain")

    let sampleEls = [
        DesktopElementEntry(id: 1, role: "AXLink", name: "SwiftUI Async Tutorial", value: nil,
                            x: 100, y: 200, width: 240, height: 40, isEnabled: true, isSecure: false, isInteractive: true),
        DesktopElementEntry(id: 2, role: "AXTextField", name: "Password", value: "secret123",
                            x: 100, y: 260, width: 200, height: 32, isEnabled: true, isSecure: true, isInteractive: true),
        DesktopElementEntry(id: 3, role: "AXButton", name: "确认支付 $99", value: nil,
                            x: 100, y: 310, width: 120, height: 32, isEnabled: true, isSecure: false, isInteractive: true),
    ]
    let compactTbl = DesktopElementTableFormatter.compactTable(elements: sampleEls)
    check(compactTbl.contains("#1 [link] \"SwiftUI Async Tutorial\" @(220,220)"),
          "desktopElements: formats compact AX table with center coords")
    check(!compactTbl.contains("secret123"),
          "desktopElements: redacts secure field values from prompt table")
    check(DesktopSafetyGate.requiresConfirmation(command: .pressElement(3), targetElement: sampleEls[2]) != nil,
          "desktopSafety: flags risky payment button click")
    check(DesktopSafetyGate.requiresConfirmation(command: .typeElement(elementID: 2, text: "abc"), targetElement: sampleEls[1]) != nil,
          "desktopSafety: flags typing into secure field")

    var ks = DesktopKillSwitch(windowSeconds: 1.0)
    check(!ks.onEscape(at: 10.0) && !ks.stopped,
          "desktopKillSwitch: first Esc arms window without aborting")
    check(!ks.onEscape(at: 12.0) && !ks.stopped,
          "desktopKillSwitch: Esc after timeout resets rather than aborting")
    check(ks.onEscape(at: 12.5) && ks.stopped,
          "desktopKillSwitch: second Esc inside window triggers kill switch")

    let voiceWatchCmd = CommandRouter.route("小章鱼 帮我看这个视频", petName: "小章鱼")
    checkEqual(voiceWatchCmd.command, .watchVideo,
               "voiceRouter: maps direct watch-this-video voice command to .watchVideo")

    // 11. Multi-screen attach Space policy & non-browser app automation routing.
    check(!AttachLevelPolicy.petJoinsAllSpaces(
        attached: true, dragging: false,
        crossScreenLatching: false, multiScreenSeparateSpaces: true),
          "stack: multi-display separate Spaces omits .canJoinAllSpaces while attached")
    checkEqual(InstantDesktopRouter.routeInstantCommand("打开备忘录"),
               [.openApp("Notes"), .done("已打开 Notes")],
               "desktopRouter: routes 0-ms Chinese app alias to Notes")
    check(!InstantDesktopRouter.canHandleWithoutLLM("帮我在微信里发消息"),
          "instantRouter: sends multi-step app tasks to LLM brain instead of rigid keyword gating")
    let autofillWin = WindowCandidate(
        windowID: 901, pid: 500, appName: "自动填充", bundleID: nil,
        title: "", frame: PetRect(origin: .zero, size: PetSize(width: 312, height: 237)),
        layer: 0, isOnScreen: true, zIndex: 0)
    check(AttachGeometry.isSystemWindow(autofillWin),
          "attachSystem: blocks localized Chinese AutoFill window")
    let wechatIME = WindowCandidate(
        windowID: 902, pid: 501, appName: "微信输入法", bundleID: nil,
        title: "", frame: PetRect(origin: .zero, size: PetSize(width: 500, height: 500)),
        layer: 0, isOnScreen: true, zIndex: 0)
    check(AttachGeometry.isSystemWindow(wechatIME),
          "attachSystem: blocks localized WeChat input method overlay")

    // 12. Freefall LLM-first architecture (zero brittle action-word interception),
    // VLM screenshot mapping, and attached chat resize MakeRoom alignment.
    check(InstantDesktopRouter.canHandleWithoutLLM("刷新页面"),
          "instantRouter: runs 0-ms unambiguous refresh shortcut without LLM")
    check(!InstantDesktopRouter.canHandleWithoutLLM("帮我点一下右上角的登录按钮"),
          "instantRouter: leaves open natural click commands to LLM brain")
    check(!InstantDesktopRouter.canHandleWithoutLLM("把深色模式开启"),
          "instantRouter: leaves natural system toggles to LLM brain")
    check(!InstantDesktopRouter.canHandleWithoutLLM("打开微信的时候为什么老卡住？"),
          "instantRouter: does not misroute question mentioning open-app to 0-ms launch")
    check(!InstantDesktopRouter.canHandleWithoutLLM("这个网页主要讲了什么？"),
          "instantRouter: routes passive page Q&A to LLM brain")

    checkEqual(DesktopLineParser.parse("double 400 260"),
               .doubleClickPoint(x: 400, y: 260),
               "desktopParser: parses double X Y command")
    checkEqual(DesktopLineParser.parse("need_agent"),
               .needAgent,
               "desktopParser: parses need_agent single-stream escalation verb")

    let winBounds = PetRect(origin: PetPoint(x: 200, y: 100), size: PetSize(width: 1200, height: 800))
    let shotMap = DesktopShotMapping(shotWidth: 600, shotHeight: 400, windowCGFrame: winBounds)
    let centerCG = shotMap.toGlobalCG(shotX: 300, shotY: 200)
    check(abs(centerCG.x - 801.0) < 0.05 && abs(centerCG.y - 501.0) < 0.05,
          "shotMapping: maps screenshot pixels to Quartz global points proportionally")
    let mappedTbl = DesktopElementTableFormatter.compactTable(elements: [
        DesktopElementEntry(id: 1, role: "AXButton", name: "Submit", value: nil,
                            x: 780, y: 480, width: 40, height: 40, isEnabled: true, isSecure: false, isInteractive: true)
    ], mapping: shotMap)
    check(mappedTbl.contains("@(300,200)"),
          "desktopElements: renders element coords in screenshot pixel space when mapping active")

    check(DesktopIntentPolicy.shouldCaptureScreenOnTurnZero(goal: "帮我点击右上角的登录按钮"),
          "intentPolicy: inspects screen immediately on unattached click command")
    check(!DesktopIntentPolicy.shouldCaptureScreenOnTurnZero(goal: "解释一下什么是梯度下降"),
          "intentPolicy: skips unattached screen capture for pure conceptual chat")

    let hudScreen = PetRect(origin: PetPoint(x: 0, y: 25), size: PetSize(width: 1440, height: 875))
    let hudSize = PetSize(width: 310, height: 96)
    let normalHudOrigin = DesktopCursorGeometryPolicy.hudOrigin(
        cursorAppKitPoint: PetPoint(x: 500, y: 500),
        panelSize: hudSize,
        visibleFrame: hudScreen
    )
    checkEqual(normalHudOrigin, PetPoint(x: 524, y: 384),
               "cursorHUD: places bubble bottom-right of cursor with clear hotspot offset")
    let rightEdgeHudOrigin = DesktopCursorGeometryPolicy.hudOrigin(
        cursorAppKitPoint: PetPoint(x: 1390, y: 500),
        panelSize: hudSize,
        visibleFrame: hudScreen
    )
    check(rightEdgeHudOrigin.x < 1390 - hudSize.width,
          "cursorHUD: flips bubble left of cursor near right screen edge")
    let bottomEdgeHudOrigin = DesktopCursorGeometryPolicy.hudOrigin(
        cursorAppKitPoint: PetPoint(x: 500, y: 40),
        panelSize: hudSize,
        visibleFrame: hudScreen
    )
    check(bottomEdgeHudOrigin.y >= 40 + DesktopCursorGeometryPolicy.verticalOffset,
          "cursorHUD: flips bubble above cursor near bottom screen edge")

    checkEqual(
        DesktopHUDFormatter.cleanResultPreview("## 总结\n- **完成点击**，正在继续"),
        "总结 · 完成点击，正在继续",
        "hudFormatter: strips markdown decorations cleanly for cursor card"
    )
    checkEqual(
        DesktopHUDFormatter.cleanResultPreview("ABCDEFGHIJ", maxChars: 6),
        "ABCDE…",
        "hudFormatter: truncates long cursor preview with ellipsis"
    )

    let resettleScreen = PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1440, height: 875))
    let widenedWindow = PetRect(origin: PetPoint(x: 0, y: 40), size: PetSize(width: 1120, height: 800))
    let resizeResettle = PetMakeRoomPlanner.plan(targetFrame: widenedWindow, visibleScreen: resettleScreen, preferredChatWidth: 420)
    check(resizeResettle.changed
          && resettleScreen.maxX - resizeResettle.putFrame.maxX >= 419,
          "makeRoom: reserves full preferredChatWidth even when room falls between minWidth and preferredWidth")
    let shortWin = PetRect(origin: PetPoint(x: 100, y: 650), size: PetSize(width: 600, height: 150))
    let shortSide = PetDesktopChatPlacement.sideAttachedFrame(windowFrame: shortWin, visibleScreen: resettleScreen)
    check(abs(shortSide.maxY - shortWin.maxY) < 0.01 && shortSide.size.height >= 200,
          "petChat: keeps top edge welded flush to attached window even when height clamps to minimum 200pt")

    // 13. Locked-body incremental live minutes & timestamp citation segment resolution.
    check(MinutesIncrementalComposer.isNoOpDelta("NO_UPDATE."),
          "minutesIncremental: recognizes NO_UPDATE reply as no-op delta")
    check(MinutesIncrementalComposer.isNoOpDelta("无新增要点。"),
          "minutesIncremental: recognizes localized no-op delta")
    let baseDraft = "> 核心结论\n\n## 核心议题\n- 确定接口协议"
    let firstDelta = MinutesIncrementalComposer.mergeDelta(
        existingBody: baseDraft,
        deltaMarkdown: "- **[部署节奏]** 预计周五发布 [03:15]",
        isChinese: true
    )
    check(firstDelta.hasPrefix(baseDraft) && firstDelta.contains("实时增量记录") && firstDelta.contains("周五发布"),
          "minutesIncremental: preserves locked existing draft verbatim while appending first delta")
    let secondDelta = MinutesIncrementalComposer.mergeDelta(
        existingBody: firstDelta,
        deltaMarkdown: "- [ ] 确认压测报告 — 张三 [05:20]",
        isChinese: true
    )
    check(secondDelta.hasPrefix(firstDelta) && secondDelta.contains("压测报告"),
          "minutesIncremental: appends subsequent delta cleanly without duplicating live-updates header")
    let noOpMerge = MinutesIncrementalComposer.mergeDelta(
        existingBody: secondDelta,
        deltaMarkdown: "NO_UPDATE",
        isChinese: true
    )
    checkEqual(noOpMerge, secondDelta,
               "minutesIncremental: leaves draft untouched on NO_UPDATE")

    let ts1 = final("第一段", start: 5, end: 18)
    let ts2 = final("第二段", start: 40, end: 52)
    let tsPartial = partial("识别中…", start: 60, end: 64)
    checkEqual(TimestampCitationPolicy.findNearestSegmentID(at: 44, in: [ts1, ts2, tsPartial]),
               ts2.id,
               "timestampLocate: matches exact segment covering cited timestamp")
    checkEqual(TimestampCitationPolicy.findNearestSegmentID(at: 26, in: [ts1, ts2, tsPartial]),
               ts1.id,
               "timestampLocate: falls back to nearest committed segment outside bounds")

    // 14. WindowQuickSwitchPolicy + Summon + Voice target-window routing.
    let ownAppPID: Int32 = 999
    let quickScreens = [PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1440, height: 900))]
    let chromeWin = WindowCandidate(
        windowID: 101,
        pid: 10,
        appName: "Google Chrome",
        bundleID: "com.google.Chrome",
        title: "Docs",
        frame: PetRect(origin: PetPoint(x: 40, y: 80), size: PetSize(width: 960, height: 740)),
        layer: 0,
        isOnScreen: true,
        zIndex: 1
    )
    let wechatWin = WindowCandidate(
        windowID: 202,
        pid: 20,
        appName: "WeChat",
        bundleID: "com.tencent.xinWeChat",
        title: "项目沟通群",
        frame: PetRect(origin: PetPoint(x: 680, y: 120), size: PetSize(width: 750, height: 720)),
        layer: 0,
        isOnScreen: true,
        zIndex: 0
    )
    let dockOverlayWin = WindowCandidate(
        windowID: 303,
        pid: 30,
        appName: "Wallpaper",
        bundleID: "com.apple.wallpaper",
        title: "",
        frame: PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1440, height: 900)),
        layer: 0,
        isOnScreen: true,
        zIndex: 0
    )

    let switchable = WindowQuickSwitchPolicy.attachableCandidates(
        from: [dockOverlayWin, chromeWin, wechatWin],
        ownPID: ownAppPID
    )
    checkEqual(switchable.map(\.windowID), [202, 101],
               "quickSwitch: filters system windows and preserves front-to-back zIndex order")

    // While attached to Chrome (101), user switches to WeChat (20) and hits summon -> attaches to WeChat (202).
    checkEqual(
        WindowQuickSwitchPolicy.summonDecision(
            candidates: [chromeWin, wechatWin],
            frontmostPID: 20,
            lastExternalPID: 10,
            ownPID: ownAppPID,
            currentAttachedWindowID: 101
        ),
        .attachTo(wechatWin),
        "quickSwitch: switches attachment straight to new frontmost app WeChat"
    )
    // Pressing summon again while already on WeChat toggles chat on WeChat.
    checkEqual(
        WindowQuickSwitchPolicy.summonDecision(
            candidates: [chromeWin, wechatWin],
            frontmostPID: 20,
            lastExternalPID: 10,
            ownPID: ownAppPID,
            currentAttachedWindowID: 202
        ),
        .toggleChatOnCurrent(wechatWin),
        "quickSwitch: repeat summon on already-attached window toggles Ask Pet chat"
    )
    // Pressing summon while looking at Resona main window recalls pet to Resona.
    checkEqual(
        WindowQuickSwitchPolicy.summonDecision(
            candidates: [chromeWin, wechatWin],
            frontmostPID: ownAppPID,
            lastExternalPID: 20,
            ownPID: ownAppPID,
            currentAttachedWindowID: 101,
            preferExternalOverOwnApp: false
        ),
        .recallToApp,
        "quickSwitch: hotkey inside Resona recalls pet to Resona"
    )
    // Menu bar / Dock click with preferExternalOverOwnApp picks lastExternalPID (WeChat).
    checkEqual(
        WindowQuickSwitchPolicy.summonDecision(
            candidates: [chromeWin, wechatWin],
            frontmostPID: ownAppPID,
            lastExternalPID: 20,
            ownPID: ownAppPID,
            currentAttachedWindowID: nil,
            preferExternalOverOwnApp: true
        ),
        .attachTo(wechatWin),
        "quickSwitch: menu bar / dock snap targets last external app window"
    )

    // Programmatic placement moves .inside automatically when right edge hugs monitor boundary.
    let flushPlacement = WindowQuickSwitchPolicy.programmaticPlacement(
        for: wechatWin,
        screens: quickScreens
    )
    checkEqual(flushPlacement.side, .inside,
               "quickSwitch: perches inside when right window edge is flush with screen border")
    let roomyPlacement = WindowQuickSwitchPolicy.programmaticPlacement(
        for: chromeWin,
        screens: quickScreens
    )
    checkEqual(roomyPlacement.side, .outside,
               "quickSwitch: perches outside when screen has room to the right")

    // Voice / alias query lookup for Chinese & English app names.
    checkEqual(
        WindowQuickSwitchPolicy.findCandidate(matchingQuery: "微信", in: [chromeWin, wechatWin], ownPID: ownAppPID)?.windowID,
        202,
        "quickSwitch: matches WeChat via Chinese alias"
    )
    checkEqual(
        WindowQuickSwitchPolicy.findCandidate(matchingQuery: "浏览器", in: [wechatWin, chromeWin], ownPID: ownAppPID)?.windowID,
        101,
        "quickSwitch: matches Google Chrome via 浏览器 alias"
    )

    let routeWeChat = CommandRouter.route("小鸣小鸣，看微信", petName: "小鸣")
    checkEqual(routeWeChat.command, .attachTargetApp,
               "voice: routes short 看微信 to attachTargetApp")
    checkEqual(routeWeChat.targetAppQuery, "微信",
               "voice: extracts app query for attachTargetApp")

    let routeBrowser = CommandRouter.route("切换到浏览器", petName: "小鸣")
    checkEqual(routeBrowser.command, .attachTargetApp,
               "voice: routes 切换到浏览器 to attachTargetApp")
    checkEqual(routeBrowser.targetAppQuery, "浏览器",
               "voice: extracts 浏览器 target query")

    checkEqual(CommandRouter.route("吸附当前窗口", petName: "小鸣").command,
               .attachHint,
               "voice: routes 吸附当前窗口 to attachHint smart-attach")
    check(CommandRouter.route("帮我看看交付团队今天的工作", petName: "小鸣").command == nil,
          "voice: does not misroute work summary question mentioning 看 as window switch")

    // 15. Multi-screen separate-Spaces policy for attached pet panels.
    check(!AttachLevelPolicy.petJoinsAllSpaces(
        attached: true, dragging: false, crossScreenLatching: false, multiScreenSeparateSpaces: true),
        "multiScreen: attached pet omits canJoinAllSpaces when displays have separate Spaces")
    check(AttachLevelPolicy.petJoinsAllSpaces(
        attached: false, dragging: false, crossScreenLatching: false, multiScreenSeparateSpaces: true),
        "multiScreen: free pet keeps canJoinAllSpaces")
    check(AttachLevelPolicy.petJoinsAllSpaces(
        attached: true, dragging: true, crossScreenLatching: false, multiScreenSeparateSpaces: true),
        "multiScreen: dragging pet keeps canJoinAllSpaces across displays")

    // 16. Global ActionItemsExtractor.
    let extractedItems = ActionItemsExtractor.extract(from: [
        (id: "r1", title: "周会", minutesMarkdown: "## 待办\n- [ ] 发送会议纪要 — 张三\n- [x] 已完成事项\n- [ ] 更新排期"),
        (id: "r2", title: "评审", minutesMarkdown: "* [ ] 补充压测数据")
    ])
    checkEqual(extractedItems.map(\.text),
               ["发送会议纪要 — 张三", "更新排期", "补充压测数据"],
               "actionItems: extracts unchecked markdown tasks across recordings")
    checkEqual(extractedItems.first?.recordingID, "r1",
               "actionItems: preserves source recordingID for jump")

    let manyPendingSources = [
        (
            id: "long-meeting",
            title: "季度规划",
            minutesMarkdown: (1...10).map { "- [ ] 事项 \($0)" }.joined(separator: "\n"),
            insightTodos: ["重复且不可勾选的洞察待办"]
        ),
        (
            id: "older-meeting",
            title: "上周复盘",
            minutesMarkdown: "- [x] 已勾选旧任务\n- [ ] 跟进测试结果",
            insightTodos: ["已勾选旧任务", "跟进测试结果", "多余洞察"]
        ),
        (
            id: "insight-only",
            title: "口述速记",
            minutesMarkdown: "## 摘要\n纯正文没有任务列表",
            insightTodos: ["整理灵感笔记"]
        )
    ]
    let allExtracted = ActionItemsExtractor.extract(from: manyPendingSources)
    checkEqual(allExtracted.count, 12,
               "actionItems: uncapped extraction keeps items beyond 8 across older meetings and insight-only fallback")
    check(allExtracted.contains { $0.recordingID == "older-meeting" && $0.text == "跟进测试结果" },
          "actionItems: older meeting tasks remain visible past 8 items")
    check(!allExtracted.contains { $0.text == "重复且不可勾选的洞察待办" }
          && !allExtracted.contains { $0.text == "已勾选旧任务" }
          && !allExtracted.contains { $0.text == "多余洞察" },
          "actionItems: recordings with minutes checklists do not leak duplicate or completed insight todos")
    check(allExtracted.contains { $0.recordingID == "insight-only" && $0.lineIndex == nil && $0.text == "整理灵感笔记" },
          "actionItems: falls back to insight todos when minutes have no checklist items")
    checkEqual(ActionItemsExtractor.extract(from: manyPendingSources, limit: 8).count, 8,
               "actionItems: explicit limit still caps when requested")

    let manyCompletedSources = (1...10).map { i in
        (id: "c\(i)", title: "会议 \(i)", minutesMarkdown: "- [x] 完成项 \(i)", insightTodos: [String]())
    }
    checkEqual(ActionItemsExtractor.extractCompleted(from: manyCompletedSources).count, 10,
               "actionItems: uncapped completed extraction keeps more than 8 items")

    let collapsed = HomeActionItemsDisplayPolicy.visibleItems(from: allExtracted, expanded: false)
    checkEqual(collapsed.count, HomeActionItemsDisplayPolicy.collapsedLimit,
               "actionItems UI policy: collapsed view caps at 6 items")
    checkEqual(HomeActionItemsDisplayPolicy.overflowCount(totalCount: allExtracted.count), 6,
               "actionItems UI policy: reports remaining overflow count accurately")
    checkEqual(HomeActionItemsDisplayPolicy.visibleItems(from: allExtracted, expanded: true).count, 12,
               "actionItems UI policy: expanded view returns all items")
    let grouped = HomeActionItemsDisplayPolicy.grouped(allExtracted)
    checkEqual(grouped.map(\.recordingID), ["long-meeting", "older-meeting", "insight-only"],
               "actionItems UI policy: groups preserve recording order")
    checkEqual(grouped.map(\.items.count), [10, 1, 1],
               "actionItems UI policy: groups collect items per recording")

    // 17. LiveTranscriptPurifier + TranscriptCoalescer + PartialCommitTracker anti-loss + TranscriptParagraphComposer.
    checkEqual(LiveTranscriptPurifier.purify("，我们继续"), "我们继续",
               "purifier: strips leading punctuation")
    checkEqual(LiveTranscriptPurifier.purify("额，那个那个方案不错"), "那个方案不错",
               "purifier: strips leading filler and collapses oral stutter without eating semantic 那个")
    checkEqual(LiveTranscriptPurifier.purify("谢谢"), "谢谢",
               "purifier: preserves real conversational short reply 谢谢")
    checkEqual(LiveTranscriptPurifier.purify("然后"), "然后",
               "purifier: preserves short conjunction 然后")
    check(LiveTranscriptPurifier.purify("The.") == nil
          && LiveTranscriptPurifier.purify("Yeah") == nil
          && LiveTranscriptPurifier.purify("うん。") == nil,
          "purifier: drops silence/keyboard ASR hallucinations")
    var coalesced: [Segment] = [final("好", start: 0, end: 1.0)]
    TranscriptCoalescer.coalesce(final("我们开始吧", start: 1.8, end: 3.0), into: &coalesced)
    checkEqual(coalesced.count, 1,
               "coalescer: merges rapid same-speaker short fragments")
    checkEqual(coalesced.first?.text, "好，我们开始吧",
               "coalescer: joins merged fragments cleanly")
    TranscriptCoalescer.coalesce(final("跨时间旧段", start: 0.2, end: 0.6), into: &coalesced)
    checkEqual(coalesced.count, 2,
               "coalescer: does not merge out-of-order earlier timestamps")

    do {
        // Anti-loss 1: Partial committed two sentences, then final revised first word AND
        // replaced sentence-ending periods with commas so split.count < committed.count.
        // Trailing uncommitted speech must still be recovered instead of swallowed.
        let tracker = PartialCommitTracker()
        _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练。最后"))
        let c1 = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练。最后确认"))
        checkEqual(c1.newlyCommitted.map { $0.text }, ["今天讨论容灾方案。"], "anti-loss setup 1")
        let c2 = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练。最后确认上线时间。还有"))
        checkEqual(c2.newlyCommitted.map { $0.text }, ["接下来看演练。"], "anti-loss setup 2")
        let tail = tracker.processFinal(final("今天讨论容灾计划，接下来看演练，最后确认上线时间。还有回滚预案。"))
        checkEqual(tail.map { $0.text }, ["最后确认上线时间。", "还有回滚预案。"],
                   "anti-loss: anchors on last committed sentence across comma merge")
    }

    do {
        // Anti-loss 2: Both committed sentences revised slightly AND merged into one comma sentence.
        let tracker = PartialCommitTracker()
        _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练。最后"))
        _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练。最后确认"))
        _ = tracker.processPartial(partial("今天讨论容灾方案。接下来看演练。最后确认明天"))
        // Only 1 sentence committed if second wasn't stabilized; force 2 commits cleanly:
        let tracker2 = PartialCommitTracker()
        _ = tracker2.processPartial(partial("第一句说方案。第二句"))
        _ = tracker2.processPartial(partial("第一句说方案。第二句看演练。第三"))
        _ = tracker2.processPartial(partial("第一句说方案。第二句看演练。第三句确认"))
        let recovered = tracker2.processFinal(final("第一句讲方案，第二句看演示，第三句确认明天上午发版上线。"))
        check(recovered.map { $0.text }.joined().contains("第三句确认明天上午发版上线"),
              "anti-loss: recovers trailing clause even when all earlier sentences revised & merged")
    }

    do {
        // Paragraph composition: CJK & mixed sentences flow continuously with exact UTF-16 ranges.
        var p1 = final("第一句说得比较长。", start: 0.0, end: 2.0)
        var p2 = final("第二句紧接着说。", start: 2.1, end: 4.0)
        var p3 = final("Hello world.", start: 4.2, end: 6.0)
        var p4 = final("Next sentence.", start: 6.1, end: 8.0)
        p1.translation = "First sentence is long."
        p2.translation = "Second follows."
        p3.translation = "你好世界。"
        p4.translation = "下一句。"
        let orig = TranscriptParagraphComposer.composeOriginal(from: [p1, p2, p3, p4])
        checkEqual(orig.text, "第一句说得比较长。第二句紧接着说。Hello world. Next sentence.",
                   "paragraphComposer: joins CJK flush after full-width punct and spaces ASCII sentences")
        checkEqual(orig.runs.count, 4, "paragraphComposer: tracks all 4 runs")
        checkEqual((orig.text as NSString).substring(with: orig.runs[2].range), "Hello world.",
                   "paragraphComposer: exact UTF-16 NSRange for sub-segment 3")
        let hitRun = orig.run(atUTF16Offset: orig.runs[1].range.location + 2)
        checkEqual(hitRun?.segmentID, p2.id,
                   "paragraphComposer: resolves sub-segment from clicked UTF-16 offset")
        let trans = TranscriptParagraphComposer.composeTranslation(from: [p1, p2, p3, p4])
        checkEqual(trans.text, "First sentence is long. Second follows. 你好世界。下一句。",
                   "paragraphComposer: composes continuous translation paragraph with mapped IDs")
        checkEqual(trans.run(forSegmentID: p3.id)?.start, 4.2,
                   "paragraphComposer: translation run retains exact audio timestamp")
    }

    // 18. Same-speaker turn grouping, sandwich smoothing & anchored proofreading.
    var s1 = final("第一句话比较长，说明我们的整体思路。", track: .system, start: 0, end: 4)
    s1.speakerID = "vp-sun"; s1.speakerName = "孙琦"
    let s2 = final("卖 open粉。", track: .system, start: 4.4, end: 5.3) // nil speaker orphan
    var s3 = final("第二句继续补充背景。", track: .system, start: 5.6, end: 9.0)
    s3.speakerID = "vp-sun"; s3.speakerName = "孙琦"
    var s4 = final("买不。对吧？", track: .system, start: 9.3, end: 10.4)
    s4.speakerID = "sys-2"; s4.speakerName = "说话人 B"
    var s5 = final("第三句总结一下这个观点。", track: .system, start: 10.7, end: 14.0)
    s5.speakerID = "vp-sun"; s5.speakerName = "孙琦"
    var s6 = final("另一个人在跨轨说话。", track: .mic, start: 14.2, end: 16.0)
    s6.speakerID = "vp-me"; s6.speakerName = "我"
    var s7 = final("停顿很久之后的新一段。", track: .system, start: 30.0, end: 33.0)
    s7.speakerID = "vp-sun"; s7.speakerName = "孙琦"

    var smoothed = [s1, s2, s3, s4, s5, s6, s7]
    let smoothChanged = VoiceprintTagPlanner.smoothSpeakerTurns(
        in: &smoothed,
        enrolledProfileIDs: ["vp-sun", "vp-me"]
    )
    checkEqual(smoothChanged, 0,
               "smoothing: protects short answers and conflicting identities")
    checkEqual(smoothed[1].speakerID, nil,
               "smoothing: ultra-short orphan stays unassigned")
    checkEqual(smoothed[3].speakerID, "sys-2",
               "smoothing: explicit conflicting identity stays unchanged")
    checkEqual(smoothed[1].start, 4.4,
               "smoothing: preserves exact segment start timestamp")

    let turnGroups = TranscriptTurnGrouper.group(smoothed)
    checkEqual(turnGroups.count, 7,
               "turnGrouper: merges consecutive same-speaker turn and breaks on track switch or >8s gap")
    checkEqual(turnGroups.first?.segments.count, 1,
               "turnGrouper: keeps same-speaker sub-segments inside first turn with intact timestamps")

    // Never steal distinct enrolled speaker even if short.
    var enrolledMid = final("收到", track: .system, start: 9.3, end: 10.0)
    enrolledMid.speakerID = "vp-bob"; enrolledMid.speakerName = "Bob"
    var protectedList = [s1, enrolledMid, s3]
    let protectedChanged = VoiceprintTagPlanner.smoothSpeakerTurns(
        in: &protectedList,
        enrolledProfileIDs: ["vp-sun", "vp-bob"]
    )
    checkEqual(protectedChanged, 0,
               "smoothing: preserves distinct enrolled profile even on short interjection")

    var locked = final("人工指定的说话人", track: .system, start: 20, end: 22)
    locked.speakerID = "manual-host"
    locked.speakerName = "主持人"
    locked.speakerLocked = true
    var lockedNeighbor = final("短回答", track: .system, start: 22.2, end: 22.8)
    lockedNeighbor.speakerID = "sys-9"
    lockedNeighbor.speakerName = "说话人 9"
    var lockedList = [s1, lockedNeighbor, locked]
    _ = VoiceprintTagPlanner.smoothSpeakerTurns(
        in: &lockedList,
        enrolledProfileIDs: []
    )
    checkEqual(lockedList[2].speakerID, "manual-host",
               "smoothing: locked identity remains unchanged")

    let legacySegmentJSON = """
    {"track":"system","start":0,"end":1,"language":"zh","rawText":"旧","text":"旧","speakerID":"legacy"}
    """
    let legacySegment = try? JSONDecoder().decode(Segment.self, from: Data(legacySegmentJSON.utf8))
    checkEqual(legacySegment?.speakerLocked, false,
               "segment: legacy format defaults speakerLocked to false")
    if let legacySegment,
       let encodedLegacy = try? JSONEncoder().encode(legacySegment),
       let encodedObject = try? JSONSerialization.jsonObject(with: encodedLegacy) as? [String: Any] {
        check((encodedObject["speakerLocked"] as? Bool) == false,
              "segment: speakerLocked persists on re-encode")
    } else {
        check(false, "segment: legacy format re-encodes")
    }

    let duplicateA = final("重复向量 A", track: .system, start: 0, end: 1)
    let duplicateB = final("重复向量 B", track: .system, start: 1, end: 2)
    var duplicateAWithSpeaker = duplicateA
    duplicateAWithSpeaker.speakerID = "sys-1"
    var duplicateBWithSpeaker = duplicateB
    duplicateBWithSpeaker.speakerID = "sys-1"
    let duplicatePlan = VoiceprintTagPlanner.plan(
        for: duplicateAWithSpeaker,
        in: [duplicateAWithSpeaker, duplicateBWithSpeaker],
        embeddingsBySegmentID: [duplicateA.id: [1, 0, 0], duplicateB.id: [2, 0, 0]],
        enrolledProfileIDs: [],
        includeSimilarClusters: false
    )
    checkEqual(duplicatePlan.collectedEmbeddings.count, 1,
               "voiceprint: tag planner deduplicates repeated normalized vectors")

    let lockedScanSegment = locked
    let lockedScan = VoiceprintLibraryScanner.scanRecording(
        segments: [lockedScanSegment],
        embeddingsBySegmentID: [lockedScanSegment.id: [1, 0, 0]],
        profiles: [SpeakerProfile(id: "manual-host", name: "Other", role: "", relationship: "",
                                  notes: "", centroid: [1, 0, 0], sampleCount: 1)]
    )
    check(lockedScan[lockedScanSegment.id] == nil,
          "voiceprint: scanner skips locked identity")
    var lockedTracked = locked
    lockedTracked.tempEmbedding = [0, 1, 0]
    SessionSpeakerTracker().resolve(segment: &lockedTracked, profiles: [], isChinese: true)
    checkEqual(lockedTracked.speakerID, "manual-host",
               "voiceprint: online tracker skips locked identity")

    // TranscriptProofreadPolicy validation & alignment safety guardrails.
    checkEqual(TranscriptProofreadPolicy.parseCustomTerms("AI One, ChatCard\nResona，WorkBar"),
               ["AI One", "ChatCard", "Resona", "WorkBar"],
               "proofread: parses comma/newline custom terms cleanly")
    checkEqual(TranscriptProofreadPolicy.validatedEdit(
        original: "A阶 one 做的事儿，然后生利怎么样。",
        candidate: "[1] (孙琦) AI One 做的事儿，然后生意怎么样。"),
        "AI One 做的事儿，然后生意怎么样。",
        "proofread: strips accidental numbering/speaker echo and accepts accurate edit")
    check(TranscriptProofreadPolicy.validatedEdit(
        original: "这是一句超过八个字而且挺完整的会议讨论发言，用来验证不会被乱删。",
        candidate: "总结一下。") == nil,
        "proofread: rejects overly shrunk edits that would distort karaoke timing")
    checkEqual(TranscriptProofreadPolicy.parseBatchJSON(
        "```json\n[\"句一\", \"句二\"]\n```", expectedCount: 2),
        ["句一", "句二"],
        "proofread: parses fenced JSON arrays of expected length")

    // 19. Multiline Freefall streaming parser, partial token streaming, PetChatStep serialization,
    // and multi-display seam stabilization rules.
    let multiBuf = DesktopLineStreamBuffer(allowConversationalProse: true)
    let ml1 = multiBuf.consume(delta: "done \"窗口内容总结：\n")
    check(ml1.commands.isEmpty,
          "desktopStream: newline inside open done quotes does not truncate or cancel early")
    checkEqual(ml1.partialText, "窗口内容总结：\n",
               "desktopStream: streams unclosed multiline quote body cleanly without leading quote")
    let ml2 = multiBuf.consume(delta: "- 第一点：核心内容\n- 第二点：引用 \"Resona\" 的实现\n")
    check(ml2.commands.isEmpty,
          "desktopStream: preserves internal unescaped quotes across multiline body")
    checkEqual(ml2.partialText, "窗口内容总结：\n- 第一点：核心内容\n- 第二点：引用 \"Resona\" 的实现\n",
               "desktopStream: streams updated multiline partial markdown live")
    let ml3 = multiBuf.consume(delta: "\"\n")
    checkEqual(ml3.commands, [.done("窗口内容总结：\n- 第一点：核心内容\n- 第二点：引用 \"Resona\" 的实现")],
               "desktopStream: emits complete multiline done command once closing quote finishes")

    // Unclosed truncated quote on finish strips stray leading quote cleanly.
    let truncBuf = DesktopLineStreamBuffer(allowConversationalProse: true)
    _ = truncBuf.consume(delta: "done \"片段：未闭合结尾")
    checkEqual(truncBuf.finish(), [.done("片段：未闭合结尾")],
               "desktopStream: unclosed quote on finish strips orphan opener cleanly")

    // Raw Markdown conversational prose without done/say wrapper streams live and completes.
    let proseBuf = DesktopLineStreamBuffer(allowConversationalProse: true)
    let p1 = proseBuf.consume(delta: "## 页面概览\n")
    checkEqual(p1.partialText, "## 页面概览",
               "desktopStream: raw Markdown heading streams live without DSL wrapper")
    _ = proseBuf.consume(delta: "- 条目一")
    checkEqual(proseBuf.finish(), [.done("## 页面概览\n- 条目一")],
               "desktopStream: raw Markdown flushes as done reply on finish")

    let fencedBuf = DesktopLineStreamBuffer(allowConversationalProse: true)
    let fencedOut = fencedBuf.push(delta: "```\ndone \"群聊汇总：\n- 重点 A\n- 重点 B\"\n```\n") + fencedBuf.finish()
    checkEqual(fencedOut, [.done("群聊汇总：\n- 重点 A\n- 重点 B")],
               "desktopStream: strips leading markdown code fence around DSL done command")
    checkEqual(DesktopLineStreamBuffer.extractFallbackProse(from: "```\n这是总结正文\n```"),
               "这是总结正文",
               "desktopStream: extractFallbackProse recovers fenced conversational reply")

    // PetChatMessage backward-compatible decoding (old history without steps) & step roundtrip.
    let legacyJSON = #"[{"role":"assistant","text":"历史回复","createdAt":"2026-12-28T10:00:00Z"}]"#.data(using: .utf8)!
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    let legacyMsgs = try? dec.decode([PetChatMessage].self, from: legacyJSON)
    checkEqual(legacyMsgs?.count, 1, "petChat: decodes legacy PetChatMessage without steps field")
    checkEqual(legacyMsgs?.first?.steps, [], "petChat: legacy decoded message defaults to empty steps")

    let richMsg = PetChatMessage(
        role: .assistant,
        text: "总结完毕",
        steps: [
            PetChatStep(kind: .observe, title: "读取窗口画面与控件树", detail: "Safari · 18 个控件", status: .done),
            PetChatStep(kind: .plan, title: "流式理解并规划执行", status: .done)
        ],
        durationMs: 840
    )
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
    if let encoded = try? enc.encode([richMsg]),
       let decoded = try? dec.decode([PetChatMessage].self, from: encoded) {
        checkEqual(decoded.first?.steps.count, 2, "petChat: roundtrips execution trace steps cleanly")
        checkEqual(decoded.first?.durationMs, 840, "petChat: preserves total execution durationMs")
    } else {
        check(false, "petChat: roundtrip encoding failed")
    }

    // Multi-display shared seam straddle enables canJoinAllSpaces while non-seam keeps false.
    let extLeft = PetRect(origin: PetPoint(x: -1920, y: 0), size: PetSize(width: 1920, height: 1080))
    let builtInRight = PetRect(origin: PetPoint(x: 0, y: 0), size: PetSize(width: 1440, height: 900))
    let seamStraddlingPet = PetRect(origin: PetPoint(x: -152, y: 300), size: PetSize(width: 240, height: 168))
    let interiorPet = PetRect(origin: PetPoint(x: -900, y: 300), size: PetSize(width: 240, height: 168))
    check(AttachLevelPolicy.frameStraddlesScreenSeam(seamStraddlingPet, screens: [extLeft, builtInRight]),
          "seam: detects 240pt pet panel extending across external-to-builtin seam")
    check(!AttachLevelPolicy.frameStraddlesScreenSeam(interiorPet, screens: [extLeft, builtInRight]),
          "seam: interior panel inside external display does not straddle seam")
    check(AttachLevelPolicy.petJoinsAllSpaces(
        attached: true, dragging: false, crossScreenLatching: false,
        multiScreenSeparateSpaces: true, straddlesDisplaySeam: true),
          "seam: seam-straddling attached panel enables canJoinAllSpaces under separate Spaces")

    // Cross-screen snap affinity at shared edge prefers same display window even when neighbor zIndex is lower.
    let winOnExt = WindowCandidate(
        windowID: 501, pid: 100, appName: "Terminal", bundleID: nil, title: "Ext",
        frame: PetRect(origin: PetPoint(x: -960, y: 100), size: PetSize(width: 960, height: 800)),
        layer: 0, isOnScreen: true, zIndex: 2
    )
    let winOnBuiltIn = WindowCandidate(
        windowID: 502, pid: 101, appName: "Safari", bundleID: nil, title: "BuiltIn",
        frame: PetRect(origin: PetPoint(x: 0, y: 100), size: PetSize(width: 960, height: 800)),
        layer: 0, isOnScreen: true, zIndex: 0
    )
    let extDragSprite = PetRect(origin: PetPoint(x: -88, y: 430), size: PetSize(width: 160, height: 140)) // midX = -8 (on extLeft)
    let seamSnap = AttachGeometry.bestSnap(
        spriteFrame: extDragSprite,
        candidates: [winOnBuiltIn, winOnExt],
        ownPID: 999,
        screens: [extLeft, builtInRight]
    )
    checkEqual(seamSnap?.windowID, 501,
               "seam: dragging on external display right edge keeps snap on external display instead of oscillating across seam")

    // 20. Pre-recording 所见 entries stay isolated from subsequent meeting recordings.
    checkEqual(ScreenTextSessionIsolation.target(sessionActive: false, sessionFinalizing: false),
               .dailyScreenWatch,
               "seenIsolation: idle screen text routes solely to daily 所见记录")
    checkEqual(ScreenTextSessionIsolation.target(sessionActive: true, sessionFinalizing: false),
               .liveSession,
               "seenIsolation: active session screen text routes to live recording")
    check(!ScreenTextSessionIsolation.inheritPreSessionEntriesOnBegin,
          "seenIsolation: pre-session 所见 buffer must never carry into later meetings")

    // 21. Closed-Loop Phases 1–4 hardening (Meeting alert, Pinned mic, Desktop safety,
    //     Library Q&A scoring, Interactive Minutes todos, ScreenWatch exports,
    //     Meeting auto-stop tracker, Backup merge & Sanitized diagnostics).
    checkEqual(
        MeetingAlertPolicy.detectActiveMeetingApp(
            processes: [.init(bundleID: "com.carlton.resona", isRunningInput: true)],
            runningBundleIDs: ["com.bytedance.feishu"],
            ownMicOnly: true,
            defaultInputRunning: true,
            isChinese: true
        ),
        nil,
        "meetingAlert: Resona wake mic alone does not false-trigger background Feishu"
    )
    checkEqual(
        MeetingAlertPolicy.detectActiveMeetingApp(
            processes: [.init(bundleID: "com.bytedance.feishu", isRunningInput: true)],
            runningBundleIDs: ["com.bytedance.feishu"],
            ownMicOnly: false,
            defaultInputRunning: true,
            isChinese: true
        ),
        "飞书",
        "meetingAlert: active CoreAudio input process detects Feishu call"
    )
    checkEqual(
        MeetingAlertPolicy.detectActiveMeetingApp(
            processes: [
                .init(bundleID: "com.electron.lark", isRunningInput: false),
                .init(bundleID: "com.google.Chrome.helper", isRunningInput: true)
            ],
            runningBundleIDs: ["com.electron.lark", "com.google.Chrome"],
            ownMicOnly: false,
            defaultInputRunning: true,
            isChinese: false
        ),
        nil,
        "meetingAlert: idle Lark in background with non-meeting mic input does not false-trigger"
    )

    let pinnedContext = MicTrackContext(
        state: .recording,
        micDesired: true,
        micRunning: true,
        systemRunning: true,
        activeDeviceID: "usb-shure-uid",
        newDefaultDeviceID: "airpods-uid",
        newDefaultAvailable: true,
        preferredDeviceID: "usb-shure-uid",
        preferredDeviceAvailable: true
    )
    checkEqual(
        MicDeviceChangePolicy.decide(event: .defaultInputChanged, context: pinnedContext),
        .ignore,
        "micPolicy: pinned available device ignores default input change"
    )
    checkEqual(
        MicDeviceChangePolicy.decide(event: .engineConfigurationChanged, context: pinnedContext),
        .restartMicTrack,
        "micPolicy: engineConfigurationChanged still recovers pinned mic track"
    )

    let secureBox = PetRect(origin: PetPoint(x: 100, y: 100), size: PetSize(width: 200, height: 32))
    let riskyBtn = DesktopElementEntry(
        id: 7, role: "AXButton", name: "删除账号", value: nil,
        x: 300, y: 300, width: 90, height: 30, isEnabled: true, isSecure: false, isInteractive: true
    )
    check(
        DesktopSafetyGate.requiresConfirmation(
            command: .clickPoint(x: 150, y: 116),
            targetElement: nil,
            secureRects: [secureBox],
            elements: [riskyBtn],
            targetGlobalPoint: PetPoint(x: 150, y: 116)
        ) != nil,
        "safetyGate: clickPoint inside secure rect requires confirmation"
    )
    check(
        DesktopSafetyGate.requiresConfirmation(
            command: .doubleClickPoint(x: 320, y: 315),
            targetElement: nil,
            secureRects: [],
            elements: [riskyBtn],
            targetGlobalPoint: PetPoint(x: 320, y: 315)
        ) != nil,
        "safetyGate: clickPoint hitting risky AX element requires confirmation"
    )
    check(
        DesktopSafetyGate.requiresConfirmation(
            command: .typeElement(elementID: nil, text: "hello"),
            targetElement: nil,
            secureRects: [secureBox]
        ) != nil,
        "safetyGate: unpinned typeElement with secure field visible requires confirmation"
    )
    check(
        DesktopSafetyGate.requiresConfirmation(command: .pressKey("Cmd+Q"), targetElement: nil) != nil,
        "safetyGate: destructive key chord Cmd+Q requires confirmation"
    )
    checkEqual(
        DesktopSafetyGate.requiresConfirmation(command: .pressKey("Return"), targetElement: nil),
        nil,
        "safetyGate: harmless Return key executes without confirmation"
    )

    let fpBase = MinutesTranslationCache.fingerprint(
        transcript: "hello", templateID: "default", focusPrompt: "", model: "gpt", extraContext: "a"
    )
    let fpChanged = MinutesTranslationCache.fingerprint(
        transcript: "hello", templateID: "default", focusPrompt: "", model: "gpt", extraContext: "b"
    )
    check(fpBase != fpChanged, "minutesCache: extraContext shifts cache fingerprint")

    let todoMd = "- [ ] 确认报价\n- [ ] 确认报价\n- [x] 已归档"
    let toggledFirst = MinutesTodoToggler.toggleTodo(in: todoMd, lineIndex: 0, expectedText: "确认报价")
    checkEqual(toggledFirst, "- [x] 确认报价\n- [ ] 确认报价\n- [x] 已归档",
               "todoToggler: toggles target lineIndex cleanly when duplicates exist")
    let toggledBack = MinutesTodoToggler.toggleTodo(in: toggledFirst ?? "", lineIndex: 0, expectedText: "确认报价")
    checkEqual(toggledBack, todoMd, "todoToggler: toggles checked item back to unchecked")

    let qaMeeting = Recording(
        id: "qa-m1", kind: .meeting, title: "Q4 预算会",
        startedAt: Date(timeIntervalSince1970: 1_760_000_000),
        endedAt: Date(timeIntervalSince1970: 1_760_000_600),
        directoryName: "qa-m1"
    )
    let qaSeen = Recording(
        id: "qa-sw1", kind: .screenWatch, title: "今日所见",
        startedAt: Date(timeIntervalSince1970: 1_760_001_000),
        endedAt: Date(timeIntervalSince1970: 1_760_001_200),
        directoryName: "qa-sw1"
    )
    let noMatchChunks = LibrarySearchScorer.selectEvidence(
        question: "完全不存在的量子加密议题",
        candidates: [(qaMeeting, [final("今天讨论服务器扩容")], nil, "## 结论\n按计划推进")]
    )
    checkEqual(noMatchChunks, [], "libraryQA: unmatched query returns empty instead of unrelated meetings")
    let minutesHitChunks = LibrarySearchScorer.selectEvidence(
        question: "预算",
        candidates: [
            (qaMeeting, [], nil, "## 预算分配\n\n今年 Q4 预算上限为 200 万。"),
            (qaSeen, [], nil, "## 预算屏幕记录")
        ]
    )
    check(minutesHitChunks.count == 2
          && minutesHitChunks.allSatisfy { $0.recordingID == "qa-m1" }
          && minutesHitChunks.contains { $0.excerpt.contains("200 万") },
          "libraryQA: retrieves matching Smart Minutes paragraph and excludes .screenWatch")

    var seenExportRec = qaSeen
    seenExportRec.summary = "浏览器页面巡检摘要"
    let seenEntry = ScreenTextEntry(
        capturedAt: Date(timeIntervalSince1970: 1_760_001_100),
        appName: "Safari", windowTitle: "Dashboard", text: "Cluster healthy: 12 nodes"
    )
    let qaTurn = QAEntry(
        question: "节点状态如何？", answer: "12 个节点全部健康。",
        createdAt: Date(timeIntervalSince1970: 1_760_001_150), model: "test"
    )
    let seenMd = LibraryMarkdown.document(
        recording: seenExportRec, segments: [], insight: nil,
        minutesMarkdown: "", scratchpad: "记住检查证书", qas: [qaTurn], screenTexts: [seenEntry], isChinese: true
    )
    check(seenMd.contains("浏览器页面巡检摘要") && seenMd.contains("Cluster healthy")
          && seenMd.contains("12 个节点全部健康") && seenMd.contains("记住检查证书"),
          "export: Markdown includes summary, scratchpad, Q&A, and .screenWatch screenTexts")
    let seenTxt = TranscriptExporter.plainText(
        recording: seenExportRec, segments: [], insight: nil,
        scratchpad: "记住检查证书", qas: [qaTurn], screenTexts: [seenEntry], isChinese: true
    )
    check(seenTxt.contains("Cluster healthy") && seenTxt.contains("记住检查证书"),
          "export: plainText includes .screenWatch screenTexts and scratchpad")
    let seenDocx = TranscriptExporter.docxXMLParts(
        recording: seenExportRec, segments: [], insight: nil,
        minutesMarkdown: "", scratchpad: "记住检查证书", qas: [qaTurn], screenTexts: [seenEntry], isChinese: true
    )
    check(seenDocx.contains(where: { $0.path == "word/document.xml" && $0.xml.contains("Cluster healthy") }),
          "export: DOCX includes .screenWatch screenTexts")

    var autoStop = MeetingAutoStopTracker()
    let tStart = Date(timeIntervalSince1970: 10_000)
    // Background Feishu open without running input must never false-stop on exit.
    check(!autoStop.update(
        enabled: true, isMeetingRecording: true, processes: [],
        runningBundleIDs: ["com.bytedance.feishu"], maxLevel: 0.05, now: tStart
    ), "autoStop: idle background Feishu does not attach tracker")
    check(!autoStop.update(
        enabled: true, isMeetingRecording: true, processes: [],
        runningBundleIDs: [], maxLevel: 0.0, now: tStart.addingTimeInterval(60)
    ), "autoStop: closing background Feishu does not stop unrelated recording")

    // Active Zoom call stops after exit + quiet grace, or stays open if audio remains active.
    check(!autoStop.update(
        enabled: true, isMeetingRecording: true,
        processes: [.init(bundleID: "us.zoom.xos", isRunningInput: true)],
        runningBundleIDs: ["us.zoom.xos"], maxLevel: 0.04, now: tStart
    ), "autoStop: running Zoom call keeps recording")
    check(!autoStop.update(
        enabled: true, isMeetingRecording: true, processes: [],
        runningBundleIDs: [], maxLevel: 0.0, now: tStart.addingTimeInterval(10)
    ), "autoStop: exit arms quiet countdown without immediate stop")
    check(autoStop.update(
        enabled: true, isMeetingRecording: true, processes: [],
        runningBundleIDs: [], maxLevel: 0.0, now: tStart.addingTimeInterval(35)
    ), "autoStop: exited Zoom + quiet >= 20s stops meeting recording")

    autoStop.reset()
    _ = autoStop.update(
        enabled: true, isMeetingRecording: true,
        processes: [.init(bundleID: "com.bytedance.feishu", isRunningInput: true)],
        runningBundleIDs: ["com.bytedance.feishu"], maxLevel: 0.04, now: tStart
    )
    check(!autoStop.update(
        enabled: true, isMeetingRecording: true, processes: [],
        runningBundleIDs: ["com.bytedance.feishu"], maxLevel: 0.0, now: tStart.addingTimeInterval(30)
    ), "autoStop: Feishu still open waits full 45s quiet window after call ends")
    check(autoStop.update(
        enabled: true, isMeetingRecording: true, processes: [],
        runningBundleIDs: ["com.bytedance.feishu"], maxLevel: 0.0, now: tStart.addingTimeInterval(80)
    ), "autoStop: Feishu call ended + silent >= 45s stops even if chat window stays open")

    // Backup staging root resolution, non-destructive merge, and diagnostics sanitization.
    let fmTest = FileManager.default
    let sandbox = fmTest.temporaryDirectory.appendingPathComponent("resona-core-test-\(UUID().uuidString)", isDirectory: true)
    try? fmTest.createDirectory(at: sandbox, withIntermediateDirectories: true)
    defer { try? fmTest.removeItem(at: sandbox) }

    let wrappedStaging = sandbox.appendingPathComponent("staging", isDirectory: true)
    let nestedRoot = wrappedStaging.appendingPathComponent("MyBackup", isDirectory: true)
    let srcRecs = nestedRoot.appendingPathComponent("recordings/r-new", isDirectory: true)
    try? fmTest.createDirectory(at: srcRecs, withIntermediateDirectories: true)
    try? "wrong\tright\nold\tnew\n".write(
        to: nestedRoot.appendingPathComponent("glossary-asr.tsv"), atomically: true, encoding: .utf8
    )
    let vp1 = SpeakerProfile(id: "sp1", name: "Alice", role: "PM", relationship: "", notes: "", centroid: [1, 0], sampleCount: 1)
    let vp2 = SpeakerProfile(id: "sp2", name: "Bob", role: "Eng", relationship: "", notes: "", centroid: [0, 1], sampleCount: 2)
    if let vpData2 = try? RecordingStore.encoder().encode([vp2]) {
        try? vpData2.write(to: nestedRoot.appendingPathComponent("voiceprints.json"))
    }
    checkEqual(
        DataStoragePaths.resolveUnpackedBackupRoot(in: wrappedStaging)?.lastPathComponent,
        "MyBackup",
        "backup: resolves wrapped subfolder automatically"
    )
    let targetRoot = sandbox.appendingPathComponent("target", isDirectory: true)
    try? fmTest.createDirectory(at: targetRoot, withIntermediateDirectories: true)
    try? "wrong\tright\n".write(
        to: targetRoot.appendingPathComponent("glossary-asr.tsv"), atomically: true, encoding: .utf8
    )
    if let vpData1 = try? RecordingStore.encoder().encode([vp1]) {
        try? vpData1.write(to: targetRoot.appendingPathComponent("voiceprints.json"))
    }
    if let srcResolved = DataStoragePaths.resolveUnpackedBackupRoot(in: wrappedStaging) {
        let mergedCount = (try? DataStoragePaths.mergeBackupData(from: srcResolved, to: targetRoot)) ?? 0
        check(mergedCount >= 3, "backup: merges new recordings, glossary rules, and voiceprints")
    } else {
        check(false, "backup: should resolve staging folder")
    }
    if let mergedVPData = try? Data(contentsOf: targetRoot.appendingPathComponent("voiceprints.json")),
       let mergedProfiles = try? JSONDecoder().decode([SpeakerProfile].self, from: mergedVPData) {
        checkEqual(Set(mergedProfiles.map(\.id)), Set(["sp1", "sp2"]),
                   "backup: merges voiceprint profiles without clobbering existing profiles")
    } else {
        check(false, "backup: merged voiceprints.json readable")
    }
    if let mergedGloss = try? String(contentsOf: targetRoot.appendingPathComponent("glossary-asr.tsv"), encoding: .utf8) {
        let lines = mergedGloss.components(separatedBy: .newlines).filter { !$0.isEmpty }
        checkEqual(lines.count, 2, "backup: glossary union deduplicates existing rules")
    } else {
        check(false, "backup: merged glossary readable")
    }

    let diagText = DiagnosticsReportBuilder.format(
        DiagnosticsReportBuilder.Snapshot(
            appVersion: "0.15.4",
            osVersion: "macOS 15.0",
            architecture: "arm64",
            dataDirectoryPath: "/Users/alice/Library/Application Support/Resona",
            asrEngineMode: "auto",
            asrModelFamily: "sensevoice",
            engineReady: true,
            whisperReady: false,
            pythonFallbackAvailable: false,
            hasMicrophone: true,
            micDevices: ["Built-in Mic [builtIn] *"],
            recordingCount: 12,
            storageFormatted: "24 MB",
            saveAudioFiles: true,
            autoStopWhenMeetingEnds: true,
            proactiveScoutEnabled: true,
            screenTextToLLMEnabled: false,
            ttsProvider: "system",
            skillCount: 2,
            mcpCount: 1,
            recentSetupLogs: ["Loaded /Users/alice/Library/Application Support/Resona/vad.onnx"]
        ),
        homeDirectory: "/Users/alice"
    )
    check(diagText.contains("~/Library/Application Support/Resona") && !diagText.contains("/Users/alice"),
          "diagnostics: sanitizes user home path while keeping non-secret diagnostics")

    // Voiceprint non-overmerging: moderately similar (~0.48) distinct speaker is NOT merged.
    let vpHost = Segment(track: .system, start: 1, end: 4, language: "zh", rawText: "主持人发言", text: "主持人发言",
                         speakerID: "sys-1", speakerName: "说话人 A")
    let vpGuest = Segment(track: .system, start: 5, end: 9, language: "zh", rawText: "嘉宾回答", text: "嘉宾回答",
                          speakerID: "sys-2", speakerName: "说话人 B")
    let vpNonMergeEmbs: [UUID: [Float]] = [
        vpHost.id: [1, 0, 0, 0],
        vpGuest.id: [0.48, 0.877, 0, 0], // cosine ~0.48 < 0.56 (must stay separate)
    ]
    let nonMergePlan = VoiceprintTagPlanner.plan(
        for: vpHost,
        in: [vpHost, vpGuest],
        embeddingsBySegmentID: vpNonMergeEmbs,
        enrolledProfileIDs: [],
        includeSimilarClusters: true
    )
    check(!nonMergePlan.matchedSegmentIDs.contains(vpGuest.id),
          "voiceprint: distinct speaker with 0.48 cosine is not auto-merged when tagging")

    var nonMergeSegs = [vpHost, vpGuest]
    let nonMergeRC = VoiceprintTagPlanner.reclusterRecording(
        segments: &nonMergeSegs,
        embeddingsBySegmentID: vpNonMergeEmbs,
        profiles: [SpeakerProfile(id: "host-1", name: "Host", role: "", relationship: "",
                                  notes: "", centroid: [1, 0, 0, 0], sampleCount: 1)],
        isChinese: true
    )
    check(nonMergeRC >= 0 && nonMergeSegs[0].speakerID == "host-1" && nonMergeSegs[1].speakerID == "sys-2",
          "voiceprint: recluster matches host >=0.56 while keeping 0.48 guest speaker separate")

    var temporaryMatches = [Segment(track: .system, start: 10, end: 12, language: "zh",
                                    rawText: "临时聚类", text: "临时聚类", speakerID: "sys-7")]
    let temporaryMatchID = temporaryMatches[0].id
    _ = VoiceprintTagPlanner.reclusterRecording(
        segments: &temporaryMatches,
        embeddingsBySegmentID: [temporaryMatchID: [1, 0, 0, 0]],
        profiles: [SpeakerProfile(id: "host-1", name: "Host", role: "", relationship: "",
                                  notes: "", centroid: [1, 0, 0, 0], sampleCount: 1)],
        isChinese: true
    )
    checkEqual(temporaryMatches[0].speakerID, "host-1",
               "voiceprint: recluster rematches unlocked temporary cluster")
}

// MARK: - Recording lifecycle integration seam

do {
    let harness = SessionLifecycleIntegrationHarness()
    let first = final("开始录音", start: 0, end: 1)
    let second = final("恢复录音", start: 2, end: 3)
    let tail = final("尾部回调", start: 4, end: 5)

    harness.start()
    checkEqual(harness.state, .recording, "integration: start enters recording")
    checkEqual(harness.lifecycle, .recording, "integration: manifest enters recording")
    harness.emit(first)
    harness.pause()
    harness.emit(final("暂停期间忽略", start: 1, end: 2))
    checkEqual(harness.segments.map(\.text), [first.text],
               "integration: paused ASR output is ignored")
    harness.resume()
    harness.emit(second)
    harness.stop()
    checkEqual(harness.state, .stopping, "integration: stop enters stopping")
    harness.emitDeferredTail(tail)
    harness.completeFlush()
    checkEqual(harness.state, .stopping,
               "integration: flush waits for tail callback drain")
    harness.deliverDeferredTail()
    checkEqual(harness.state, .idle, "integration: drained tail returns to idle")
    checkEqual(harness.lifecycle, .completed, "integration: successful lifecycle completes")
    checkEqual(harness.persistence.savedSegments.map(\.text),
               [first.text, second.text, tail.text],
               "integration: persisted transcript includes tail callback")
    harness.asr.emitTail(final("late stale callback", start: 6, end: 7))
    checkEqual(harness.persistence.savedSegments.count, 3,
               "integration: stale callback cannot mutate completed recording")
}

do {
    let harness = SessionLifecycleIntegrationHarness()
    harness.start()
    harness.emit(final("待恢复录音", start: 0, end: 2))
    harness.persistence.shouldFail = true
    harness.stop()
    harness.completeFlush()
    check(harness.state == .error("persistence"),
          "integration: persistence failure enters error")
    checkEqual(harness.lifecycle, .recoverable,
               "integration: persistence failure marks recoverable")
    checkEqual(harness.persistence.state, .recoverable,
               "integration: persistence failure is visible to recovery")
    harness.persistence.shouldFail = false
    harness.retryFinalization()
    checkEqual(harness.state, .idle, "integration: retry recovers to idle")
    checkEqual(harness.lifecycle, .completed, "integration: retry completes manifest")
}

// MARK: - AI run identity and transcript revision guards

do {
    let segment = final("原始内容")
    let edited = final("用户已经编辑")
    let originalRevision = TranscriptRevision.fingerprint([segment])
    let editedRevision = TranscriptRevision.fingerprint([edited])
    check(originalRevision != editedRevision,
          "ai guard: transcript edit advances input revision")

    var guardState = AITaskRunGuard()
    let oldRun = guardState.begin(
        taskID: "insight", recordingID: "recording-1",
        inputRevision: originalRevision, generation: 1)
    check(guardState.accepts(oldRun, currentInputRevision: originalRevision,
                             currentGeneration: 1, currentRecordingID: "recording-1"),
          "ai guard: current run may write back")
    let newRun = guardState.begin(
        taskID: "insight", recordingID: "recording-1",
        inputRevision: editedRevision, generation: 1)
    check(!guardState.accepts(oldRun, currentInputRevision: originalRevision,
                              currentGeneration: 1, currentRecordingID: "recording-1"),
          "ai guard: superseded result is discarded")
    check(!guardState.accepts(newRun, currentInputRevision: originalRevision,
                              currentGeneration: 1, currentRecordingID: "recording-1"),
          "ai guard: edited transcript rejects old input revision")
    check(guardState.accepts(newRun, currentInputRevision: editedRevision,
                             currentGeneration: 1, currentRecordingID: "recording-1"),
          "ai guard: new input revision may write back")
    guardState.invalidate(taskID: "insight")
    check(!guardState.accepts(newRun, currentInputRevision: editedRevision,
                              currentGeneration: 1, currentRecordingID: "recording-1"),
          "ai guard: cancelled run cannot write back")
}

do {
    let original = [final("第一句"), final("第二句", start: 2, end: 3)]
    let revision = TranscriptRevision.fingerprint(original)
    var runGuard = AITaskRunGuard()
    let run = runGuard.begin(
        taskID: "batchTranslation",
        recordingID: "recording-translation",
        inputRevision: revision,
        generation: 4
    )
    var buffer = original
    buffer[0].translation = "First"
    buffer[1].translation = "Second"

    let editedRevision = TranscriptRevision.fingerprint(
        [final("用户编辑后的第一句"), original[1]])
    check(!runGuard.accepts(
        run,
        currentInputRevision: editedRevision,
        currentGeneration: 4,
        currentRecordingID: "recording-translation"
    ), "batch translation: transcript edit rejects buffered writeback")
    check(runGuard.accepts(
        run,
        currentInputRevision: revision,
        currentGeneration: 4,
        currentRecordingID: "recording-translation"
    ), "batch translation: unchanged transcript accepts final writeback")
    check(!runGuard.accepts(
        run,
        currentInputRevision: revision,
        currentGeneration: 4,
        currentRecordingID: "another-recording"
    ), "batch translation: recording switch rejects old writeback")

    runGuard.invalidate(taskID: "batchTranslation")
    check(!runGuard.accepts(
        run,
        currentInputRevision: revision,
        currentGeneration: 4,
        currentRecordingID: "recording-translation"
    ), "batch translation: cancellation rejects buffered writeback")

    var supersedeGuard = AITaskRunGuard()
    let first = supersedeGuard.begin(
        taskID: "batchTranslation", recordingID: "recording-translation",
        inputRevision: revision, generation: 4)
    let second = supersedeGuard.begin(
        taskID: "batchTranslation", recordingID: "recording-translation",
        inputRevision: revision, generation: 5)
    check(!supersedeGuard.accepts(
        first, currentInputRevision: revision, currentGeneration: 4,
        currentRecordingID: "recording-translation"
    ), "batch translation: superseded run cannot write back")
    check(supersedeGuard.accepts(
        second, currentInputRevision: revision, currentGeneration: 5,
        currentRecordingID: "recording-translation"
    ), "batch translation: newest run owns writeback")

    let partialBatchFailures = 1
    let shouldCommitPartialResults = partialBatchFailures == 0
        && supersedeGuard.accepts(
            second, currentInputRevision: revision, currentGeneration: 5,
            currentRecordingID: "recording-translation")
    let committedAfterPartialFailure = shouldCommitPartialResults ? buffer : original
    check(!shouldCommitPartialResults
          && committedAfterPartialFailure.allSatisfy { $0.translation == nil },
          "batch translation: partial failure discards all buffered results")
}

do {
    let revision = AITaskInputRevision.fingerprint(["pet-chat", "hello"])
    var gate = AIWritebackGate()
    let run = gate.begin(
        taskID: AITaskDescriptor.petChat.id,
        recordingID: "live-recording",
        inputRevision: revision,
        generation: 9
    )
    check(gate.accepts(
        run,
        currentInputRevision: revision,
        currentGeneration: 9,
        currentRecordingID: "live-recording"
    ), "writeback gate: pet chat partial is accepted while active")
    gate.invalidate(taskID: AITaskDescriptor.petChat.id)
    check(!gate.accepts(
        run,
        currentInputRevision: revision,
        currentGeneration: 9,
        currentRecordingID: "live-recording"
    ), "writeback gate: cancelled pet chat late partial is rejected")
}

do {
    var gate = AIWritebackGate()
    let first = gate.begin(
        taskID: AITaskDescriptor.copilot.id,
        recordingID: nil,
        inputRevision: "question-one",
        generation: 3
    )
    let second = gate.begin(
        taskID: AITaskDescriptor.copilot.id,
        recordingID: nil,
        inputRevision: "question-two",
        generation: 3
    )
    check(!gate.accepts(
        first,
        currentInputRevision: "question-one",
        currentGeneration: 3,
        currentRecordingID: nil
    ), "writeback gate: superseded Copilot run cannot update UI")
    check(gate.accepts(
        second,
        currentInputRevision: "question-two",
        currentGeneration: 3,
        currentRecordingID: nil
    ), "writeback gate: newest Copilot run owns final writeback")
}

do {
    var gate = AIWritebackGate()
    let oldSession = gate.begin(
        taskID: AITaskDescriptor.petChat.id,
        recordingID: "recording-old",
        inputRevision: "old-session",
        generation: 4
    )
    check(!gate.accepts(
        oldSession,
        currentInputRevision: "old-session",
        currentGeneration: 5,
        currentRecordingID: "recording-old"
    ), "writeback gate: new session rejects old Pet Chat result")
    let newSession = gate.begin(
        taskID: AITaskDescriptor.petChat.id,
        recordingID: "recording-new",
        inputRevision: "new-session",
        generation: 5
    )
    check(!gate.accepts(
        newSession,
        currentInputRevision: "new-session",
        currentGeneration: 5,
        currentRecordingID: "recording-old"
    ), "writeback gate: recording switch rejects new run on old recording")
}

do {
    var gate = AIWritebackGate()
    let firstQuestion = AITaskInputRevision.fingerprint(["library", "first"])
    let secondQuestion = AITaskInputRevision.fingerprint(["library", "second"])
    let first = gate.begin(
        taskID: AITaskDescriptor.questionAnswer.id,
        recordingID: nil,
        inputRevision: firstQuestion,
        generation: 1
    )
    let second = gate.begin(
        taskID: AITaskDescriptor.questionAnswer.id,
        recordingID: nil,
        inputRevision: secondQuestion,
        generation: 1
    )
    var libraryQA = ""
    if gate.accepts(
        first,
        currentInputRevision: firstQuestion,
        currentGeneration: 1,
        currentRecordingID: nil
    ) {
        libraryQA = "stale answer"
    }
    check(libraryQA.isEmpty,
          "writeback gate: stale Library QA result cannot write back")
    if gate.accepts(
        second,
        currentInputRevision: secondQuestion,
        currentGeneration: 1,
        currentRecordingID: nil
    ) {
        libraryQA = "current answer"
    }
    checkEqual(libraryQA, "current answer",
               "writeback gate: current Library QA result writes back")
}

do {
    var gate = AIWritebackGate()
    let oldContext = AITaskInputRevision.fingerprint(["wechat", "old input"])
    let newContext = AITaskInputRevision.fingerprint(["slack", "new input"])
    let oldRun = gate.begin(
        taskID: AITaskDescriptor.petChat.id,
        recordingID: nil,
        inputRevision: oldContext,
        generation: 7
    )
    let newRun = gate.begin(
        taskID: AITaskDescriptor.petChat.id,
        recordingID: nil,
        inputRevision: newContext,
        generation: 7
    )
    var messages: [String] = []
    if gate.accepts(
        oldRun,
        currentInputRevision: oldContext,
        currentGeneration: 7,
        currentRecordingID: nil
    ) {
        messages.append("old")
    }
    if gate.accepts(
        newRun,
        currentInputRevision: newContext,
        currentGeneration: 7,
        currentRecordingID: nil
    ) {
        messages.append("new")
    }
    checkEqual(messages, ["new"],
               "writeback gate: Pet Chat history is context isolated")
}

// MARK: - Real temporary-directory recording persistence contract

do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(
        "resona-recording-contract-\(UUID().uuidString)", isDirectory: true)
    let legacyRoot = root.appendingPathComponent("meetings", isDirectory: true)
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let store = RecordingStore(rootURL: root, legacyRootURL: legacyRoot)
    let plan = RecordingCapturePlan(
        capturesSystemAudio: false,
        capturesMicrophone: true,
        savesAudioFiles: false,
        voiceprintEnabled: true
    )
    let created = try? store.create(
        kind: .memo, title: "契约测试", capturePlan: plan)
    check(created != nil, "persistence: creates recording in temporary directory")
    if let created {
        let directory = created.directory
        let repository: RecordingRepository = store
        check(repository.list().contains(where: { $0.id == created.recording.id }),
              "repository: adapter lists newly created recording")
        check(repository.directory(for: created.recording) == directory,
              "repository: adapter resolves recording directory")
        check(repository.loadRecording(in: directory)?.id == created.recording.id,
              "repository: adapter reads metadata")
        let recoveryService: RecordingRecoveryService =
            FileRecordingRecoveryService(repository: repository)
        check(recoveryService.discoverCandidates().contains(where: {
            $0.recording.id == created.recording.id
        }), "recovery service: discovers manifest-backed interrupted recording")
        let initial = store.loadManifest(in: directory)
        checkEqual(initial?.lifecycle, .creating,
                   "persistence: new recording starts creating")
        checkEqual(initial?.completedArtifacts, [],
                   "persistence: creating has no completed artifacts")
        checkEqual(initial?.capturePlan, plan,
                   "persistence: capture plan survives manifest write")

        let segment = final("临时目录持久化", start: 0, end: 1)
        try? store.save(
            recording: created.recording, segments: [segment], in: directory)
        let voiceprintsURL = directory.appendingPathComponent("voiceprints.json")
        try? Data("{}".utf8).write(to: voiceprintsURL, options: .atomic)
        check(RecordingStore.artifactSet(in: directory).contains(.embeddings),
              "persistence: manifest detects actual voiceprints.json")
        let afterSave = store.loadManifest(in: directory)
        check(afterSave?.completedArtifacts.contains(.metadata) == true,
              "persistence: metadata recorded after save")
        check(afterSave?.completedArtifacts.contains(.segments) == true,
              "persistence: segments recorded after save")
        check(afterSave?.completedArtifacts.contains(.markdown) == true,
              "persistence: markdown recorded after save")
        check(afterSave?.isComplete(with: RecordingStore.artifactSet(in: directory)) == true,
              "persistence: no-audio capture does not require audio artifacts")

        try? store.updateManifest(in: directory, lifecycle: .recording)
        try? store.updateManifest(in: directory, lifecycle: .stopping)
        try? store.updateManifest(in: directory, lifecycle: .finalizing)
        try? store.updateManifest(
            in: directory,
            lifecycle: .completed,
            completedArtifacts: RecordingStore.artifactSet(in: directory))
        checkEqual(store.loadManifest(in: directory)?.lifecycle, .completed,
                   "persistence: successful recovery contract completes")

        try? fm.removeItem(at: directory.appendingPathComponent("manifest.json"))
        check(!store.manifestExists(in: directory),
              "persistence: missing manifest is detectable")
        check(store.loadRecording(in: directory) != nil,
              "persistence: old recording without manifest remains readable")
        check(!store.loadSegments(in: directory).isEmpty,
              "persistence: old recording segments remain readable")
    }
}

do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(
        "resona-recording-failure-\(UUID().uuidString)", isDirectory: true)
    let legacyRoot = root.appendingPathComponent("meetings", isDirectory: true)
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let store = RecordingStore(rootURL: root, legacyRootURL: legacyRoot)
    let plan = RecordingCapturePlan(
        capturesSystemAudio: true,
        capturesMicrophone: true,
        savesAudioFiles: true,
        voiceprintEnabled: false
    )
    if let created = try? store.create(
        kind: .meeting, title: "失败契约", capturePlan: plan) {
        let directory = created.directory
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try? Data("not-json".utf8).write(to: manifestURL, options: .atomic)
        check(store.manifestExists(in: directory),
              "persistence: corrupt manifest file remains discoverable")
        check(store.loadManifest(in: directory) == nil,
              "persistence: corrupt manifest is rejected")

        let failureDirectory = directory.appendingPathComponent("segments.json")
        try? fm.removeItem(at: failureDirectory)
        try? fm.createDirectory(at: failureDirectory, withIntermediateDirectories: true)
        do {
            try store.saveSegmentsOnly([final("写入失败")], in: directory)
            check(false, "persistence: directory collision must fail segment save")
        } catch {
            check(true, "persistence: segment save failure is observable")
        }

        let recoverable = RecordingManifest(
            recordingID: created.recording.id,
            lifecycle: .recoverable,
            completedArtifacts: [.metadata, .segments, .markdown],
            capturePlan: plan,
            failureMessage: "segments unavailable"
        )
        let data = try? RecordingStore.encoder().encode(recoverable)
        try? data?.write(to: manifestURL, options: .atomic)
        let missing = RecordingStore.artifactSet(in: directory)
        check(!recoverable.isComplete(with: missing),
              "persistence: missing required audio prevents recovery completion")
        try? store.updateManifest(in: directory, lifecycle: .finalizing)
        do {
            try store.updateManifest(
                in: directory,
                lifecycle: .completed,
                completedArtifacts: missing)
            check(false, "persistence: incomplete recovery cannot complete")
        } catch {
            check(true, "persistence: incomplete recovery stays recoverable")
        }
        try? store.updateManifest(
            in: directory,
            lifecycle: .recoverable,
            failureMessage: "missing required audio")
        checkEqual(store.loadManifest(in: directory)?.lifecycle, .recoverable,
                   "persistence: failed recovery remains recoverable")
    } else {
        check(false, "persistence: failure fixture creates recording")
    }
}

// MARK: - Result

func runSpeakerEditTests() {
    let first = UUID()
    let second = UUID()
    let foreign = UUID()
    var groupA = Segment(id: first, track: .system, start: 0, end: 1,
                         language: "zh", rawText: "A", text: "A",
                         speakerID: "sys-1", speakerName: "甲", speakerLocked: true)
    groupA.id = first
    let groupB = Segment(id: second, track: .system, start: 1, end: 2,
                         language: "zh", rawText: "B", text: "B",
                         speakerID: "sys-1", speakerName: "甲", speakerLocked: false)
    let summary = SpeakerSummary(
        id: "sys-1", speakerID: "sys-1", track: .system, displayName: "甲",
        role: nil, segmentCount: 2, firstSegmentID: first,
        hasVoiceprint: false, isEnrolledProfile: false)
    let groupIDs = VoiceprintEditPolicy.explicitGroupIDs(
        for: summary, in: [groupA, groupB])
    checkEqual(groupIDs, Set([first, second]),
               "speaker edit: explicit group includes locked members")

    let unknownSegment = Segment(id: foreign, track: .system, start: 2, end: 3,
                                 language: "zh", rawText: "未知", text: "未知")
    let unknown = SpeakerSummary(
        id: "__track_system", speakerID: nil, track: .system, displayName: "系统",
        role: nil, segmentCount: 1, firstSegmentID: foreign,
        hasVoiceprint: false, isEnrolledProfile: false)
    checkEqual(
        VoiceprintEditPolicy.explicitGroupIDs(for: unknown, in: [groupA, groupB, unknownSegment]),
        Set([foreign]),
        "speaker edit: unknown group remains conservative")
    check(
        VoiceprintEditPolicy.explicitGroupIDs(
            for: summary,
            in: [Segment(id: foreign, track: .system, start: 0, end: 1,
                         language: "zh", rawText: "foreign", text: "foreign")]
        ).isEmpty,
        "speaker edit: first segment validates recording ownership")

    let edits = VoiceprintEditPolicy.edits(
        for: Set([first, second]), in: [groupA, groupB],
        id: "person-1", name: "乙", role: "主持", locked: true)
    checkEqual(edits.count, 2, "speaker edit: captures complete identity transition")
    var changed = groupA
    changed.speakerID = "person-1"
    changed.speakerName = "乙"
    changed.speakerRole = "主持"
    changed.speakerLocked = true
    let undo = VoiceprintEditPolicy.undoEdits(for: [changed, groupB], history: edits)
    checkEqual(undo.count, 1, "speaker edit: conflicting segment is not undone")
    checkEqual(undo.first?.segmentID, first, "speaker edit: matching segment is undone")

    var translated = Segment(id: foreign, track: .mic, start: 3, end: 4,
                             language: "zh", rawText: "原文", text: "修改后",
                             translation: "译文", translationError: nil,
                             speakerID: "mic-1", speakerName: "甲", speakerLocked: false)
    let textEdit = VoiceprintEditPolicy.edits(
        for: [foreign], in: [translated], id: "person-2", name: "丙", role: nil, locked: true)
    if let applied = VoiceprintEditPolicy.applying(textEdit, to: [translated])?.first {
        checkEqual(applied.text, "修改后", "speaker edit: applying preserves edited text")
        checkEqual(applied.translation, "译文", "speaker edit: applying preserves translation")
        checkEqual(applied.speakerID, "person-2", "speaker edit: applying changes identity")
        translated = applied
    } else {
        check(false, "speaker edit: applying returns a complete transition")
    }
    var conflicted = translated
    conflicted.speakerName = "后续修改"
    check(VoiceprintEditPolicy.applying(textEdit, to: [conflicted]) == nil,
          "speaker edit: applying rejects identity conflict")
}

func runSpeakerDecisionTests() {
    let enrolled = SpeakerProfile(id: "enrolled", name: "Enrolled", role: "",
                                  relationship: "", notes: "", centroid: [1, 0, 0], sampleCount: 1)
    let invalid = VoiceprintPolicy.explainProfileMatch(
        embedding: [Float.nan, 0, 0], profiles: [enrolled])
    checkEqual(invalid.rejectionReason, .invalidEmbedding,
               "speaker decision: invalid vector rejection reason")
    check(invalid.isAnomalousVector && invalid.validDimension == 0,
          "speaker decision: invalid vector exposes anomaly and dimension")

    let noProfiles = VoiceprintPolicy.explainProfileMatch(
        embedding: [1, 0, 0], profiles: [])
    checkEqual(noProfiles.rejectionReason, .noUsableProfiles,
               "speaker decision: empty profiles rejection reason")
    checkEqual(noProfiles.validDimension, 3,
               "speaker decision: valid dimension is retained without profiles")

    let below = VoiceprintPolicy.explainProfileMatch(
        embedding: [0, 1, 0], profiles: [enrolled])
    checkEqual(below.rejectionReason, .belowThreshold,
               "speaker decision: below threshold rejection reason")
    checkEqual(below.top1Profile?.id, "enrolled",
               "speaker decision: below threshold still reports top1")

    let nearProfile = SpeakerProfile(id: "near", name: "Near", role: "",
                                     relationship: "", notes: "", centroid: [0.998, 0.063, 0], sampleCount: 1)
    let ambiguous = VoiceprintPolicy.explainProfileMatch(
        embedding: [1, 0, 0], profiles: [enrolled, nearProfile])
    checkEqual(ambiguous.rejectionReason, .ambiguousMargin,
               "speaker decision: ambiguous margin rejection reason")
    check(ambiguous.top1Profile != nil && ambiguous.top2Profile != nil && ambiguous.margin != nil,
          "speaker decision: ambiguous result exposes top1 top2 and margin")

    let tracker = SessionSpeakerTracker()
    var speakerA = Segment(track: .system, start: 0, end: 2, language: "zh",
                           rawText: "A", text: "A", tempEmbedding: [1, 0, 0])
    var speakerB = Segment(track: .system, start: 2, end: 4, language: "zh",
                           rawText: "B", text: "B", tempEmbedding: [0, 1, 0])
    var speakerC = Segment(track: .system, start: 4, end: 6, language: "zh",
                           rawText: "C", text: "C", tempEmbedding: [0, 0, 1])
    tracker.resolve(segment: &speakerA, profiles: [], isChinese: true)
    tracker.resolve(segment: &speakerB, profiles: [], isChinese: true)
    tracker.resolve(segment: &speakerC, profiles: [], isChinese: true)
    checkEqual(speakerA.speakerID, "sys-1", "speaker decision: first speaker creates sys-1")
    checkEqual(speakerB.speakerID, "sys-2", "speaker decision: second speaker creates sys-2")
    checkEqual(speakerC.speakerID, "sys-3", "speaker decision: low-score third speaker creates sys-3")

    var switchBack = Segment(track: .system, start: 6, end: 8, language: "zh",
                             rawText: "A again", text: "A again", tempEmbedding: [1, 0, 0])
    tracker.resolve(segment: &switchBack, profiles: [], isChinese: true)
    checkEqual(switchBack.speakerID, "sys-1", "speaker decision: A-B-A switches back")

    let shortTracker = SessionSpeakerTracker()
    var shortBase = Segment(track: .system, start: 0, end: 2, language: "zh",
                            rawText: "base", text: "base", tempEmbedding: [1, 0, 0])
    var shortWeak = Segment(track: .system, start: 2, end: 2.8, language: "zh",
                            rawText: "嗯", text: "嗯", tempEmbedding: [0.5, 0.866, 0])
    shortTracker.resolve(segment: &shortBase, profiles: [], isChinese: true)
    shortTracker.resolve(segment: &shortWeak, profiles: [], isChinese: true)
    checkEqual(shortWeak.speakerID, "sys-1", "speaker decision: short weak utterance attaches")

    let micTracker = SessionSpeakerTracker()
    var micA = Segment(track: .mic, start: 0, end: 2, language: "zh",
                       rawText: "A", text: "A", tempEmbedding: [1, 0, 0])
    var micB = Segment(track: .mic, start: 2, end: 4, language: "zh",
                       rawText: "B", text: "B", tempEmbedding: [0, 1, 0])
    var micTie = Segment(track: .mic, start: 4, end: 6, language: "zh",
                         rawText: "tie", text: "tie", tempEmbedding: [0.707, 0.707, 0])
    micTracker.resolve(segment: &micA, profiles: [], isChinese: true)
    micTracker.resolve(segment: &micB, profiles: [], isChinese: true)
    micTracker.resolve(segment: &micTie, profiles: [], isChinese: true)
    checkEqual(micTie.speakerID, "mic-1", "speaker decision: mic preserves compatible behavior")

    let ambiguousTracker = SessionSpeakerTracker()
    var first = Segment(track: .system, start: 0, end: 2, language: "zh",
                        rawText: "first", text: "first", tempEmbedding: [1, 0, 0])
    var second = Segment(track: .system, start: 2, end: 4, language: "zh",
                         rawText: "second", text: "second", tempEmbedding: [0, 1, 0])
    ambiguousTracker.resolve(segment: &first, profiles: [], isChinese: true)
    ambiguousTracker.resolve(segment: &second, profiles: [], isChinese: true)
    var lockedBoundary = Segment(track: .system, start: 4, end: 4.1, language: "zh",
                                 rawText: "locked", text: "locked", speakerLocked: true)
    ambiguousTracker.resolve(segment: &lockedBoundary, profiles: [], isChinese: true)
    var rejected = Segment(track: .system, start: 4.1, end: 6.1, language: "zh",
                           rawText: "ambiguous", text: "ambiguous", tempEmbedding: [0.707, 0.707, 0])
    ambiguousTracker.resolve(segment: &rejected, profiles: [], isChinese: true)
    checkEqual(rejected.speakerID, nil,
               "speaker decision: system double candidate is rejected")

    let continuityTracker = SessionSpeakerTracker()
    var continuityA = Segment(track: .system, start: 0, end: 2, language: "zh",
                              rawText: "A", text: "A", tempEmbedding: [1, 0, 0])
    var continuityB = Segment(track: .system, start: 2, end: 4, language: "zh",
                              rawText: "B", text: "B", tempEmbedding: [0, 1, 0])
    continuityTracker.resolve(segment: &continuityA, profiles: [], isChinese: true)
    continuityTracker.resolve(segment: &continuityB, profiles: [], isChinese: true)
    var consumed = Segment(track: .system, start: 4, end: 6, language: "zh",
                           rawText: "turn", text: "turn", tempEmbedding: [0.707, 0.707, 0])
    continuityTracker.resolve(segment: &consumed, profiles: [], isChinese: true)
    checkEqual(consumed.speakerID, "sys-2",
               "speaker decision: continuity disambiguates once")
    var notRefilled = Segment(track: .system, start: 6, end: 8, language: "zh",
                              rawText: "turn again", text: "turn again", tempEmbedding: [0.707, 0.707, 0])
    continuityTracker.resolve(segment: &notRefilled, profiles: [], isChinese: true)
    checkEqual(notRefilled.speakerID, nil,
               "speaker decision: continuity cannot be reused")

    let timeoutTracker = SessionSpeakerTracker()
    var timeoutA = Segment(track: .system, start: 0, end: 2, language: "zh",
                           rawText: "A", text: "A", tempEmbedding: [1, 0, 0])
    var timeoutB = Segment(track: .system, start: 2, end: 4, language: "zh",
                           rawText: "B", text: "B", tempEmbedding: [0, 1, 0])
    timeoutTracker.resolve(segment: &timeoutA, profiles: [], isChinese: true)
    timeoutTracker.resolve(segment: &timeoutB, profiles: [], isChinese: true)
    var timedOut = Segment(track: .system, start: 7, end: 9, language: "zh",
                           rawText: "late", text: "late", tempEmbedding: [0.707, 0.707, 0])
    timeoutTracker.resolve(segment: &timedOut, profiles: [], isChinese: true)
    checkEqual(timedOut.speakerID, nil,
               "speaker decision: continuity expires after 2.5 seconds")

    timeoutTracker.reset()
    var afterReset = Segment(track: .system, start: 9, end: 11, language: "zh",
                             rawText: "reset", text: "reset", tempEmbedding: [0.707, 0.707, 0])
    timeoutTracker.resolve(segment: &afterReset, profiles: [], isChinese: true)
    checkEqual(afterReset.speakerID, "sys-1",
               "speaker decision: reset clears clusters and continuity")
}

do {
    let names = ["mic-part2.m4a", "mic-part10.m4a", "mic-part.m4a", "mic-part+2.m4a", "mic-part2-ckpt-merged.m4a"]
    checkEqual(names.filter(RecordingStore.isMicPartFilename), ["mic-part2.m4a", "mic-part10.m4a"],
               "recovery: only numbered mic files are merge inputs")
    checkEqual(FileRecordingRecoveryService.checkpointCommitTarget(for: ".mic-part2.m4a.checkpoints.json"),
               "mic-part2.m4a", "recovery: mic part checkpoint journal identifies its exact target")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = RecordingStore(rootURL: root, legacyRootURL: root.appendingPathComponent("legacy"))
    defer { try? FileManager.default.removeItem(at: root) }
    let recovered = try store.create(kind: .memo, title: "Same title").recording
    let failed = try store.create(kind: .memo, title: "Same title")
    try store.updateManifest(in: failed.directory, lifecycle: .recoverable, failureMessage: "Checkpoint failed")
    final class RecoveryReportBox: @unchecked Sendable {
        var report = RecordingRecoveryReport(results: [])
    }
    let reportBox = RecoveryReportBox()
    let recoveredID = recovered.id
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let asyncStore = RecordingStore(rootURL: root, legacyRootURL: root.appendingPathComponent("legacy"))
        let service = FileRecordingRecoveryService(repository: asyncStore)
        reportBox.report = await service.recoverAll { _ in [recoveredID] }
        done.signal()
    }
    done.wait()
    let report = reportBox.report
    checkEqual(report.results.first { $0.recordingID == recovered.id }?.outcome,
               .recovered, "recovery: successful ID is reported as recovered")
    checkEqual(report.results.first { $0.recordingID == failed.recording.id }?.outcome,
               .recoverable("Checkpoint failed"), "recovery: same-title failure keeps its own outcome and cause")
    checkEqual(report.recoveredTitles, [recovered.title], "recovery: public report preserves the display title")
} catch {
    check(false, "recovery: could not create same-title test fixtures: \(error)")
}

runTranscriptEvidenceTests()
runSpeakerEditTests()
runSpeakerMergeSuggestionTests()
runSpeakerTimelineTests()
runSpeakerDecisionTests()
runVoiceprintSamplesTests()
runReclusterTests()
runTranscriptPerformanceTests()
runBackupSafetyTests()

if failures.isEmpty {
    print("All \(checks) core checks passed.")
} else {
    print("\(failures.count)/\(checks) core checks FAILED: \(failures.joined(separator: "; "))")
    exit(1)
}
