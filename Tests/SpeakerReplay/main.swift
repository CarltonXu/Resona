import AVFoundation
import CSherpa
import Foundation

struct ReplayRecord: Codable {
    let start: Double
    let end: Double
    let speakerID: String
}

struct ReplayConfiguration {
    let systemThreshold: Float
    let shortThreshold: Float
    let fragmentThreshold: Float

    var fileName: String {
        let system = Int((systemThreshold * 100).rounded()).description
        let short = Int((shortThreshold * 100).rounded()).description
        let fragment = Int((fragmentThreshold * 100).rounded()).description
        return "s\(system)_t\(short)_f\(fragment).json"
    }
}

enum ReplayError: LocalizedError {
    case usage
    case outputExists(String)
    case outputCreate(String)
    case invalidAudio(String)
    case missingFile(String)
    case engine(String)
    case noSegments
    case noSpeakerWindows

    var errorDescription: String? {
        switch self {
        case .usage:
            return "usage: replay INPUT.wav OUTPUT_DIR"
        case .outputExists(let path):
            return "output directory must be new: \(path)"
        case .outputCreate(let path):
            return "cannot create output directory: \(path)"
        case .invalidAudio(let message):
            return "invalid audio: \(message)"
        case .missingFile(let path):
            return "missing required model file: \(path)"
        case .engine(let message):
            return "native engine failed: \(message)"
        case .noSegments:
            return "audio produced no final transcript segments"
        case .noSpeakerWindows:
            return "audio produced no speaker windows"
        }
    }
}

struct ReplayRMSMeter {
    private(set) var sumSquares = 0.0
    private(set) var peak = 0.0
    private(set) var sampleCount = 0

    mutating func add(_ pcm16: Data) throws {
        guard pcm16.count.isMultiple(of: MemoryLayout<Int16>.size) else {
            throw ReplayError.invalidAudio("PCM16 data has an odd byte count")
        }
        pcm16.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for sample in samples {
                let value = Double(sample) / 32768.0
                sumSquares += value * value
                peak = max(peak, abs(value))
            }
            sampleCount += samples.count
        }
    }

    var rms: Double {
        sampleCount > 0 ? sqrt(sumSquares / Double(sampleCount)) : 0
    }
}

