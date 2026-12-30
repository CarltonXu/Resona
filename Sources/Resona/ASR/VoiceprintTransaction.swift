import Darwin
import Foundation

@MainActor
enum VoiceprintTransaction {
    enum Change {
        case merge(sourceID: String, targetID: String)
        case delete(id: String)
        case update(id: String, name: String, role: String, relationship: String, notes: String)
        case undo(Undo)
    }

    struct Result {
        var changed: [(recording: Recording, segments: [Segment])]
        var undo: Undo?
    }

    struct Undo {
        fileprivate let token: UUID
        fileprivate let library: Library
        fileprivate let source: SpeakerProfile
        fileprivate let sourceIndex: Int
        fileprivate let targetBefore: SpeakerProfile
        fileprivate let targetAfter: SpeakerProfile
        fileprivate let recordings: [RecordingUndo]
    }

    fileprivate struct Identity: Equatable {
        var id: String?
        var name: String?
        var role: String?
        var locked: Bool

        init(_ segment: Segment) {
            id = segment.speakerID
            name = segment.speakerName
            role = segment.speakerRole
            locked = segment.speakerLocked
        }

        mutating func bind(to profile: SpeakerProfile) {
            id = profile.id
            name = profile.name
            role = profile.role.isEmpty ? nil : profile.role
        }

        func apply(to segment: inout Segment, row: inout [String: Any]) {
            if segment.speakerID != id { row["speakerID"] = id }
            if segment.speakerName != name { row["speakerName"] = name }
            if segment.speakerRole != role { row["speakerRole"] = role }
            segment.speakerID = id
            segment.speakerName = name
            segment.speakerRole = role
        }
    }

    fileprivate struct IdentityEdit {
        let before: Identity
        let after: Identity
    }

    fileprivate struct RecordingUndo {
        let id: String
        let startedAt: Date
        let directory: Directory
        let edits: [UUID: IdentityEdit]
    }

    fileprivate struct FileID: Codable, Hashable {
        let device: Int32
        let inode: UInt64

        init(_ attributes: stat) {
            device = attributes.st_dev
            inode = attributes.st_ino
        }
    }

    fileprivate struct Library: Hashable {
        let path: String
        let id: FileID
    }

    fileprivate struct Directory: Codable, Equatable {
        let collection: String
        let name: String
        let id: FileID
    }

    private struct RecordingFiles {
        let directory: Directory
        let url: URL
        let recording: Recording
        var segments: [Segment]
        var rows: [[String: Any]]
        let segmentData: Data?
        let manifestData: Data?
        var edits: [UUID: IdentityEdit] = [:]
    }

    private struct RecordingLocation {
        let directory: Directory
        let url: URL
        let recording: Recording
    }

    private struct Snapshot: Codable {
        let directory: Directory
        let segments: FileState
        let manifest: FileState
    }

    private struct Journal: Codable {
        var version = 1
        let libraryID: FileID
        let archive: FileState
        let recordings: [Snapshot]
    }

    private struct FileState: Codable {
        let data: Data?

        init(_ data: Data?) { self.data = data }

        init(from decoder: Decoder) throws {
            data = try decoder.singleValueContainer().decode(Data?.self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(data)
        }
    }

    private enum Failure: LocalizedError {
        case unsafePath(URL)
        case invalidData(URL)
        case pendingRecovery
        case conflict
        case invalidChange
        case rollback(operation: Error, recovery: Error)

        var errorDescription: String? {
            switch self {
            case .unsafePath(let url): return "Unsafe voiceprint transaction path: \(url.path)"
            case .invalidData(let url): return "Invalid voiceprint transaction data: \(url.path)"
            case .pendingRecovery: return "A voiceprint transaction is pending recovery."
            case .conflict: return "The voiceprint archive or recording identities have changed."
            case .invalidChange: return "The requested voiceprint change is not valid."
            case .rollback(let operation, let recovery):
                return "Voiceprint transaction failed (\(operation.localizedDescription)); recovery is pending (\(recovery.localizedDescription))."
            }
        }
    }

