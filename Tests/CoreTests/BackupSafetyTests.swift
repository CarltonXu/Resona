import Darwin
import Foundation

func runBackupSafetyTests() {
    let fm = FileManager.default
    let sandbox = fm.temporaryDirectory.appendingPathComponent("resona-backup-tests-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: sandbox) }

    func mkdir(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func put(_ value: String, at url: URL) throws {
        try mkdir(url.deletingLastPathComponent())
        try Data(value.utf8).write(to: url)
    }

    func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    func expectFailure(_ name: String, _ operation: () throws -> Void) {
        do {
            try operation()
            check(false, name)
        } catch {
            check(true, name)
        }
    }

    func zip(_ paths: [String], in directory: URL, to archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-qry", archive.path] + paths
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func profile(_ id: String, _ name: String) -> SpeakerProfile {
        let date = Date(timeIntervalSinceReferenceDate: 12345)
        return SpeakerProfile(id: id, name: name, role: "", relationship: "", notes: "",
                              centroid: [1, 0], sampleCount: 1, createdAt: date, updatedAt: date)
    }

    func noTransferWorkspace(in directory: URL) -> Bool {
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return false }
        return !names.contains { $0.hasPrefix(".resona-transfer-") || $0.hasPrefix(".resona-backup-") }
    }

    do {
        let source = sandbox.appendingPathComponent("Source")
        let target = sandbox.appendingPathComponent("Target")
        let archive = sandbox.appendingPathComponent("backup.resona")
        let legacy = source.appendingPathComponent("meetings/旧会议")
        let note = Recording(id: "legacy", kind: .meeting, title: "Legacy", startedAt: Date(),
                             endedAt: Date(), directoryName: "旧会议")
        try mkdir(legacy)
        try RecordingStore.encoder().encode(note).write(to: legacy.appendingPathComponent("meeting.json"))
        try put("legacy audio", at: legacy.appendingPathComponent("mic.wav"))
        try put("incoming", at: source.appendingPathComponent("recordings/same/recording.md"))
        try put("incoming shadow", at: source.appendingPathComponent("recordings/shadow/recording.md"))
        try put("keep", at: target.appendingPathComponent("recordings/same/recording.md"))
        try put("keep legacy", at: target.appendingPathComponent("meetings/shadow/meeting.md"))
        try put("new template", at: source.appendingPathComponent("templates/template.txt"))
        try put("wrong\tright\nnew\tword\nnew\tword\n", at: DataStoragePaths.userGlossaryURL(root: source))
        try put("wrong\tright", at: DataStoragePaths.userGlossaryURL(root: target))
        try put("local history", at: target.appendingPathComponent("pet-chat-history.json"))
        try put("incoming history", at: source.appendingPathComponent("pet-chat-history.json"))
        let existing = profile("same", "Local")
        let added = profile("added", "Incoming")
        let incomingProfiles = [profile("same", "Incoming duplicate"), added]
        try JSONEncoder().encode(incomingProfiles).write(to: DataStoragePaths.voiceprintsURL(root: source))
        try JSONEncoder().encode([existing]).write(to: DataStoragePaths.voiceprintsURL(root: target))
        try put("older backup", at: archive)

        try DataStoragePaths.exportBackupArchive(from: source, to: archive)
        let count = try DataStoragePaths.importBackupArchive(from: archive, to: target)
        checkEqual(count, 4, "backup: real ZIP counts legacy meeting, template, voiceprint and glossary additions")
        let store = RecordingStore(rootURL: DataStoragePaths.recordingsURL(root: target),
                                   legacyRootURL: DataStoragePaths.legacyMeetingsURL(root: target))
        checkEqual(store.list().map(\.id), [note.id], "backup: restored legacy meeting loads in place")
        checkEqual(read(target.appendingPathComponent("meetings/旧会议/mic.wav")), "legacy audio", "backup: retains legacy WAV")
        checkEqual(read(target.appendingPathComponent("recordings/same/recording.md")), "keep", "backup: preserves existing recording as a unit")
        check(!fm.fileExists(atPath: target.appendingPathComponent("recordings/shadow").path), "backup: new recordings cannot shadow existing meetings")
        checkEqual(read(target.appendingPathComponent("pet-chat-history.json")), "local history", "backup: preserves unmerged singleton")
        checkEqual(read(DataStoragePaths.userGlossaryURL(root: target)), "wrong\tright\nnew\tword\n", "backup: unions glossary without duplicating incoming lines")
        let decoded = try JSONDecoder().decode([SpeakerProfile].self, from: Data(contentsOf: DataStoragePaths.voiceprintsURL(root: target)))
        checkEqual(decoded, [existing, added], "backup: merges and writes with VoiceprintStore's default date codec")
        let repeated = try DataStoragePaths.importBackupArchive(from: archive, to: target)
        checkEqual(repeated, 0, "backup: reimport is idempotent")
        check(noTransferWorkspace(in: target) && noTransferWorkspace(in: sandbox), "backup: cleans successful transfer and export workspaces")

        try RecordingStore.encoder().encode(incomingProfiles).write(to: DataStoragePaths.voiceprintsURL(root: source))
        let wrapped = sandbox.appendingPathComponent("wrapped.zip")
        try zip([source.lastPathComponent], in: sandbox, to: wrapped)
        let fresh = sandbox.appendingPathComponent("Fresh")
        _ = try DataStoragePaths.importBackupArchive(from: wrapped, to: fresh)
        let normalized = try JSONDecoder().decode([SpeakerProfile].self, from: Data(contentsOf: DataStoragePaths.voiceprintsURL(root: fresh)))
        checkEqual(normalized, incomingProfiles, "backup: wrapped ISO-8601 voiceprint backup becomes readable by VoiceprintStore")

        let broken = sandbox.appendingPathComponent("broken.zip")
        try put("not a zip", at: broken)
        let absentTarget = sandbox.appendingPathComponent("Absent/Nested")
        expectFailure("backup: corrupt archive fails before creating target") {
            _ = try DataStoragePaths.importBackupArchive(from: broken, to: absentTarget)
        }
        check(!fm.fileExists(atPath: absentTarget.path), "backup: failed archive did not create target")

        let symlink = source.appendingPathComponent("recordings/same/outside")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: target)
        let previousArchive = try Data(contentsOf: archive)
        expectFailure("backup: export rejects linked content") {
            try DataStoragePaths.exportBackupArchive(from: source, to: archive)
        }
        checkEqual(try Data(contentsOf: archive), previousArchive, "backup: rejected export keeps previous archive bytes")
        let linkedArchive = sandbox.appendingPathComponent("linked.zip")
        try zip(["recordings"], in: source, to: linkedArchive)
        expectFailure("backup: archive containing a symlink is rejected") {
            _ = try DataStoragePaths.importBackupArchive(from: linkedArchive, to: absentTarget)
        }
        try fm.removeItem(at: symlink)
        guard chflags(archive.path, UInt32(UF_IMMUTABLE)) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { _ = chflags(archive.path, 0) }
        expectFailure("backup: a failed archive replacement does not delete the original") {
            try DataStoragePaths.exportBackupArchive(from: source, to: archive)
        }
        checkEqual(try Data(contentsOf: archive), previousArchive, "backup: failed publish preserves prior archive bytes")
        check(noTransferWorkspace(in: sandbox), "backup: failed publish cleans the temporary ZIP")

        let outside = sandbox.appendingPathComponent("outside-\(UUID().uuidString).txt")
        try put("outside", at: outside)
        let traversalArchive = sandbox.appendingPathComponent("traversal.zip")
        try zip(["recordings", "../\(outside.lastPathComponent)"], in: source, to: traversalArchive)
        expectFailure("backup: rejects parent traversal in ZIP member names") {
            _ = try DataStoragePaths.importBackupArchive(from: traversalArchive, to: absentTarget)
        }
        expectFailure("backup: refuses to export over managed files") {
            try DataStoragePaths.exportBackupArchive(from: source, to: source.appendingPathComponent("recordings/same/recording.md"))
        }
        checkEqual(read(source.appendingPathComponent("recordings/same/recording.md")), "incoming", "backup: protected file retains contents")
    } catch {
        check(false, "backup round trip setup or operation: \(error)")
    }

    do {
        let source = sandbox.appendingPathComponent("MigrationSource")
        let target = sandbox.appendingPathComponent("MigrationTarget")
        let incoming = source.appendingPathComponent("recordings/new/recording.md")
        let copied = target.appendingPathComponent("recordings/new/recording.md")
        let sourceVoiceprints = DataStoragePaths.voiceprintsURL(root: source)
        let targetVoiceprints = DataStoragePaths.voiceprintsURL(root: target)
        try put("new recording", at: incoming)
        let readOnly = source.appendingPathComponent("recordings/new/read-only")
        try put("keep private", at: readOnly.appendingPathComponent("file"))
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }
        try put("collision", at: target.appendingPathComponent("templates"))
        try put("template", at: source.appendingPathComponent("templates/example.txt"))
        expectFailure("backup: late migration destination conflict fails") {
            _ = try DataStoragePaths.migrateUserData(from: source, to: target)
        }
        check(!fm.fileExists(atPath: copied.path), "backup: failed migration does not publish earlier entries")
        checkEqual(read(incoming), "new recording", "backup: failed migration leaves source untouched")
        check(noTransferWorkspace(in: target), "backup: failed migration removes staging even with read-only subdirectories")
        try fm.removeItem(at: target.appendingPathComponent("templates"))

        try put("not a voiceprint archive", at: sourceVoiceprints)
        let savedProfiles = try JSONEncoder().encode([profile("keep", "Local")])
        try savedProfiles.write(to: targetVoiceprints)
        expectFailure("backup: invalid incoming voiceprints abort the restore") {
            _ = try DataStoragePaths.mergeBackupData(from: source, to: target)
        }
        checkEqual(try Data(contentsOf: targetVoiceprints), savedProfiles, "backup: invalid input cannot change target profiles")
        check(!fm.fileExists(atPath: copied.path), "backup: voiceprint error rolls back other data")
        let emptyTarget = sandbox.appendingPathComponent("NeverCreated/Target")
        expectFailure("backup: invalid voiceprints cannot be copied into a fresh library") {
            _ = try DataStoragePaths.mergeBackupData(from: source, to: emptyTarget)
        }
        check(!fm.fileExists(atPath: emptyTarget.deletingLastPathComponent().path), "backup: failed restore removes directories it created")

        try JSONEncoder().encode([profile("new", "Incoming")]).write(to: sourceVoiceprints)
        try put("invalid target", at: targetVoiceprints)
        expectFailure("backup: valid input does not replace unreadable target voiceprints") {
            _ = try DataStoragePaths.mergeBackupData(from: source, to: target)
        }
        checkEqual(read(targetVoiceprints), "invalid target", "backup: preserves bytes of damaged target voiceprints")
        try savedProfiles.write(to: targetVoiceprints)
        let targetGlossary = DataStoragePaths.userGlossaryURL(root: target)
        try put("local\tword\n", at: targetGlossary)
        try put("new\tword\n", at: DataStoragePaths.userGlossaryURL(root: source))
        guard chflags(targetGlossary.path, UInt32(UF_IMMUTABLE)) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { _ = chflags(targetGlossary.path, 0) }
        expectFailure("backup: failed atomic glossary swap rolls back already-published entries") {
            _ = try DataStoragePaths.mergeBackupData(from: source, to: target)
        }
        check(!fm.fileExists(atPath: copied.path), "backup: commit failure removes only newly published recording data")
        checkEqual(try Data(contentsOf: targetVoiceprints), savedProfiles, "backup: commit failure restores exact existing voiceprint bytes")
        checkEqual(read(targetGlossary), "local\tword\n", "backup: commit failure preserves glossary")
        check(noTransferWorkspace(in: target), "backup: commit failure cleans staging after rollback")
        _ = chflags(targetGlossary.path, 0)

        let targetRecordings = DataStoragePaths.recordingsURL(root: target)
        try fm.createSymbolicLink(at: targetRecordings, withDestinationURL: DataStoragePaths.recordingsURL(root: source))
        expectFailure("backup: migration refuses to write through target storage symlinks") {
            _ = try DataStoragePaths.migrateUserData(from: source, to: target)
        }
        expectFailure("backup: migration rejects target inside source") {
            _ = try DataStoragePaths.migrateUserData(from: source, to: source.appendingPathComponent("nested"))
        }
    } catch {
        check(false, "backup fault test setup or verification: \(error)")
    }

    do {
        let root = sandbox.appendingPathComponent("Recovery")
        let store = RecordingStore(rootURL: DataStoragePaths.recordingsURL(root: root),
                                   legacyRootURL: DataStoragePaths.legacyMeetingsURL(root: root))
        func recording(_ name: String, ended: Bool = false, legacy: Bool = false) throws -> URL {
            let collection = legacy ? DataStoragePaths.legacyMeetingsURL(root: root) : store.rootURL
            let folder = collection.appendingPathComponent(name)
            if legacy { try put("{}", at: folder.appendingPathComponent("meeting.json")) }
            try mkdir(folder)
            let item = Recording(id: name, kind: .meeting, title: name, startedAt: Date(),
                                 endedAt: ended ? Date() : nil, directoryName: name)
            try store.save(recording: item, segments: [], in: folder)
            return folder
        }

        let empty = try recording("empty")
        let corrupt = try recording("corrupt")
        try put("[{\"text\":\"unrecoverable", at: corrupt.appendingPathComponent("segments.json"))
        let missing = try recording("missing")
        try fm.removeItem(at: missing.appendingPathComponent("segments.json"))
        let unreadable = try recording("unreadable")
        let unreadableFile = unreadable.appendingPathComponent("segments.json")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadableFile.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableFile.path) }
        let unreadableDir = try recording("cannot-list")
        try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: unreadableDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadableDir.path) }
        let part = try recording("mic-part", legacy: true)
        try put("part", at: part.appendingPathComponent("mic-part2.m4a"))
        let unfinishedMerge = try recording("unfinished-merge")
        try put("merged", at: unfinishedMerge.appendingPathComponent("mic-merged.m4a"))
        let micMerge = try recording("missing-mic", ended: true)
        try put("merged", at: micMerge.appendingPathComponent("mic-merged.m4a"))
        let checkpointMerge = try recording("system-merged", ended: true)
        try put("merged", at: checkpointMerge.appendingPathComponent("system-ckpt-merged.m4a"))
        let unfinishedCheckpointMerge = try recording("unfinished-ckpt-merge")
        try put("merged", at: unfinishedCheckpointMerge.appendingPathComponent("system-ckpt-merged.m4a"))
        let unreadableCheckpoints = try recording("unreadable-checkpoints")
        let checkpoints = unreadableCheckpoints.appendingPathComponent(".checkpoints")
        try mkdir(checkpoints)
        try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: checkpoints.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: checkpoints.path) }
        let pendingMic = try recording("pending-mic", ended: true)
        try put("journal", at: pendingMic.appendingPathComponent(".mic.m4a.micParts.json"))
        let pendingPart = try recording("pending-part", ended: true)
        try put("journal", at: pendingPart.appendingPathComponent(".mic-part2.m4a.checkpoints.json"))
        let intact = try recording("intact", ended: true)
        try put("live", at: intact.appendingPathComponent("mic.m4a"))
        try put("stale", at: intact.appendingPathComponent("mic-merged.m4a"))

        store.pruneEmptyInterruptedRecordings()
        check(!fm.fileExists(atPath: empty.path), "prune: confirmed empty interrupted recording is removed")
        for retained in [corrupt, missing, unreadable, unreadableDir, part, unfinishedMerge, unfinishedCheckpointMerge, unreadableCheckpoints] {
            check(fm.fileExists(atPath: retained.path), "prune: safeguards \(retained.lastPathComponent)")
        }
        check(store.readableSegments(in: corrupt) == nil, "recovery: a broken transcript is not an empty transcript")
        let ids = Set(store.interruptedRecordingsNeedingRecovery().map { $0.recording.id })
        for name in ["mic-part", "unfinished-merge", "missing-mic", "system-merged", "pending-mic", "pending-part"] {
            check(ids.contains(name), "recovery: discovers \(name)")
        }
        check(!ids.contains("intact"), "recovery: a stale legacy merge alone does not reopen an intact recording")

        // Protected live-session directories & excluded/fresh recordings survive background pruning.
        let plan = RecordingCapturePlan(capturesSystemAudio: true, capturesMicrophone: true,
                                        savesAudioFiles: true, voiceprintEnabled: false)
        let protected = try store.create(kind: .meeting, title: "Live Session", capturePlan: plan, protect: true)
        let excludedByID = try recording("excluded-id")
        let fresh = try recording("too-fresh")
        store.pruneEmptyInterruptedRecordings(
            excludingRecordingIDs: ["excluded-id"],
            minimumAge: 30,
            now: Date().addingTimeInterval(5)
        )
        check(fm.fileExists(atPath: protected.directory.path),
              "prune: protects active session directory created with protect: true")
        check(fm.fileExists(atPath: excludedByID.path),
              "prune: protects explicitly excluded recording ID")
        check(fm.fileExists(atPath: fresh.path),
              "prune: honors minimumAge grace period")
        store.unprotectDirectory(protected.directory)
        store.pruneEmptyInterruptedRecordings()
        check(!fm.fileExists(atPath: protected.directory.path),
              "prune: removes empty unstarted folder once unprotected")

        // Active-session storage self-healing recovers from a vanished session folder.
        let healed = try store.create(kind: .memo, title: "Healed Session", capturePlan: plan, protect: true)
        try fm.removeItem(at: healed.directory)
        check(!fm.fileExists(atPath: healed.directory.path), "self-heal setup: folder missing on disk")
        let didRepair = try store.ensureDirectoryAndManifest(
            for: healed.recording, in: healed.directory, lifecycle: .recording, capturePlan: plan
        )
        check(didRepair, "self-heal: recreates missing folder and manifest")
        check(!((try store.ensureDirectoryAndManifest(
            for: healed.recording, in: healed.directory, lifecycle: .recording, capturePlan: plan
        ))), "self-heal: becomes no-op once directory and manifest exist")
        try store.save(recording: healed.recording, segments: [], in: healed.directory)
        try store.updateManifest(in: healed.directory, lifecycle: .stopping)
        check(store.loadManifest(in: healed.directory)?.lifecycle == .stopping,
              "self-heal: manifest and recording metadata save cleanly after recovery")
        store.unprotectDirectory(healed.directory)

        // Error detail normalization avoids trailing double punctuation in persistenceFailed banners.
        let enDetail = SessionLifecycle.normalizedFailureDetail("The folder “recording.json” doesn’t exist.")
        checkEqual(
            L10n(mode: "en").tf("session.persistenceFailed", enDetail),
            "The recording was kept, but saving failed: The folder “recording.json” doesn’t exist. You can recover it later from the recovery records.",
            "l10n: persistenceFailed strips duplicate trailing period"
        )
        let zhDetail = SessionLifecycle.normalizedFailureDetail("未能写入文件夹。")
        checkEqual(
            L10n(mode: "zh").tf("session.persistenceFailed", zhDetail),
            "录音已保留，但保存失败：未能写入文件夹。可以稍后从恢复记录中继续处理。",
            "l10n: Chinese persistenceFailed strips duplicate trailing period"
        )
    } catch {
        check(false, "prune and recovery test setup: \(error)")
    }
}
