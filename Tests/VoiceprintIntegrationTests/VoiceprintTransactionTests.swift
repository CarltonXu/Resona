import Darwin
import Foundation

private enum TransactionTestFailure: Error {
    case injected
    case assertion(String)
}

private let crashRootKey = "RESONA_VOICEPRINT_TRANSACTION_CRASH_ROOT"
private let crashNonceKey = "RESONA_VOICEPRINT_TRANSACTION_CRASH_NONCE"
private let crashMarkerName = ".voiceprint-crash-fixture"
private let transactionSuitePrefix = "resona-voiceprint-integration-"
private let recoveryDirectoryName = "transaction-recovery"
private let transactionJournalName = ".voiceprint-transaction.json"

@MainActor
func runVoiceprintTransactionTests(root: URL) throws {
    let environment = ProcessInfo.processInfo.environment
    if environment[crashRootKey] != nil || environment[crashNonceKey] != nil {
        guard let path = environment[crashRootKey],
              let nonce = environment[crashNonceKey].flatMap(UUID.init(uuidString:)) else {
            throw TransactionTestFailure.assertion("missing crash fixture path or nonce")
        }
        let crashRoot = try checkedCrashFixture(path)
        let childSuite = try checkedTransactionSuite(root.path)
        guard childSuite.path != crashRoot.deletingLastPathComponent().path else {
            throw TransactionTestFailure.assertion("crash fixture cannot be inside the child's own suite")
        }
        try consumeCrashMarker(at: crashRoot, nonce: nonce)
        try FileManager.default.removeItem(at: root)
        let store = VoiceprintStore(baseRoot: crashRoot)
        let recordings = transactionRecordings(crashRoot)
        let recording = try requireTransactionValue(recordings.list().first, "crash fixture recording")
        let directory = recordings.directory(for: recording)
        try VoiceprintTransaction.perform(store: store, directories: [directory]) {
            try store.restoreProfiles([])
            try recordings.saveSegmentsOnly([], in: directory)
            kill(getpid(), SIGKILL)
            throw TransactionTestFailure.assertion("SIGKILL did not stop the child")
        }
        throw TransactionTestFailure.assertion("crash fixture unexpectedly returned")
    }

    try checkTransactionRecovery(root.appendingPathComponent(recoveryDirectoryName))
    try checkTransactionLibrary(root.appendingPathComponent("transaction-library"))
}

private func checkedTransactionSuite(_ path: String) throws -> URL {
    let length = Int(confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0))
    var buffer = [CChar](repeating: 0, count: length)
    guard length > 0, confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) == length else {
        throw TransactionTestFailure.assertion("cannot locate the system temporary directory")
    }
    let temporary = URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
    let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
    let suffix = String(name.dropFirst(transactionSuitePrefix.count))
    let suite = temporary.appendingPathComponent(name, isDirectory: true)
    guard name.hasPrefix(transactionSuitePrefix), UUID(uuidString: suffix)?.uuidString == suffix,
          suite.path == path, isOwnedTestDirectory(suite) else {
        throw TransactionTestFailure.assertion("path is not a voiceprint integration temporary suite")
    }
    return suite
}

private func checkedCrashFixture(_ path: String) throws -> URL {
    let supplied = URL(fileURLWithPath: path, isDirectory: true)
    let suite = try checkedTransactionSuite(supplied.deletingLastPathComponent().path)
    let fixture = suite.appendingPathComponent(recoveryDirectoryName, isDirectory: true)
    guard path == fixture.path, isOwnedTestDirectory(fixture) else {
        throw TransactionTestFailure.assertion("path is not the transaction recovery fixture")
    }
    return fixture
}

