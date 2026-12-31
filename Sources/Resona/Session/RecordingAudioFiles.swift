import AVFoundation
import Darwin
import Foundation

enum CaptureError: LocalizedError, CustomStringConvertible {
    case osStatus(String, OSStatus)
    case message(String)

    var description: String {
        switch self {
        case .osStatus(let step, let status):
            return "\(step) failed with OSStatus \(status)"
        case .message(let text):
            return text
        }
    }

    var errorDescription: String? { description }
}

/// Streams PCM buffers into an AAC-compressed `.m4a` file, converting sample rate
/// or channel count only when the hardware format exceeds AAC limits.
final class M4AAudioWriter {
    private let file: AVAudioFile
    private let processingFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    init(outputURL: URL, inputFormat: AVAudioFormat, bitRate: Int) throws {
        let targetChannels = AVAudioChannelCount(min(max(Int(inputFormat.channelCount), 1), 2))
        let targetRate = Self.aacSampleRate(for: inputFormat.sampleRate)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: targetRate,
            AVNumberOfChannelsKey: Int(targetChannels),
            AVEncoderBitRateKey: bitRate,
        ]
        if let configured = try? AVAudioFile(
            forWriting: outputURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ) {
            self.file = configured
        } else {
            // Fallback without explicit bit rate if the CoreAudio AAC encoder
            // rejects the bitRate for this hardware format.
            settings.removeValue(forKey: AVEncoderBitRateKey)
            self.file = try AVAudioFile(
                forWriting: outputURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        }
        self.processingFormat = file.processingFormat
        if inputFormat != processingFormat {
            self.converter = AVAudioConverter(from: inputFormat, to: processingFormat)
        }
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        if buffer.format == processingFormat {
            try file.write(from: buffer)
            return
        }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: processingFormat)
        }
        guard let converter else { throw CaptureError.message("Cannot create AAC input converter") }
        let ratio = processingFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 256
        guard let converted = AVAudioPCMBuffer(
            pcmFormat: processingFormat,
            frameCapacity: capacity
        ) else { throw CaptureError.message("Cannot allocate AAC input conversion buffer") }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard status != .error, converted.frameLength > 0 else {
            throw CaptureError.message("AAC input conversion produced no audio")
        }
        try file.write(from: converted)
    }

    private static func aacSampleRate(for sampleRate: Double) -> Double {
        let rounded = Int(sampleRate.rounded())
        if rounded == 44100 || rounded == 88200 || rounded == 176400 {
            return 44100
        }
        return 48000
    }
}

enum AudioBufferHelpers {
    static func makeSilenceBuffer(format: AVAudioFormat, frameCount: Int) -> AVAudioPCMBuffer? {
        let clampedFrames = min(max(frameCount, 1), Int(format.sampleRate * 3.0))
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(clampedFrames)
        ) else { return nil }
        buffer.frameLength = AVAudioFrameCount(clampedFrames)
        let channels = Int(format.channelCount)
        if let floatData = buffer.floatChannelData {
            let bytes = clampedFrames * MemoryLayout<Float>.size
            for ch in 0..<channels {
                memset(floatData[ch], 0, bytes)
            }
        } else if let intData = buffer.int16ChannelData {
            let bytes = clampedFrames * MemoryLayout<Int16>.size
            for ch in 0..<channels {
                memset(intData[ch], 0, bytes)
            }
        }
        return buffer
    }
}

/// Rolling 30s `.m4a` checkpoint writer that seals closed MP4 chunks (`moov` atom committed
/// every 30s) inside `<recordingDir>/.checkpoints/`, preventing total audio loss on `SIGKILL`.
final class CheckpointM4AAudioWriter {
    private let checkpointsDir: URL
    private let prefix: String
    private let inputFormat: AVAudioFormat
    private let bitRate: Int
    private var chunkIndex = 0
    private var framesInCurrentChunk: AVAudioFrameCount = 0
    private var currentWriter: M4AAudioWriter?

    init(targetOutputURL: URL, inputFormat: AVAudioFormat, bitRate: Int) throws {
        let recordingDir = targetOutputURL.deletingLastPathComponent()
        self.checkpointsDir = RollingCheckpointPolicy.checkpointDirectory(in: recordingDir)
        self.prefix = targetOutputURL.deletingPathExtension().lastPathComponent
        self.inputFormat = inputFormat
        self.bitRate = bitRate
        try FileManager.default.createDirectory(at: checkpointsDir, withIntermediateDirectories: true)
        try openNextChunk()
    }