    private static let archiveName = "voiceprints.json"
    private static let journalName = ".voiceprint-transaction.json"
    private static let segmentName = "segments.json"
    private static let manifestName = RecordingStore.manifestFilename
    private static let collections = ["recordings", "meetings"]
    private static var latestMerge: [Library: UUID] = [:]

    static func recover(archiveURL: URL) throws {
        let archive = try archiveLocation(archiveURL)
        let root = archive.deletingLastPathComponent()
        guard let rootID = try directoryID(root) else { return }
        let journalURL = root.appendingPathComponent(journalName)
        guard try regularFile(journalURL) != nil else { return }
        let libraryLock = try lockLibrary(root, id: rootID)
        defer { try? libraryLock.close() }
        let descriptor = open(journalURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 && errno == ENOENT { return }
        guard descriptor >= 0 else { throw ioError(journalURL) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try verifyJournal(handle, at: journalURL)
        let journal = try JSONDecoder().decode(Journal.self, from: handle.readToEnd() ?? Data())
        try restore(journal, root: root, rootID: rootID)
        try removeJournal(handle, at: journalURL)
    }

    static func perform<T>(store: VoiceprintStore, directories: [URL], operation: () throws -> T) throws -> T {
        let archive = try archiveLocation(store.archiveURL)
        let root = archive.deletingLastPathComponent()
        guard let rootID = try directoryID(root) else { throw Failure.unsafePath(root) }
        let libraryLock = try lockLibrary(root, id: rootID)
        defer { try? libraryLock.close() }
        return try performLocked(store: store, root: root, rootID: rootID, directories: directories, operation: operation)
    }

    private static func performLocked<T>(
        store: VoiceprintStore, root: URL, rootID: FileID, directories: [URL],
        validate: (Journal) throws -> Void = { _ in }, operation: () throws -> T
    ) throws -> T {
        let archive = root.appendingPathComponent(archiveName)
        let journalURL = root.appendingPathComponent(journalName)
        guard try regularFile(journalURL) == nil else { throw Failure.pendingRecovery }
        let archiveData = try read(archive)
        let originalProfiles = try decodeArchive(archiveData, at: archive)
        guard originalProfiles == store.profiles else { throw Failure.conflict }

        var seen = Set<String>()
        let snapshots = try directories.compactMap { supplied -> Snapshot? in
            let url = try localURL(supplied)
            let collection = url.deletingLastPathComponent()
            guard collection.deletingLastPathComponent().path == root.path,
                  collections.contains(collection.lastPathComponent),
                  validComponent(url.lastPathComponent),
                  let id = try directoryID(url) else { throw Failure.unsafePath(url) }
            guard seen.insert(url.path).inserted else { return nil }
            let segmentURL = url.appendingPathComponent(segmentName)
            let manifestURL = url.appendingPathComponent(manifestName)
            let segments = try read(segmentURL)
            let manifest = try read(manifestURL)
            if let segments { _ = try RecordingStore.decoder().decode([Segment].self, from: segments) }
            if let manifest { _ = try RecordingStore.decoder().decode(RecordingManifest.self, from: manifest) }
            return Snapshot(directory: Directory(collection: collection.lastPathComponent,
                                                 name: url.lastPathComponent, id: id),
                            segments: FileState(segments), manifest: FileState(manifest))
        }
        let journal = Journal(libraryID: rootID, archive: FileState(archiveData), recordings: snapshots)
        try validate(journal)
        let handle = try publish(journal, at: journalURL) {
            guard try directoryID(root) == rootID, try read(archive) == archiveData else { throw Failure.conflict }
            for snapshot in snapshots {
                let directory = root.appendingPathComponent(snapshot.directory.collection)
                    .appendingPathComponent(snapshot.directory.name)
                guard try directoryID(directory) == snapshot.directory.id,
                      try read(directory.appendingPathComponent(segmentName)) == snapshot.segments.data,
                      try read(directory.appendingPathComponent(manifestName)) == snapshot.manifest.data else { throw Failure.conflict }
            }
        }
        defer { try? handle.close() }
        do {
            let result = try operation()
            try removeJournal(handle, at: journalURL)
            return result
        } catch {
            let operationError = error
            do {
                try restore(journal, root: root, rootID: rootID)
                try store.refreshAfterRecovery()
                try removeJournal(handle, at: journalURL)
            } catch {
                throw Failure.rollback(operation: operationError, recovery: error)
            }
            throw operationError
        }
    }

    static func applyLibraryChange(store: VoiceprintStore, recordings: RecordingStore, change: Change) throws -> Result {
        let archive = try archiveLocation(store.archiveURL)
        let root = archive.deletingLastPathComponent()
        guard let rootID = try directoryID(root),
              try localURL(recordings.rootURL).path == root.appendingPathComponent(collections[0]).path
        else { throw Failure.conflict }
        let libraryLock = try lockLibrary(root, id: rootID)
        defer { try? libraryLock.close() }
        guard try regularFile(root.appendingPathComponent(journalName)) == nil else { throw Failure.pendingRecovery }
        let library = Library(path: archive.path, id: rootID)
        let originalArchiveData = try read(archive)
        let original = try decodeArchive(originalArchiveData, at: archive)
        guard original == store.profiles else { throw Failure.conflict }
        var profiles = original
        var merge: (source: SpeakerProfile, index: Int, target: SpeakerProfile, merged: SpeakerProfile)?
        var undo: Undo?
        let replacement: (Identity) -> Identity

        switch change {
        case .merge(let sourceID, let targetID):
            let candidate = VoiceprintPolicy.mergeProfiles(sourceID: sourceID, targetID: targetID, in: original)
            guard let merged = candidate.merged,
                  let sourceIndex = original.firstIndex(where: { $0.id == sourceID }),
                  let target = original.first(where: { $0.id == targetID }) else { throw Failure.invalidChange }
            profiles = candidate.profiles
            merge = (original[sourceIndex], sourceIndex, target, merged)
            replacement = { before in
                var after = before
                if before.id == sourceID || before.id == targetID { after.bind(to: merged) }
                return after
            }
        case .delete(let id):
            guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw Failure.invalidChange }
            profiles.remove(at: index)
            replacement = { before in
                var after = before
                if before.id == id { after.id = nil }
                return after
            }
        case .update(let id, let name, let role, let relationship, let notes):
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty,
                  let index = profiles.firstIndex(where: { $0.id == id }) else { throw Failure.invalidChange }
            profiles[index].name = trimmedName
            profiles[index].role = role.trimmingCharacters(in: .whitespacesAndNewlines)
            profiles[index].relationship = relationship.trimmingCharacters(in: .whitespacesAndNewlines)
            profiles[index].notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            profiles[index].updatedAt = Date()
            let updated = profiles[index]
            replacement = { before in
                var after = before
                if before.id == id { after.bind(to: updated) }
                return after
            }
        case .undo(let previous):
            guard previous.library == library, latestMerge[library] == previous.token,
                  !profiles.contains(where: { $0.id == previous.source.id }),
                  let targetIndex = profiles.firstIndex(of: previous.targetAfter) else { throw Failure.conflict }
            profiles[targetIndex] = previous.targetBefore
            profiles.insert(previous.source, at: min(previous.sourceIndex, profiles.count))
            undo = previous
            replacement = { $0 }
        }

        var changed: [RecordingFiles] = []
        var pendingEdits = Dictionary(uniqueKeysWithValues: (undo?.recordings ?? []).map { ($0.id, $0) })
        for location in try recordingLocations(recordings, root: root) {
            let edited: RecordingFiles? = try autoreleasepool {
                var files = try loadRecording(location)
                var edited = false
                let previous = pendingEdits.removeValue(forKey: files.recording.id)
                if let previous {
                    guard previous.directory == files.directory,
                          previous.startedAt == files.recording.startedAt else { throw Failure.conflict }
                }
                var remaining = previous?.edits ?? [:]
                for index in files.segments.indices {
                    let before = Identity(files.segments[index])
                    let id = files.segments[index].id
                    let after: Identity
                    if undo != nil {
                        guard let edit = remaining.removeValue(forKey: id) else { continue }
                        guard before == edit.after else { throw Failure.conflict }
                        after = edit.before
                    } else {
                        after = replacement(before)
                    }
                    guard before != after else { continue }
                    if merge != nil {
                        guard files.rows[index]["id"] is String else { throw Failure.invalidData(files.url) }
                        files.edits[id] = IdentityEdit(before: before, after: after)
                    }
                    after.apply(to: &files.segments[index], row: &files.rows[index])
                    edited = true
                }
                guard remaining.isEmpty else { throw Failure.conflict }
                return edited ? files : nil
            }
            if let edited { changed.append(edited) }
        }
        guard pendingEdits.isEmpty else { throw Failure.conflict }

        try performLocked(store: store, root: root, rootID: rootID, directories: changed.map(\.url), validate: { journal in
            guard journal.archive.data == originalArchiveData, journal.recordings.count == changed.count,
                  zip(journal.recordings, changed).allSatisfy({ snapshot, files in
                      snapshot.directory == files.directory && snapshot.segments.data == files.segmentData &&
                      snapshot.manifest.data == files.manifestData
                  }) else { throw Failure.conflict }
        }) {
            try store.restoreProfiles(profiles)
            for files in changed {
                let data = try JSONSerialization.data(withJSONObject: files.rows, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: files.url.appendingPathComponent(segmentName), options: .atomic)
                try recordings.updateManifest(in: files.url, completedArtifacts: [.segments])
            }
        }

        var nextUndo: Undo?
        if let merge {
            let snapshot = Undo(token: UUID(), library: library, source: merge.source,
                                sourceIndex: merge.index, targetBefore: merge.target, targetAfter: merge.merged,
                                recordings: changed.map {
                                    RecordingUndo(id: $0.recording.id, startedAt: $0.recording.startedAt,
                                                  directory: $0.directory, edits: $0.edits)
                                })
            latestMerge[library] = snapshot.token
            nextUndo = snapshot
        } else if undo != nil {
            latestMerge.removeValue(forKey: library)
        }
        return Result(changed: changed.map { ($0.recording, $0.segments.sorted { $0.start < $1.start }) }, undo: nextUndo)
    }

    private static func recordingLocations(_ store: RecordingStore, root: URL) throws -> [RecordingLocation] {
        var byID: [String: RecordingLocation] = [:]
        for collection in collections {
            let parent = root.appendingPathComponent(collection)
            guard try directoryID(parent) != nil else { continue }
            for name in try FileManager.default.contentsOfDirectory(atPath: parent.path) {
                guard validComponent(name) else { throw Failure.unsafePath(parent) }
                let url = parent.appendingPathComponent(name, isDirectory: true)
                guard let attributes = try attributes(url) else { throw Failure.conflict }
                if attributes.st_mode & S_IFMT == S_IFLNK { throw Failure.unsafePath(url) }
                guard attributes.st_mode & S_IFMT == S_IFDIR else { continue }
                let metadataURL = url.appendingPathComponent("recording.json")
                let legacyURL = url.appendingPathComponent("meeting.json")
                guard let metadata = try read(metadataURL) ?? read(legacyURL) else { continue }
                let recording = try RecordingStore.decoder().decode(Recording.self, from: metadata)
                guard recording.directoryName == name, byID[recording.id] == nil else {
                    throw Failure.invalidData(url)
                }
                byID[recording.id] = RecordingLocation(directory: Directory(collection: collection, name: name,
                                                                            id: FileID(attributes)),
                                                       url: url, recording: recording)
            }
        }
        let listed = store.list()
        guard listed.count == byID.count else { throw Failure.conflict }
        return try listed.map { recording in
            guard let files = byID.removeValue(forKey: recording.id),
                  files.recording.directoryName == recording.directoryName,
                  files.recording.startedAt == recording.startedAt else { throw Failure.conflict }
            return files
        }
    }

    private static func loadRecording(_ location: RecordingLocation) throws -> RecordingFiles {
        let url = location.url
        guard try directoryID(url) == location.directory.id else { throw Failure.unsafePath(url) }
        let segmentsURL = url.appendingPathComponent(segmentName)
        let manifestURL = url.appendingPathComponent(manifestName)
        let manifestData = try read(manifestURL)
        if let manifestData {
            let manifest = try RecordingStore.decoder().decode(RecordingManifest.self, from: manifestData)
            guard manifest.recordingID == location.recording.id else { throw Failure.invalidData(manifestURL) }
        }
        let segmentData = try read(segmentsURL)
        let segments: [Segment]
        let rows: [[String: Any]]
        if let segmentData {
            segments = try RecordingStore.decoder().decode([Segment].self, from: segmentData)
            guard let decoded = try JSONSerialization.jsonObject(with: segmentData) as? [[String: Any]],
                  decoded.count == segments.count,
                  Set(segments.map(\.id)).count == segments.count else { throw Failure.invalidData(segmentsURL) }
            rows = decoded
        } else {
            guard location.recording.kind == .screenWatch else { throw Failure.invalidData(segmentsURL) }
            segments = []
            rows = []
        }
        return RecordingFiles(directory: location.directory, url: url, recording: location.recording,
                              segments: segments, rows: rows, segmentData: segmentData, manifestData: manifestData)
    }

    private static func restore(_ journal: Journal, root: URL, rootID: FileID) throws {
        let archive = root.appendingPathComponent(archiveName)
        guard journal.version == 1, rootID == journal.libraryID, try directoryID(root) == rootID else {
            throw Failure.invalidData(root.appendingPathComponent(journalName))
        }
        _ = try decodeArchive(journal.archive.data, at: archive)
        var seen = Set<String>()
        var files: [(url: URL, data: Data?, parentID: FileID)] = []
        for snapshot in journal.recordings {
            let entry = snapshot.directory
            guard collections.contains(entry.collection), validComponent(entry.name),
                  seen.insert("\(entry.collection)/\(entry.name)").inserted else { throw Failure.invalidData(root) }
            let directory = root.appendingPathComponent(entry.collection).appendingPathComponent(entry.name)
            guard try directoryID(directory) == entry.id else { throw Failure.unsafePath(directory) }
            if let segments = snapshot.segments.data { _ = try RecordingStore.decoder().decode([Segment].self, from: segments) }
            if let manifest = snapshot.manifest.data { _ = try RecordingStore.decoder().decode(RecordingManifest.self, from: manifest) }
            files.append((directory.appendingPathComponent(segmentName), snapshot.segments.data, entry.id))
            files.append((directory.appendingPathComponent(manifestName), snapshot.manifest.data, entry.id))
        }
        files.append((archive, journal.archive.data, rootID))
        for file in files { _ = try regularFile(file.url) }
        for file in files {
            guard try directoryID(file.url.deletingLastPathComponent()) == file.parentID else {
                throw Failure.unsafePath(file.url)
            }
            guard try read(file.url) != file.data else { continue }
            if let data = file.data {
                try data.write(to: file.url, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: file.url)
            }
        }
    }

    private static func decodeArchive(_ data: Data?, at url: URL) throws -> [SpeakerProfile] {
        guard let data else { return [] }
        let profiles = try JSONDecoder().decode([SpeakerProfile].self, from: data)
        var ids = Set<String>()
        for profile in profiles {
            guard ids.insert(profile.id).inserted,
                  !profile.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  profile.sampleCount > 0, profile.createdAt.timeIntervalSinceReferenceDate.isFinite,
                  profile.updatedAt.timeIntervalSinceReferenceDate.isFinite,
                  !VoiceprintVector.l2Normalize(profile.centroid).isEmpty else {
                throw Failure.invalidData(url)
            }
            if let samples = profile.samples {
                guard !samples.isEmpty, samples.count <= 8, samples.count <= profile.sampleCount, samples.allSatisfy({
                    $0.count == profile.centroid.count && !VoiceprintVector.l2Normalize($0).isEmpty
                }) else { throw Failure.invalidData(url) }
            }
        }
        return profiles
    }

    private static func archiveLocation(_ url: URL) throws -> URL {
        let archive = try localURL(url)
        guard archive.lastPathComponent == archiveName else { throw Failure.unsafePath(archive) }
        return archive
    }

    private static func localURL(_ url: URL) throws -> URL {
        guard url.isFileURL, url.host == nil || url.host == "localhost", url.path.hasPrefix("/"),
              url.pathComponents.dropFirst().allSatisfy(validComponent) else { throw Failure.unsafePath(url) }
        let path = url.path
        if ["/var", "/tmp", "/etc"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return URL(fileURLWithPath: "/private" + path)
        }
        return URL(fileURLWithPath: path)
    }

    private static func validComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static func directoryID(_ url: URL) throws -> FileID? {
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        var id: FileID?
        for component in url.pathComponents.dropFirst() {
            current.appendPathComponent(component, isDirectory: true)
            guard let entry = try attributes(current) else { return nil }
            guard entry.st_mode & S_IFMT == S_IFDIR else { throw Failure.unsafePath(current) }
            id = FileID(entry)
        }
        return id
    }

    private static func attributes(_ url: URL) throws -> stat? {
        var entry = stat()
        if lstat(url.path, &entry) == 0 { return entry }
        if errno == ENOENT { return nil }
        throw ioError(url)
    }

    private static func regularFile(_ url: URL) throws -> stat? {
        guard let entry = try attributes(url) else { return nil }
        guard entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1 else { throw Failure.unsafePath(url) }
        return entry
    }

    private static func read(_ url: URL) throws -> Data? {
        guard let entry = try regularFile(url) else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ioError(url) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0,
              opened.st_mode & S_IFMT == S_IFREG, opened.st_nlink == 1,
              FileID(entry) == FileID(opened) else { throw Failure.unsafePath(url) }
        return try handle.readToEnd() ?? Data()
    }

    private static func publish(_ journal: Journal, at url: URL, validate: () throws -> Void) throws -> FileHandle {
        let data = try JSONEncoder().encode(journal)
        let temporary = url.deletingLastPathComponent().appendingPathComponent("\(journalName).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ioError(temporary) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            guard fchmod(descriptor, 0o600) == 0 else { throw ioError(temporary) }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try validate()
            guard renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw Failure.pendingRecovery }
                throw ioError(url)
            }
            return handle
        } catch {
            _ = unlink(temporary.path)
            try? handle.close()
            throw error
        }
    }

    private static func lockLibrary(_ root: URL, id: FileID) throws -> FileHandle {
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw ioError(root) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var entry = stat()
        guard fstat(descriptor, &entry) == 0, FileID(entry) == id else { throw Failure.unsafePath(root) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw Failure.pendingRecovery }
            throw ioError(root)
        }
        return handle
    }

    private static func verifyJournal(_ handle: FileHandle, at url: URL) throws {
        var entry = stat()
        guard fstat(handle.fileDescriptor, &entry) == 0,
              entry.st_uid == geteuid(), entry.st_mode & 0o7777 == 0o600,
              let current = try regularFile(url), FileID(entry) == FileID(current)
        else { throw Failure.unsafePath(url) }
    }

    private static func removeJournal(_ handle: FileHandle, at url: URL) throws {
        try verifyJournal(handle, at: url)
        guard unlink(url.path) == 0 else { throw ioError(url) }
    }

    private static func ioError(_ url: URL) -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
    }
}
