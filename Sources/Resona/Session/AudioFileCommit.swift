import AVFoundation
import Darwin
import Foundation

struct AudioFileCommit {
    enum Kind {
        case checkpoints(prefix: String)
        case micParts

        var name: String {
            switch self {
            case .checkpoints: return "checkpoints"
            case .micParts: return "micParts"
            }
        }

        func permits(_ name: String) -> Bool {
            let prefix: String
            switch self {
            case .checkpoints(let track): prefix = "\(track)-ckpt-"
            case .micParts: prefix = "mic-part"
            }
            guard !name.contains("/"), name.hasPrefix(prefix), name.hasSuffix(".m4a") else { return false }
            let digits = name.dropFirst(prefix.count).dropLast(".m4a".count)
            return !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    struct Identity: Codable, Equatable {
        let device: Int32
        let inode: UInt64

        static func read(_ url: URL) throws -> Self? {
            guard let info = try AudioFileCommit.metadata(url, type: S_IFREG) else { return nil }
            return Self(device: info.st_dev, inode: info.st_ino)
        }
    }

    private struct Source: Codable {
        let name: String
        let identity: Identity
        let isolate: Bool
    }

    private struct Record: Codable {
        let output: Identity
        let outputBytes: Int64
        let outputFrames: Int64
        let sources: [Source]
        let legacy: Identity?
        let isolateLegacy: Bool
    }

    let target: URL
    let sourceDirectory: URL
    let kind: Kind

    private var directory: URL { target.deletingLastPathComponent() }
    private var basename: String { ".\(target.lastPathComponent).\(kind.name)" }
    var stagedURL: URL { directory.appendingPathComponent("\(basename).stage.m4a") }
    private var recordURL: URL { directory.appendingPathComponent("\(basename).json") }
    var legacyURL: URL {
        switch kind {
        case .checkpoints(let prefix): return directory.appendingPathComponent("\(prefix)-ckpt-merged.m4a")
        case .micParts: return directory.appendingPathComponent("\(target.deletingPathExtension().lastPathComponent)-merged.m4a")
        }
    }

    func prepare(
        removing sources: [URL], isolating unverified: [URL] = [], removeLegacy: Bool = false,
        isolateLegacy: Bool = false, build: (URL) throws -> Void
    ) throws {
        _ = try Self.metadata(directory, type: S_IFDIR)
        _ = try Self.metadata(sourceDirectory, type: S_IFDIR)
        guard try Identity.read(recordURL) == nil else {
            throw CaptureError.message("Invalid audio commit inputs for \(target.lastPathComponent)")
        }
        let entries = try (sources.map { ($0, false) } + unverified.map { ($0, true) }).map { source, isolate in
            guard source.deletingLastPathComponent().standardizedFileURL.path == sourceDirectory.standardizedFileURL.path,
                  permitsSource(source.lastPathComponent), let identity = try Identity.read(source) else {
                throw CaptureError.message("Invalid audio commit source: \(source.lastPathComponent)")
            }
            return Source(name: source.lastPathComponent, identity: identity, isolate: isolate)
        }
        let legacy: Identity?
        if removeLegacy || isolateLegacy {
            guard legacyURL.standardizedFileURL.path != target.standardizedFileURL.path,
                  let identity = try Identity.read(legacyURL) else {
                throw CaptureError.message("Invalid legacy audio commit source")
            }
            legacy = identity
        } else {
            legacy = nil
        }
        if let previous = try Identity.read(stagedURL) { try Self.unlink(stagedURL, matching: previous) }
        try build(stagedURL)
        guard let output = try Identity.read(stagedURL), let size = try Self.outputSize(stagedURL) else {
            throw CaptureError.message("Audio staging file is not readable: \(stagedURL.lastPathComponent)")
        }
        let record = Record(output: output, outputBytes: size.bytes, outputFrames: size.frames,
                            sources: entries, legacy: legacy, isolateLegacy: isolateLegacy)
        try JSONEncoder().encode(record).write(to: recordURL, options: .atomic)
    }

    @discardableResult
    func resume() throws -> Bool {
        _ = try Self.metadata(directory, type: S_IFDIR)
        guard let recordIdentity = try Identity.read(recordURL) else { return false }
        _ = try Self.metadata(sourceDirectory, type: S_IFDIR)
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: recordURL))
        guard record.sources.allSatisfy({ permitsSource($0.name) }),
              record.legacy == nil || legacyURL.standardizedFileURL.path != target.standardizedFileURL.path else {
            throw CaptureError.message("Invalid audio commit record for \(target.lastPathComponent)")
        }
        var cleanup = record.sources.map { (sourceDirectory.appendingPathComponent($0.name), $0.identity, $0.isolate) }
        if let legacy = record.legacy { cleanup.append((legacyURL, legacy, record.isolateLegacy)) }
        for (source, identity, _) in cleanup {
            try Self.verify(source, matching: identity)
        }
        if try Identity.read(target) != record.output {
            try verifyOutput(stagedURL, record: record)
            if rename(stagedURL.path, target.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        try verifyOutput(target, record: record)
        for (source, identity, isolate) in cleanup {
            if isolate {
                try Self.quarantine(source, in: directory, folder: "quarantined-unverified-mic-parts", matching: identity)
            } else {
                try Self.unlink(source, matching: identity)
            }
        }
        try Self.unlink(stagedURL, matching: record.output)
        try Self.unlink(recordURL, matching: recordIdentity)
        return true
    }

    static func isReadable(_ url: URL) -> Bool {
        guard (try? Identity.read(url)) != nil, let file = try? AVAudioFile(forReading: url) else { return false }
        return file.length > 0
    }

    private static func outputSize(_ url: URL) throws -> (bytes: Int64, frames: Int64)? {
        guard let info = try metadata(url, type: S_IFREG), let file = try? AVAudioFile(forReading: url),
              info.st_size > 0, file.length > 0 else { return nil }
        return (info.st_size, file.length)
    }

    private func verifyOutput(_ url: URL, record: Record) throws {
        guard try Identity.read(url) == record.output, let size = try Self.outputSize(url),
              size.bytes == record.outputBytes, size.frames == record.outputFrames else {
            throw CaptureError.message("Audio commit output no longer matches its record: \(url.lastPathComponent)")
        }
    }

    static func duration(of url: URL, verifyTail: Bool = false) throws -> TimeInterval? {
        guard try Identity.read(url) != nil,
              let file = try? AVAudioFile(forReading: url), file.length > 0,
              file.processingFormat.sampleRate > 0 else { return nil }
        if verifyTail {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_024) else {
                throw CaptureError.message("Cannot allocate audio validation buffer")
            }
            file.framePosition = max(0, file.length - 1_024)
            do { try file.read(into: buffer) } catch { return nil }
            guard buffer.frameLength > 0, file.framePosition == file.length else { return nil }
        }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    static func quarantine(
        _ url: URL, in directory: URL, preservingOriginal: Bool = false,
        folder: String = "quarantined-broken-parts", matching expected: Identity? = nil
    ) throws {
        let files = FileManager.default
        guard let identity = try Identity.read(url) else { return }
        if let expected, identity != expected {
            throw CaptureError.message("Audio file changed since commit: \(url.lastPathComponent)")
        }
        let quarantine = directory.appendingPathComponent(folder, isDirectory: true)
        _ = try metadata(quarantine, type: S_IFDIR)
        try files.createDirectory(at: quarantine, withIntermediateDirectories: true)
        var destination = quarantine.appendingPathComponent(url.lastPathComponent)
        if files.fileExists(atPath: destination.path) {
            destination = quarantine.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        }
        if preservingOriginal {
            try files.linkItem(at: url, to: destination)
        } else {
            try verify(url, matching: identity)
            try files.moveItem(at: url, to: destination)
        }
    }

    static func directoryExists(_ directory: URL) throws -> Bool {
        try metadata(directory, type: S_IFDIR) != nil
    }

    private func permitsSource(_ name: String) -> Bool {
        kind.permits(name) && sourceDirectory.appendingPathComponent(name).standardizedFileURL.path != target.standardizedFileURL.path
    }

    private static func metadata(_ url: URL, type: mode_t) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            let failure = errno
            if failure == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
        }
        guard info.st_mode & S_IFMT == type else {
            throw CaptureError.message("Unexpected audio path type: \(url.lastPathComponent)")
        }
        return info
    }

    private static func verify(_ url: URL, matching expected: Identity) throws {
        if let identity = try Identity.read(url), identity != expected {
            throw CaptureError.message("Audio file changed since commit: \(url.lastPathComponent)")
        }
    }

    static func unlink(_ url: URL, matching expected: Identity) throws {
        guard let current = try Identity.read(url) else { return }
        guard current == expected else {
            throw CaptureError.message("Audio file changed since commit: \(url.lastPathComponent)")
        }
        if Darwin.unlink(url.path) != 0 {
            let failure = errno
            if failure != ENOENT { throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure)) }
        }
    }
}