    private func openNextChunk() throws {
        try FileManager.default.createDirectory(at: checkpointsDir, withIntermediateDirectories: true)
        let filename = RollingCheckpointPolicy.chunkFilename(prefix: prefix, index: chunkIndex)
        let url = checkpointsDir.appendingPathComponent(filename)
        currentWriter = try M4AAudioWriter(outputURL: url, inputFormat: inputFormat, bitRate: bitRate)
        framesInCurrentChunk = 0
        chunkIndex += 1
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        if currentWriter == nil {
            try openNextChunk()
        }
        try currentWriter?.write(buffer)
        framesInCurrentChunk += buffer.frameLength
        let maxFrames = AVAudioFrameCount(max(1.0, buffer.format.sampleRate) * RollingCheckpointPolicy.segmentDurationSeconds)
        if framesInCurrentChunk >= maxFrames {
            // Release AVAudioFile to flush MP4 moov atom safely to disk every 30s.
            currentWriter = nil
            framesInCurrentChunk = 0
        }
    }

    /// Consolidate all valid closed checkpoint files for `prefix` into `targetOutputURL`.
    /// Removes the checkpoint chunks (and `.checkpoints` dir when empty).
    static func finalizeCheckpoints(
        in recordingDirectory: URL,
        prefix: String,
        into targetOutputURL: URL,
        quarantineCorrupted: Bool = false
    ) throws -> Bool {
        let fm = FileManager.default
        guard !prefix.isEmpty, !prefix.contains("/") else {
            throw CaptureError.message("Invalid checkpoint prefix")
        }
        let ckptDir = RollingCheckpointPolicy.checkpointDirectory(in: recordingDirectory)
        let kind = AudioFileCommit.Kind.checkpoints(prefix: prefix)
        let commit = AudioFileCommit(target: targetOutputURL, sourceDirectory: ckptDir, kind: kind)
        let resumed = try commit.resume()
        let names = try AudioFileCommit.directoryExists(ckptDir) ? fm.contentsOfDirectory(atPath: ckptDir.path) : []
        let sortedNames = RollingCheckpointPolicy.sortedChunkFilenames(names, prefix: prefix).filter { kind.permits($0) }
        let legacy = commit.legacyURL
        let hasLegacy = try legacy.standardizedFileURL.path != targetOutputURL.standardizedFileURL.path
            && AudioFileCommit.Identity.read(legacy) != nil
        if sortedNames.isEmpty, !hasLegacy {
            if resumed { try removeEmptyCheckpointDirectory(ckptDir) }
            return resumed
        }

        var healthy: [URL] = []
        var broken: [String] = []
        var sourceDuration: TimeInterval = 0
        let targetIdentity = try AudioFileCommit.Identity.read(targetOutputURL)
        for name in sortedNames {
            let url = ckptDir.appendingPathComponent(name)
            guard try AudioFileCommit.Identity.read(url) != nil else { continue }
            if let duration = try AudioFileCommit.duration(of: url) {
                healthy.append(url)
                sourceDuration += duration
            } else {
                try AudioFileCommit.quarantine(url, in: recordingDirectory)
                broken.append(name)
            }
        }
        let legacyDuration = hasLegacy ? try AudioFileCommit.duration(of: legacy, verifyTail: true) : nil
        if hasLegacy, legacyDuration == nil {
            try AudioFileCommit.quarantine(legacy, in: recordingDirectory)
            broken.append(legacy.lastPathComponent)
        }

        let targetIsComplete = AudioFileCommit.isReadable(targetOutputURL)
        if targetIsComplete {
            for chunk in healthy {
                try AudioFileCommit.quarantine(chunk, in: recordingDirectory, folder: "quarantined-unverified-checkpoints")
            }
            if legacyDuration != nil {
                try AudioFileCommit.quarantine(legacy, in: recordingDirectory, folder: "quarantined-unverified-checkpoints")
            }
        } else if let legacyDuration, legacyDuration >= sourceDuration {
            if targetIdentity != nil {
                try AudioFileCommit.quarantine(targetOutputURL, in: recordingDirectory, preservingOriginal: true)
            }
            try commit.prepare(removing: [], removeLegacy: true) { staged in
                try fm.linkItem(at: legacy, to: staged)
            }
            try commit.resume()
            for chunk in healthy {
                try AudioFileCommit.quarantine(chunk, in: recordingDirectory, folder: "quarantined-unverified-checkpoints")
            }
        } else if let first = healthy.first {
            if targetIdentity != nil {
                try AudioFileCommit.quarantine(targetOutputURL, in: recordingDirectory, preservingOriginal: true)
            }
            try commit.prepare(removing: healthy) { staged in
                if healthy.count == 1 {
                    try fm.linkItem(at: first, to: staged)
                } else {
                    try MicPartMerger.merge(parts: healthy, into: staged)
                }
            }
            try commit.resume()
            if legacyDuration != nil {
                try AudioFileCommit.quarantine(legacy, in: recordingDirectory, folder: "quarantined-unverified-checkpoints")
            }
        }

        try removeEmptyCheckpointDirectory(ckptDir)
        let hasOutput = AudioFileCommit.isReadable(targetOutputURL)
        if !broken.isEmpty, !quarantineCorrupted || (hasLegacy && !hasOutput) {
            throw CaptureError.message("Unreadable audio checkpoints were quarantined: \(broken.joined(separator: ", "))")
        }
        return hasOutput
    }