private func isOwnedTestDirectory(_ url: URL) -> Bool {
    var entry = stat()
    return lstat(url.path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFDIR && entry.st_uid == geteuid()
}

private func crashMarkerData(at fixture: URL, nonce: UUID, parent: pid_t) -> Data {
    Data("\(parent)\n\(nonce.uuidString)\n\(fixture.path)\n".utf8)
}

private func createCrashMarker(at fixture: URL, nonce: UUID) throws {
    let markerURL = fixture.appendingPathComponent(crashMarkerName)
    let descriptor = open(markerURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw TransactionTestFailure.assertion("cannot create private crash fixture marker") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    guard fchmod(descriptor, 0o600) == 0 else { throw TransactionTestFailure.assertion("cannot restrict crash fixture marker") }
    try handle.write(contentsOf: crashMarkerData(at: fixture, nonce: nonce, parent: getpid()))
}

private func consumeCrashMarker(at fixture: URL, nonce: UUID) throws {
    let markerURL = fixture.appendingPathComponent(crashMarkerName)
    let descriptor = open(markerURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw TransactionTestFailure.assertion("missing safe crash fixture marker") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    let expected = crashMarkerData(at: fixture, nonce: nonce, parent: getppid())
    var entry = stat()
    guard fstat(descriptor, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG,
          entry.st_uid == geteuid(), entry.st_nlink == 1, entry.st_mode & 0o777 == 0o600,
          entry.st_size == expected.count, try handle.read(upToCount: expected.count) == expected,
          unlink(markerURL.path) == 0 else {
        throw TransactionTestFailure.assertion("invalid crash fixture marker")
    }
}

private func runCrashChild(at fixture: URL, nonce: UUID, expectRejection: Bool = false) throws -> Process {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.environment = ProcessInfo.processInfo.environment.merging([
        crashRootKey: fixture.path, crashNonceKey: nonce.uuidString
    ]) { _, value in value }
    if expectRejection { child.standardError = FileHandle.nullDevice }
    try child.run()
    child.waitUntilExit()
    return child
}

@MainActor
private func checkTransactionRecovery(_ root: URL) throws {
    let files = FileManager.default
    let store = VoiceprintStore(baseRoot: root)
    let recordings = transactionRecordings(root)
    let fixture = try recordings.create(kind: .meeting)
    let archive = store.archiveURL
    let segments = fixture.directory.appendingPathComponent("segments.json")
    let manifest = fixture.directory.appendingPathComponent("manifest.json")
    let unrelated = fixture.directory.appendingPathComponent("keep.txt")
    let journal = root.appendingPathComponent(transactionJournalName)
    let marker = Data("untouched".utf8)
    try marker.write(to: unrelated)

    try files.removeItem(at: segments)
    try files.removeItem(at: manifest)
    var permissions: NSNumber?
    do {
        try VoiceprintTransaction.perform(store: store, directories: [fixture.directory]) {
            permissions = try files.attributesOfItem(atPath: journal.path)[.posixPermissions] as? NSNumber
            _ = try transactionProfile(store, "First", [1, 0])
            try Data("[]".utf8).write(to: segments)
            try Data("created by failed operation".utf8).write(to: manifest)
            throw TransactionTestFailure.injected
        }
        throw TransactionTestFailure.assertion("failed transaction returned successfully")
    } catch TransactionTestFailure.injected {}
    try transactionCheck(store.profiles.isEmpty && store.lastPersistenceError == nil &&
                         !files.fileExists(atPath: archive.path) && !files.fileExists(atPath: segments.path) &&
                         !files.fileExists(atPath: manifest.path) && !files.fileExists(atPath: journal.path),
                         "rollback restores absent files and memory, then removes the journal")
    try transactionCheck(permissions?.intValue == 0o600, "journal is only readable/writable by its owner")
    let profile = try VoiceprintTransaction.perform(store: store, directories: [fixture.directory]) {
        try transactionProfile(store, "Source", [1, 0])
    }
    try transactionCheck(store.profiles == [profile] && !files.fileExists(atPath: journal.path),
                         "the same store can immediately retry and commit after rollback")
    let originalSegment = transactionSegment(profile)
    try recordings.createManifest(for: fixture.recording, lifecycle: .creating)
    try recordings.saveSegmentsOnly([originalSegment], in: fixture.directory)
    let originalArchive = try Data(contentsOf: archive)
    let originalSegments = try Data(contentsOf: segments)
    let originalManifest = try Data(contentsOf: manifest)

    let crashFixture = try checkedCrashFixture(root.path)
    let nonce = UUID()
    let crashMarker = crashFixture.appendingPathComponent(crashMarkerName)
    try createCrashMarker(at: crashFixture, nonce: nonce)
    let wrongPath = try runCrashChild(at: fixture.directory, nonce: nonce, expectRejection: true)
    let wrongNonce = try runCrashChild(at: crashFixture, nonce: UUID(), expectRejection: true)
    try transactionCheck(wrongPath.terminationReason == .exit && wrongPath.terminationStatus == 1 &&
                         wrongNonce.terminationReason == .exit && wrongNonce.terminationStatus == 1 &&
                         files.fileExists(atPath: crashMarker.path) && !files.fileExists(atPath: journal.path),
                         "an invalid path or nonce cannot trigger the crash fixture")
    try transactionCheck(try Data(contentsOf: archive) == originalArchive && Data(contentsOf: segments) == originalSegments,
                         "rejected crash children leave the fixture untouched")
    let child = try runCrashChild(at: crashFixture, nonce: nonce)
    try transactionCheck(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL &&
                         files.fileExists(atPath: journal.path) && !files.fileExists(atPath: crashMarker.path),
                         "authorized crash consumes its marker and leaves the journal")
    let replay = try runCrashChild(at: crashFixture, nonce: nonce, expectRejection: true)
    try transactionCheck(replay.terminationReason == .exit && replay.terminationStatus == 1 &&
                         files.fileExists(atPath: journal.path), "the same marker cannot authorize a second child")
    try transactionCheck(try Data(contentsOf: archive) != originalArchive && Data(contentsOf: segments) != originalSegments,
                         "interrupted writes really reached disk")
    let validJournal = try Data(contentsOf: journal)
    var incompleteJournal = try requireTransactionValue(JSONSerialization.jsonObject(with: validJournal) as? [String: Any], "journal object")
    incompleteJournal.removeValue(forKey: "archive")
    try JSONSerialization.data(withJSONObject: incompleteJournal).write(to: journal)
    try expectTransactionFailure("an incomplete journal is not an absent-file snapshot") {
        try VoiceprintTransaction.recover(archiveURL: archive)
    }
    try transactionCheck(try files.fileExists(atPath: archive.path) && Data(contentsOf: segments) != originalSegments,
                         "an incomplete journal does not touch transaction files")
    try validJournal.write(to: journal)
    let reloaded = VoiceprintStore(baseRoot: root)
    try transactionCheck(reloaded.profiles == [profile] && !files.fileExists(atPath: journal.path),
                         "store startup recovers before loading profiles")
    try transactionCheck(try Data(contentsOf: archive) == originalArchive && Data(contentsOf: segments) == originalSegments &&
                         Data(contentsOf: manifest) == originalManifest && Data(contentsOf: unrelated) == marker,
                         "recovery restores original bytes and leaves unrelated files alone")

    try expectTransactionFailure("rollback refuses to follow a substituted segment symlink") {
        try VoiceprintTransaction.perform(store: reloaded, directories: [fixture.directory]) {
            try reloaded.restoreProfiles([])
            try files.removeItem(at: segments)
            try files.createSymbolicLink(at: segments, withDestinationURL: unrelated)
            throw TransactionTestFailure.injected
        }
    }
    try expectTransactionFailure("startup refuses the same symlink") {
        try VoiceprintTransaction.recover(archiveURL: archive)
    }
    try transactionCheck(try Data(contentsOf: unrelated) == marker && files.fileExists(atPath: journal.path),
                         "unsafe recovery preserves both link target and journal")
    let pending = try Data(contentsOf: journal)
    var entered = false
    try expectTransactionFailure("pending journal blocks another transaction") {
        try VoiceprintTransaction.perform(store: reloaded, directories: []) { entered = true }
    }
    try transactionCheck(try !entered && Data(contentsOf: journal) == pending, "pending journal is not replaced")
    try files.removeItem(at: segments)
    try VoiceprintTransaction.recover(archiveURL: archive)
    try reloaded.refreshAfterRecovery()
    try transactionCheck(try Data(contentsOf: segments) == originalSegments && reloaded.profiles == [profile],
                         "recovery can retry after the path is repaired")

    let originalData = try Data(contentsOf: archive)
    let broken = Data("{broken".utf8)
    try broken.write(to: archive)
    try expectTransactionFailure("corrupt archive fails preflight") {
        try VoiceprintTransaction.perform(store: reloaded, directories: [fixture.directory]) { entered = true }
    }
    try transactionCheck(try !entered && Data(contentsOf: archive) == broken, "corrupt archive is not overwritten")
    try originalData.write(to: archive)

    let linkedDirectory = recordings.rootURL.appendingPathComponent("linked")
    try files.createSymbolicLink(at: linkedDirectory, withDestinationURL: fixture.directory)
    try expectTransactionFailure("symlink recording directory fails preflight") {
        try VoiceprintTransaction.perform(store: reloaded, directories: [linkedDirectory]) { entered = true }
    }
    try transactionCheck(!entered && !files.fileExists(atPath: journal.path), "invalid paths never publish a journal")
}

@MainActor
private func checkTransactionLibrary(_ root: URL) throws {
    let files = FileManager.default
    let store = VoiceprintStore(baseRoot: root)
    let recordings = transactionRecordings(root)
    let current = try recordings.create(kind: .meeting)
    let legacyDirectory = DataStoragePaths.legacyMeetingsURL(root: root).appendingPathComponent(current.recording.directoryName)
    try files.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
    var legacy = current.recording
    legacy.id = "legacy-id"
    try RecordingStore.encoder().encode(legacy).write(to: legacyDirectory.appendingPathComponent("meeting.json"))

    let source = try transactionProfile(store, "Source", [1, 0])
    let target = try transactionProfile(store, "Target", [0, 1])
    let spare = try transactionProfile(store, "Spare", [1, 1])
    let sourceSegment = transactionSegment(source)
    let spareSegment = transactionSegment(spare)
    var targetSegment = transactionSegment(target)
    targetSegment.speakerRole = "Previous label"
    try recordings.saveSegmentsOnly([sourceSegment, spareSegment], in: current.directory)
    try recordings.saveSegmentsOnly([sourceSegment, targetSegment], in: legacyDirectory)
    let legacySegments = legacyDirectory.appendingPathComponent("segments.json")
    let originalLegacyBytes = try Data(contentsOf: legacySegments)
    let originalArchive = try Data(contentsOf: store.archiveURL)
    let broken = Data("not JSON".utf8)
    try broken.write(to: legacySegments)
    try expectTransactionFailure("strict legacy loading refuses corrupt segments") {
        _ = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings,
                                                        change: .delete(id: source.id))
    }
    try transactionCheck(try Data(contentsOf: legacySegments) == broken && Data(contentsOf: store.archiveURL) == originalArchive,
                         "library preflight leaves corrupt transcript and original archive intact")
    try originalLegacyBytes.write(to: legacySegments)

    let result = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings,
                                                              change: .merge(sourceID: source.id, targetID: target.id))
    let undo = try requireTransactionValue(result.undo, "merge returns a token")
    try transactionCheck(Set(result.changed.map(\.recording.id)) == Set([current.recording.id, legacy.id]) &&
                         recordings.loadSegments(in: legacyDirectory).allSatisfy { $0.speakerID == target.id && $0.speakerLocked },
                         "merge hits current and legacy folders even when their names collide")
    try transactionCheck(!files.fileExists(atPath: legacyDirectory.appendingPathComponent("recording.json").path) &&
                         !files.fileExists(atPath: root.appendingPathComponent(transactionJournalName).path),
                         "merge preserves legacy metadata and commits the journal")

    let otherRoot = root.appendingPathComponent("another-library")
    let otherStore = VoiceprintStore(baseRoot: otherRoot)
    try otherStore.restoreProfiles(store.profiles)
    try expectTransactionFailure("undo cannot cross libraries") {
        _ = try VoiceprintTransaction.applyLibraryChange(store: otherStore, recordings: transactionRecordings(otherRoot), change: .undo(undo))
    }

    var latest = recordings.loadSegments(in: current.directory)
    let editedIndex = try requireTransactionValue(latest.firstIndex(where: { $0.id == sourceSegment.id }), "merged source segment")
    latest[editedIndex].text = "follow-up transcript edit"
    latest[editedIndex].translation = "follow-up translation"
    var newer = transactionSegment(target)
    newer.start = 5
    latest.append(newer)
    try recordings.saveSegmentsOnly(latest, in: current.directory)
    _ = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings,
                                                    change: .update(id: spare.id, name: "Renamed", role: "Editor", relationship: "", notes: ""))

    var conflicted = latest
    conflicted[editedIndex].speakerLocked = false
    try recordings.saveSegmentsOnly(conflicted, in: current.directory)
    try expectTransactionFailure("undo detects an intervening speaker lock change") {
        _ = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings, change: .undo(undo))
    }
    try transactionCheck(!store.profiles.contains(source), "conflicting undo makes no profile changes")
    latest = recordings.loadSegments(in: current.directory)
    let restoreIndex = try requireTransactionValue(latest.firstIndex(where: { $0.id == sourceSegment.id }), "conflicted source segment")
    latest[restoreIndex].speakerLocked = true
    try recordings.saveSegmentsOnly(latest, in: current.directory)
    let currentSegments = current.directory.appendingPathComponent("segments.json")
    var rows = try requireTransactionValue(JSONSerialization.jsonObject(with: Data(contentsOf: currentSegments)) as? [[String: Any]], "transcript rows")
    rows[restoreIndex]["futureField"] = "preserve me"
    try JSONSerialization.data(withJSONObject: rows).write(to: currentSegments)

    let undone = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings, change: .undo(undo))
    let after = recordings.loadSegments(in: current.directory)
    let restored = try requireTransactionValue(after.first(where: { $0.id == sourceSegment.id }), "restored source segment")
    let afterRows = try requireTransactionValue(JSONSerialization.jsonObject(with: Data(contentsOf: currentSegments)) as? [[String: Any]], "restored transcript rows")
    try transactionCheck(undone.undo == nil && undone.changed.count == 2 && restored.speakerID == source.id &&
                         restored.text == "follow-up transcript edit" && restored.translation == "follow-up translation" &&
                         afterRows[restoreIndex]["futureField"] as? String == "preserve me" && after.contains(newer),
                         "undo preserves newer transcript content, untouched fields and segments")
    try transactionCheck(store.profiles.contains(source) && store.profiles.contains(target) &&
                         store.profiles.contains { $0.id == spare.id && $0.name == "Renamed" } &&
                         recordings.loadSegments(in: legacyDirectory).contains(targetSegment), "undo restores only the merged identities")
    try expectTransactionFailure("consumed merge cannot be reused") {
        _ = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings, change: .undo(undo))
    }

    let oldMerge = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings,
                                                                change: .merge(sourceID: source.id, targetID: target.id))
    let newMerge = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings,
                                                                change: .merge(sourceID: spare.id, targetID: target.id))
    let oldUndo = try requireTransactionValue(oldMerge.undo, "older merge token")
    let newUndo = try requireTransactionValue(newMerge.undo, "newer merge token")
    _ = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings, change: .undo(newUndo))
    try expectTransactionFailure("undoing the last merge does not revive an older token") {
        _ = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings, change: .undo(oldUndo))
    }

    let deleted = try VoiceprintTransaction.applyLibraryChange(store: store, recordings: recordings, change: .delete(id: target.id))
    let labels = deleted.changed.flatMap(\.segments).filter { $0.id == sourceSegment.id }
    try transactionCheck(labels.count == 2 && labels.allSatisfy {
        $0.speakerID == nil && $0.speakerName == target.name && $0.speakerRole == target.role && $0.speakerLocked
    }, "delete removes links without clearing labels or locks")

    let reopened = VoiceprintStore(baseRoot: root)
    try transactionCheck(reopened.lastPersistenceError == nil && !reopened.profiles.contains { $0.id == target.id },
                         "deleted profile is gone after reopening the store")
    for (url, expectedIDs) in [(currentSegments, Set([sourceSegment.id, newer.id])),
                               (legacySegments, Set([sourceSegment.id, targetSegment.id]))] {
        let persisted = try RecordingStore.decoder().decode([Segment].self, from: Data(contentsOf: url))
        let unlinked = persisted.filter { expectedIDs.contains($0.id) }
        try transactionCheck(!persisted.contains { $0.speakerID == target.id } && Set(unlinked.map(\.id)) == expectedIDs &&
                             unlinked.allSatisfy {
                                 $0.speakerID == nil && $0.speakerName == target.name &&
                                 $0.speakerRole == target.role && $0.speakerLocked
                             }, "persisted \(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent) segments retain labels and locks without deleted IDs")
    }
}

private func transactionRecordings(_ root: URL) -> RecordingStore {
    RecordingStore(rootURL: DataStoragePaths.recordingsURL(root: root), legacyRootURL: DataStoragePaths.legacyMeetingsURL(root: root))
}

@MainActor
private func transactionProfile(_ store: VoiceprintStore, _ name: String, _ embedding: [Float]) throws -> SpeakerProfile {
    try requireTransactionValue(store.upsertProfile(name: name, role: "Host", relationship: "", embeddings: [embedding]), "create \(name)")
}

private func transactionSegment(_ profile: SpeakerProfile) -> Segment {
    Segment(track: .system, start: 0, end: 1, language: "en", rawText: "original", text: "original",
            speakerID: profile.id, speakerName: profile.name, speakerRole: profile.role, speakerLocked: true)
}

private func requireTransactionValue<Value>(_ value: Value?, _ message: String) throws -> Value {
    guard let value else { throw TransactionTestFailure.assertion(message) }
    return value
}

private func transactionCheck(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw TransactionTestFailure.assertion(message) }
}

private func expectTransactionFailure(_ message: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw TransactionTestFailure.assertion(message)
}