@main
struct SpeakerReplay {
    static func main() {
        do {
            try run()
        } catch {
            fputs("replay: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func run() throws {
        guard CommandLine.arguments.count == 3 else { throw ReplayError.usage }
        let inputURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let outputURL = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: inputURL.path) else {
            throw ReplayError.missingFile(inputURL.path)
        }
        guard !fileManager.fileExists(atPath: outputURL.path) else {
            throw ReplayError.outputExists(outputURL.path)
        }
        let enrollment = try ReplayEnrollment(environment: ProcessInfo.processInfo.environment)
        do {
            try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: false)
        } catch {
            throw ReplayError.outputCreate(outputURL.path)
        }
        var completed = false
        defer {
            if !completed {
                try? fileManager.removeItem(at: outputURL)
            }
        }

        let engineRoot = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Resona/engine")
        let libDirectory = engineRoot.appendingPathComponent("native/lib")
        let modelDirectory = engineRoot.appendingPathComponent(
            "models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
        )
        let voiceprintPath = ProcessInfo.processInfo.environment["RESONA_SPEAKER_MODEL"]
            .map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? engineRoot.appendingPathComponent(
                "models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
            )
        let asrModel = modelDirectory.appendingPathComponent("model.int8.onnx")
        let tokens = modelDirectory.appendingPathComponent("tokens.txt")
        let vadModel = engineRoot.appendingPathComponent("models/silero_vad.onnx")

        for url in [libDirectory, asrModel, tokens, vadModel, voiceprintPath]
        where !fileManager.fileExists(atPath: url.path) {
            throw ReplayError.missingFile(url.path)
        }

        let audio = try AVAudioFile(forReading: inputURL, commonFormat: .pcmFormatInt16, interleaved: false)
        let format = audio.processingFormat
        guard format.sampleRate == 16_000 else {
            throw ReplayError.invalidAudio("expected 16000 Hz, got \(format.sampleRate)")
        }
        guard format.channelCount == 1 else {
            throw ReplayError.invalidAudio("expected mono, got \(format.channelCount) channels")
        }
        guard audio.length > 0, audio.length <= Int64(Int32.max) else {
            throw ReplayError.invalidAudio("empty or unsupported duration")
        }
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let handle = libDirectory.path.withCString { lib in
            asrModel.path.withCString { model in
                tokens.path.withCString { tokenPath in
                    vadModel.path.withCString { vad in
                        resona_asr_create(lib, model, tokenPath, vad, 2, &errorBuffer, Int32(errorBuffer.count))
                    }
                }
            }
        }
        guard let handle else {
            throw ReplayError.engine(String(cString: errorBuffer))
        }
        defer { resona_asr_destroy(handle) }
        guard voiceprintPath.path.withCString({ resona_asr_set_speaker_model(handle, $0, 1) == 1 }) else {
            throw ReplayError.engine("cannot initialize CAM++ speaker model")
        }
        resona_asr_set_batch_mode(handle, 1)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else {
            throw ReplayError.invalidAudio("cannot allocate PCM buffer")
        }
        let useOfflineGain = ProcessInfo.processInfo.environment["RESONA_OFFLINE_GAIN"] == "1"
        var offlineFeeder = useOfflineGain ? OfflineSystemASRFeeder() : nil
        var inputMeter = ReplayRMSMeter()
        var outputMeter = ReplayRMSMeter()
        func feed(_ pcm16: Data) throws {
            guard pcm16.count.isMultiple(of: MemoryLayout<Int16>.size) else {
                throw ReplayError.invalidAudio("PCM16 data has an odd byte count")
            }
            pcm16.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                resona_asr_feed(handle, 0, samples.baseAddress, Int32(samples.count))
            }
        }
        while audio.framePosition < audio.length {
            let count = min(1024, AVAudioFrameCount(audio.length - audio.framePosition))
            try audio.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0, let channel = buffer.int16ChannelData?.pointee else {
                throw ReplayError.invalidAudio("expected signed 16-bit PCM")
            }
            let input = Data(bytes: channel, count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
            if useOfflineGain {
                try inputMeter.add(input)
                guard let processed = offlineFeeder?.process(input) else {
                    throw ReplayError.engine("offline ASR feeder is unavailable")
                }
                for block in processed {
                    try outputMeter.add(block)
                    try feed(block)
                }
            } else {
                try feed(input)
            }
        }
        if useOfflineGain {
            guard let tail = offlineFeeder?.flush() else {
                throw ReplayError.engine("offline ASR feeder is unavailable")
            }
            for block in tail {
                try outputMeter.add(block)
                try feed(block)
            }
            guard inputMeter.sampleCount == outputMeter.sampleCount else {
                throw ReplayError.invalidAudio(
                    "offline ASR feeder sample count mismatch: input=\(inputMeter.sampleCount) output=\(outputMeter.sampleCount)"
                )
            }
            fputs(String(format: "replay: offline-gain input_rms=%.6f input_peak=%.6f input_samples=%d output_rms=%.6f output_peak=%.6f output_samples=%d\n", inputMeter.rms, inputMeter.peak, inputMeter.sampleCount, outputMeter.rms, outputMeter.peak, outputMeter.sampleCount), stderr)
        }
        resona_asr_flush(handle, 0)

        var decoded: [Segment] = []
        var windowCount = 0
        var result = ResonaSegment()
        while resona_asr_poll(handle, 0, &result) == 1 {
            defer { resona_asr_free_segment(&result) }
            guard result.is_partial == 0 else { continue }
            let start = (Double(result.start_sample) / 16_000 * 1000).rounded() / 1000
            let end = (Double(result.start_sample + Int64(result.num_samples)) / 16_000 * 1000).rounded() / 1000
            let text = (result.text.map { String(cString: $0) } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let stripped = text.components(separatedBy: CharacterSet.punctuationCharacters
                .union(.symbols)
                .union(.whitespacesAndNewlines)).joined()
            let shortHallucinations: Set<String> = ["she", "he", "the", "a", "i", "uh", "um", "oh", "ah", "you", "it", "yeah"]
            guard !stripped.isEmpty,
                  !(end - start < 0.45 && shortHallucinations.contains(stripped.lowercased())) else { continue }
            let language = result.lang.map { String(cString: $0) } ?? ""
            var embedding: [Float]?
            if let pointer = result.embedding, result.embedding_dim > 0 {
                embedding = Array(UnsafeBufferPointer(start: pointer, count: Int(result.embedding_dim)))
            } else {
                embedding = nil
            }
            var windows: [SpeakerWindow] = []
            if let pointer = result.speaker_windows, result.speaker_window_count > 0 {
                for index in 0..<Int(result.speaker_window_count) {
                    let window = pointer[index]
                    guard let vector = window.embedding, window.embedding_dim > 0 else { continue }
                    let windowStart = Double(window.start_sample) / 16_000
                    let windowEnd = Double(window.start_sample + Int64(window.num_samples)) / 16_000
                    guard windowEnd > windowStart, windowStart < end, windowEnd > start else { continue }
                    windows.append(SpeakerWindow(
                        track: .system,
                        start: windowStart,
                        end: windowEnd,
                        embedding: Array(UnsafeBufferPointer(start: vector, count: Int(window.embedding_dim)))
                    ))
                }
            }
            windowCount += windows.count
            decoded.append(Segment(
                track: .system,
                start: start,
                end: end,
                language: language,
                rawText: text,
                text: text,
                tempEmbedding: embedding,
                speakerWindows: windows
            ))
        }
        if let enrollment {
            try enrollment.writeReport(
                windows: decoded.flatMap(\.speakerWindows),
                to: outputURL.appendingPathComponent("enrollment.json")
            )
        }
        let allowEmpty = ProcessInfo.processInfo.environment["RESONA_ALLOW_EMPTY_REPLAY"] == "1"
        let fallbackCount = decoded.reduce(into: 0) { count, segment in
            if segment.speakerWindows.isEmpty { count += 1 }
        }
        if decoded.isEmpty {
            guard allowEmpty else { throw ReplayError.noSegments }
            fputs("replay: warning: no final sentences; writing empty predictions\n", stderr)
        } else if windowCount == 0 {
            guard allowEmpty else { throw ReplayError.noSpeakerWindows }
            fputs("replay: warning: no speaker windows; using segment fallback\n", stderr)
        }
        print("finals=\(decoded.count) windows=\(windowCount) fallbacks=\(fallbackCount)")

        for configuration in configurations() {
            let tracker = SessionSpeakerTracker(
                systemThreshold: configuration.systemThreshold,
                shortThreshold: configuration.shortThreshold
            )
            var transcript: [Segment] = []
            var embeddings: [UUID: [Float]] = [:]
            for source in decoded {
                var sentences = TranscriptSplitter.splitAtSpeakerChanges(
                    TranscriptSplitter.splitSentences(from: source), source: source
                )
                SpeakerTimeline.attribute(
                    source: source,
                    sentences: &sentences,
                    embeddings: &embeddings,
                    tracker: tracker,
                    profiles: [],
                    isChinese: false
                )
                transcript.append(contentsOf: sentences)
            }
            SpeakerTimeline.refine(
                segments: &transcript,
                embeddings: embeddings,
                profiles: [],
                isChinese: false,
                fragmentThreshold: configuration.fragmentThreshold
            )
            let records = transcript.map {
                ReplayRecord(
                    start: $0.start,
                    end: $0.end,
                    speakerID: $0.speakerID ?? "unknown"
                )
            }
            let data = try JSONEncoder().encode(records)
            try data.write(to: outputURL.appendingPathComponent(configuration.fileName), options: .atomic)
        }
        completed = true
    }

    private static func configurations() -> [ReplayConfiguration] {
        let thresholds: [Float] = [46, 50, 54, 58, 62, 66, 70].map { $0 / 100 }
        var result: [ReplayConfiguration] = []
        for system in thresholds {
            for short in thresholds where short <= system {
                for fragment in [Float(0.70), Float(0.80)] {
                    result.append(ReplayConfiguration(
                        systemThreshold: system,
                        shortThreshold: short,
                        fragmentThreshold: fragment
                    ))
                }
            }
        }
        return result
    }
}