    private static func removeEmptyCheckpointDirectory(_ directory: URL) throws {
        if try AudioFileCommit.directoryExists(directory), rmdir(directory.path) != 0 {
            let failure = errno
            if failure != ENOTEMPTY, failure != ENOENT {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
            }
        }
    }
}

/// Streams an AVAudioFile in fixed-size mono Float32 chunks at `targetFormat`
/// (handling channel downmix and sample-rate conversion when needed).
final class MonoAudioChunkReader {
    private let file: AVAudioFile
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let ratio: Double

    init(file: AVAudioFile, targetFormat: AVAudioFormat) {
        self.file = file
        self.targetFormat = targetFormat
        if file.processingFormat != targetFormat {
            self.converter = AVAudioConverter(from: file.processingFormat, to: targetFormat)
            self.ratio = targetFormat.sampleRate / file.processingFormat.sampleRate
        } else {
            self.converter = nil
            self.ratio = 1.0
        }
    }

    func read(maxFrames: AVAudioFrameCount) throws -> [Float] {
        let remaining = file.length - file.framePosition
        if remaining <= 0 { return [] }

        let inputCapacity = AVAudioFrameCount(
            max(1, min(AVAudioFramePosition(Double(maxFrames) / ratio), remaining))
        )
        guard let inBuffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: inputCapacity
        ) else { return [] }
        try file.read(into: inBuffer, frameCount: inputCapacity)
        if inBuffer.frameLength == 0 { return [] }

        guard let converter else {
            guard let ch = inBuffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: ch, count: Int(inBuffer.frameLength)))
        }

        let outCapacity = AVAudioFrameCount(Double(inBuffer.frameLength) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat, frameCapacity: outCapacity
        ) else { return [] }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inBuffer
        }
        if let error { throw error }
        guard status != .error, outBuffer.frameLength > 0,
              let ch = outBuffer.floatChannelData?[0]
        else { return [] }
        return Array(UnsafeBufferPointer(start: ch, count: Int(outBuffer.frameLength)))
    }
}

/// Merges mic part files (device recovery segments) into one
/// mic.m4a by decoding and re-encoding once. Parts may differ in
/// sample rate / channel count (headset vs built-in mic); the
/// writer's converter absorbs that. Synchronous and CPU-bound —
/// call off the main actor for long recordings.
enum MicPartMerger {
    struct TimedPart {
        let url: URL
        let startOffset: TimeInterval
    }

