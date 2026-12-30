import AVFoundation
import Darwin
import Foundation

enum RecordingStability {
    static let files = FileManager.default
    static let rate = 48_000
    static let block = 4_096
    static let segment = ((Int(Double(rate) * RollingCheckpointPolicy.segmentDurationSeconds) + block - 1) / block) * block
    static let crashFrames = segment * 2 + 2 * rate

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Span {
        let frames: Int
        let tone: Int
    }

    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message: message) }
    }

    static func expectFailure(_ message: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw Failure(message: message)
    }

    static func folder(_ name: String, in root: URL) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func format(channels: AVAudioChannelCount = 1, sampleRate: Int = rate) -> AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: channels)!
    }

    static func spans(frames: Int, markTail: Bool) -> [Span] {
        let tailStart = markTail ? max(0, frames - rate / 2) : frames
        var result: [Span] = []
        var start = 0
        while start < frames {
            let index = start / segment
            let boundary = min((index + 1) * segment, start < tailStart ? tailStart : frames)
            result.append(Span(frames: boundary - start, tone: start >= tailStart ? 1_900 : 220 + (index % 19) * 75))
            start = boundary
        }
        if markTail, result.count >= 2, result[result.count - 2].tone == result.last?.tone {
            let last = result.removeLast()
            let previous = result.removeLast()
            result.append(Span(frames: previous.frames + last.frames, tone: last.tone))
        }
        return result
    }

    static func synthesize(_ spans: [Span], format: AVAudioFormat, write: (AVAudioPCMBuffer) throws -> Void) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)),
              let channels = buffer.floatChannelData else {
            throw Failure(message: "Cannot allocate synthetic PCM")
        }
        let sampleRate = Int(format.sampleRate)
        var buffered = 0
        for span in spans {
            let period = sampleRate / gcd(sampleRate, span.tone)
            let wave = (0..<period).map { frame in
                Float(0.35 * sin(2 * .pi * Double(frame * span.tone) / Double(sampleRate)))
            }
            var cursor = 0
            while cursor < span.frames {
                let phase = cursor % period
                let count = min(period - phase, block - buffered, span.frames - cursor)
                wave.withUnsafeBufferPointer { samples in
                    for channel in 0..<Int(format.channelCount) {
                        channels[channel].advanced(by: buffered).update(from: samples.baseAddress!.advanced(by: phase), count: count)
                    }
                }
                buffered += count
                cursor += count
                if buffered == block {
                    buffer.frameLength = AVAudioFrameCount(buffered)
                    try write(buffer)
                    buffered = 0
                }
            }
        }
        if buffered > 0 {
            buffer.frameLength = AVAudioFrameCount(buffered)
            try write(buffer)
        }
    }

    static func gcd(_ lhs: Int, _ rhs: Int) -> Int {
        rhs == 0 ? lhs : gcd(rhs, lhs % rhs)
    }

    static func writeRolling(_ spans: [Span], to output: URL, channels: AVAudioChannelCount, crash: Bool = false) throws {
        let input = format(channels: channels)
        let writer = try CheckpointM4AAudioWriter(targetOutputURL: output, inputFormat: input, bitRate: channels == 1 ? 64_000 : 96_000)
        try synthesize(spans, format: input, write: writer.write)
        if crash {
            withExtendedLifetime(writer) { _ = kill(getpid(), SIGKILL) }
            throw Failure(message: "Crash worker survived SIGKILL")
        }
    }

    static func fixture(_ output: URL, _ spans: [Span], sampleRate: Int = rate) throws {
        let input = format(sampleRate: sampleRate)
        let writer = try M4AAudioWriter(outputURL: output, inputFormat: input, bitRate: 64_000)
        try synthesize(spans, format: input, write: writer.write)
    }

    static func verify(_ url: URL, spans: [Span], channels: AVAudioChannelCount = 1, tolerance: Int = 0) throws {
        let file = try AVAudioFile(forReading: url)
        let expected = spans.reduce(0) { $0 + $1.frames }
        let context = url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
        try expect(file.fileFormat.sampleRate == Double(rate) && file.fileFormat.channelCount == channels, "\(context): wrong format")
        try expect(abs(Int(file.length) - expected) <= tolerance, "\(context): header frames \(file.length), expected \(expected) ± \(tolerance)")
        let reader = MonoAudioChunkReader(file: file, targetFormat: format())
        var probes: [(range: Range<Int>, tone: Int)] = []
        var start = 0
        for span in spans {
            if span.frames > block * 2 {
                let end = start + span.frames - 512 - tolerance
                probes.append((end - block..<end, span.tone))
            }
            start += span.frames
        }
        var position = 0
        var probeIndex = 0
        var probeSamples: [Float] = []
        while true {
            let samples = try reader.read(maxFrames: 65_536)
            if samples.isEmpty { break }
            let end = position + samples.count
            while probeIndex < probes.count, probes[probeIndex].range.lowerBound < end {
                let probe = probes[probeIndex]
                let lower = max(position, probe.range.lowerBound) - position
                let upper = min(end, probe.range.upperBound) - position
                probeSamples.append(contentsOf: samples[lower..<upper])
                if probe.range.upperBound > end { break }
                let energy = probeSamples.reduce(Float.zero) { $0 + $1 * $1 } / Float(block)
                let crossings = zip(probeSamples, probeSamples.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
                let expectedCrossings = Double(probe.tone * block) / Double(rate)
                try expect(probeSamples.count == block && energy.isFinite, "\(context): incomplete probe at \(probe.range)")
                try expect(probe.tone == 0 ? energy < 0.001 : energy > 0.01 && abs(Double(crossings) - expectedCrossings) < 3,
                           "\(context): invalid tone/silence at \(probe.range), energy \(energy), crossings \(crossings), expected \(expectedCrossings)")
                probeIndex += 1
                probeSamples.removeAll(keepingCapacity: true)
            }
            position = end
        }
        try expect(position == file.length && probeIndex == probes.count, "\(context): unexpected decoded EOF at \(position)/\(file.length) frames")
        try expect(try reader.read(maxFrames: 256).isEmpty, "\(context): EOF did not hold")
    }

    static func normalStop(in root: URL, seconds: Int) throws {
        let directory = try folder("normal", in: root)
        let output = directory.appendingPathComponent("system.m4a")
        let input = spans(frames: seconds * rate, markTail: true)
        print("Normal stop: generating \(seconds)s of synthetic stereo PCM", to: &standardError)
        try writeRolling(input, to: output, channels: 2)
        print("Normal stop: finalizing checkpoints", to: &standardError)
        try expect(try CheckpointM4AAudioWriter.finalizeCheckpoints(in: directory, prefix: "system", into: output), "No normal output")
        print("Normal stop: decoding and verifying output", to: &standardError)
        try verify(output, spans: input, channels: 2)
        try expect(!files.fileExists(atPath: RollingCheckpointPolicy.checkpointDirectory(in: directory).path), "Normal checkpoints not cleaned")
    }

    static func crashRecovery(in root: URL) throws {
        let directory = try folder("crash", in: root)
        let output = directory.appendingPathComponent("mic.m4a")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--crash-writer", output.path]
        try child.run()
        child.waitUntilExit()
        try expect(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Writer did not terminate via SIGKILL")
        let checkpoints = RollingCheckpointPolicy.checkpointDirectory(in: directory)
        try expect(try files.contentsOfDirectory(atPath: checkpoints.path).count == 3, "Expected two sealed checkpoints and an open tail")
        try expect(try CheckpointM4AAudioWriter.finalizeCheckpoints(in: directory, prefix: "mic", into: output, quarantineCorrupted: true), "No crash recovery output")
        try verify(output, spans: spans(frames: segment * 2, markTail: false))
        let quarantine = directory.appendingPathComponent("quarantined-broken-parts")
        try expect(try files.contentsOfDirectory(atPath: quarantine.path) == [RollingCheckpointPolicy.chunkFilename(prefix: "mic", index: 2)], "Unsealed tail was not quarantined")
    }

    struct StandardError: TextOutputStream {
        mutating func write(_ string: String) { FileHandle.standardError.write(Data(string.utf8)) }
    }
    static var standardError = StandardError()

    @main
    struct Runner {
        static func main() {
            do {
                let started = ProcessInfo.processInfo.systemUptime
                if CommandLine.arguments[1] == "--crash-writer" {
                    try writeRolling(spans(frames: crashFrames, markTail: true), to: URL(fileURLWithPath: CommandLine.arguments[2]), channels: 1, crash: true)
                    return
                }
                let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
                let value = ProcessInfo.processInfo.environment["RECORDING_STABILITY_SECONDS"] ?? "65"
                guard let seconds = Int(value), (1...86_400).contains(seconds) else {
                    throw Failure(message: "RECORDING_STABILITY_SECONDS must be an integer in 1...86400")
                }
                try commitTests(in: root)
                try crashRecovery(in: root)
                try normalStop(in: root, seconds: seconds)
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                print("PASS: atomic audio commit, SIGKILL recovery, \(seconds)s normal stop and decoded tail (\(String(format: "%.1f", elapsed))s wall time)")
            } catch {
                print("FAIL: \(error.localizedDescription)", to: &standardError)
                exit(EXIT_FAILURE)
            }
        }
    }
}
