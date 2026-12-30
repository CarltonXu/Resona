import AVFoundation
import Foundation

enum ASRGlossary {
    struct Pair {
        let wrong: String
        let right: String
    }

    static func loadUserRules() -> [Pair] { [] }
}

extension AppSettings {
    var activeExternalConnectorCount: Int { 0 }
}

enum CaptureError: LocalizedError, CustomStringConvertible {
    case message(String)

    var errorDescription: String? {
        if case .message(let value) = self { return value }
        return nil
    }

    var description: String { errorDescription ?? "capture error" }
}

final class MonoAudioChunkReader {
    private let file: AVAudioFile
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let ratio: Double

    init(file: AVAudioFile, targetFormat: AVAudioFormat) {
        self.file = file
        self.targetFormat = targetFormat
        if file.processingFormat != targetFormat {
            converter = AVAudioConverter(from: file.processingFormat, to: targetFormat)
            ratio = targetFormat.sampleRate / file.processingFormat.sampleRate
        } else {
            converter = nil
            ratio = 1
        }
    }

    func read(maxFrames: AVAudioFrameCount) throws -> [Float] {
        let remaining = file.length - file.framePosition
        if remaining <= 0 { return [] }
        let inputCapacity = AVAudioFrameCount(
            max(1, min(AVAudioFramePosition(Double(maxFrames) / ratio), remaining))
        )
        guard let input = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: inputCapacity
        ) else { return [] }
        try file.read(into: input, frameCount: inputCapacity)
        if input.frameLength == 0 { return [] }

        guard let converter else {
            guard let channel = input.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: channel, count: Int(input.frameLength)))
        }
        let outputCapacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(
            pcmFormat: targetFormat, frameCapacity: outputCapacity
        ) else { return [] }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        if status == .error, let conversionError { throw conversionError }
        guard let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