    static func finalize(timedParts: [TimedPart], into target: URL) throws {
        let fm = FileManager.default
        let directory = target.deletingLastPathComponent()
        let commit = AudioFileCommit(target: target, sourceDirectory: directory, kind: .micParts)
        if try commit.resume() { return }

        let legacy = commit.legacyURL
        let targetPath = target.standardizedFileURL.path
        let targetIdentity = try AudioFileCommit.Identity.read(target)
        let legacyIdentity = try AudioFileCommit.Identity.read(legacy)
        let targetIsReadable = AudioFileCommit.isReadable(target)
        let legacyDuration = try AudioFileCommit.duration(of: legacy, verifyTail: true)
        if legacyDuration == nil, legacyIdentity != nil {
            try AudioFileCommit.quarantine(legacy, in: directory)
        }

        var healthy: [TimedPart] = []
        var seen: Set<String> = []
        for part in timedParts {
            let path = part.url.standardizedFileURL.path
            guard path != legacy.standardizedFileURL.path, seen.insert(path).inserted else { continue }
            if path == targetPath {
                if targetIsReadable { healthy.append(part) }
            } else {
                guard part.url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
                      AudioFileCommit.Kind.micParts.permits(part.url.lastPathComponent) else {
                    throw CaptureError.message("Invalid mic part: \(part.url.lastPathComponent)")
                }
                if try AudioFileCommit.Identity.read(part.url) != nil {
                    if AudioFileCommit.isReadable(part.url) {
                        healthy.append(part)
                    } else {
                        try AudioFileCommit.quarantine(part.url, in: directory)
                    }
                }
            }
        }
        if targetIsReadable, !seen.contains(targetPath) {
            healthy.insert(TimedPart(url: target, startOffset: 0), at: 0)
        }
        let partsToRemove = healthy.map(\.url).filter { $0.standardizedFileURL.path != targetPath }
        var sourceDuration: TimeInterval = 0
        for part in healthy {
            if healthy.count > 1, part.startOffset - sourceDuration > 0.05 {
                sourceDuration += min(part.startOffset - sourceDuration, 300)
            }
            if let duration = try AudioFileCommit.duration(of: part.url) { sourceDuration += duration }
        }
        let recoverLegacy = !targetIsReadable && legacyDuration.map { $0 >= sourceDuration } == true
        guard recoverLegacy || !partsToRemove.isEmpty else {
            if targetIsReadable, legacyDuration != nil {
                try AudioFileCommit.quarantine(legacy, in: directory, folder: "quarantined-unverified-mic-parts")
            }
            return
        }
        if !targetIsReadable, targetIdentity != nil {
            try AudioFileCommit.quarantine(target, in: directory, preservingOriginal: true)
        }
        try commit.prepare(removing: recoverLegacy ? [] : partsToRemove,
                           isolating: recoverLegacy ? partsToRemove : [], removeLegacy: recoverLegacy,
                           isolateLegacy: !recoverLegacy && legacyDuration != nil) { staged in
            if recoverLegacy {
                try fm.linkItem(at: legacy, to: staged)
            } else if healthy.count == 1, let sole = healthy.first {
                try fm.linkItem(at: sole.url, to: staged)
            } else {
                try merge(timedParts: healthy, into: staged)
            }
        }
        try commit.resume()
    }

    static func merge(parts: [URL], into outputURL: URL) throws {
        let timed = parts.map { TimedPart(url: $0, startOffset: -1) }
        try merge(timedParts: timed, into: outputURL)
    }

    /// Merge hardware-switched mic parts while inserting digital silence across
    /// positive wall-clock gaps so mic & system tracks stay sample-synchronized.
    static func merge(timedParts: [TimedPart], into outputURL: URL) throws {
        guard let first = timedParts.first else { return }
        let firstFile = try AVAudioFile(forReading: first.url)
        let targetFormat = firstFile.processingFormat
        let writer = try M4AAudioWriter(
            outputURL: outputURL,
            inputFormat: targetFormat,
            bitRate: targetFormat.channelCount > 1 ? 96_000 : 64_000)
        var writtenSeconds: TimeInterval = 0

        for part in timedParts {
            if part.startOffset >= 0 {
                let gap = min(part.startOffset - writtenSeconds, 300.0)
                if gap > 0.05 {
                    let rate = targetFormat.sampleRate
                    var remainingFrames = Int64(gap * rate)
                    let blockFrames = AVAudioFrameCount(max(512, Int(rate * 0.5)))
                    guard let silentBuffer = AudioBufferHelpers.makeSilenceBuffer(
                        format: targetFormat, frameCount: Int(blockFrames)
                    ) else { throw CaptureError.message("Cannot allocate mic gap buffer") }
                    while remainingFrames > 0 {
                        let step = AVAudioFrameCount(min(Int64(blockFrames), remainingFrames))
                        silentBuffer.frameLength = step
                        try writer.write(silentBuffer)
                        remainingFrames -= Int64(step)
                    }
                    writtenSeconds += gap
                }
            }
            let file = try AVAudioFile(forReading: part.url)
            let format = file.processingFormat
            let chunkFrames = AVAudioFrameCount(format.sampleRate)
            var fileFrames: AVAudioFramePosition = 0
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: chunkFrames) else {
                    throw CaptureError.message("Cannot allocate mic part decode buffer")
                }
                try file.read(into: buffer, frameCount: chunkFrames)
                guard buffer.frameLength > 0 else {
                    throw CaptureError.message("Unexpected end of mic part: \(part.url.lastPathComponent)")
                }
                try writer.write(buffer)
                fileFrames += AVAudioFramePosition(buffer.frameLength)
            }
            if format.sampleRate > 0 {
                writtenSeconds += Double(fileFrames) / format.sampleRate
            }
        }
    }
}
