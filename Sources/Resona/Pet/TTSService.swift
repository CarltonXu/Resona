import AVFoundation
import CSherpa
import Foundation

/// Alternative spoken-reply providers (platform layer of the
/// pet voice domain). SpeechOutput owns routing + fallback;
/// this file owns the two non-system engines:
///
/// - RemoteTTSEngine: any OpenAI-compatible POST
///   /audio/speech endpoint (OpenAI, DashScope compatible
///   mode, a local server…). Text leaves the Mac only when
///   the user selected this provider; the key comes from
///   the Keychain (dedicated TTS key, or the LLM key when
///   reuse is on) and is never logged or written to disk.
/// - SherpaTTSEngine: a user-supplied sherpa-onnx VITS model
///   folder through the CSherpa dlopen shim. Fully local;
///   nothing is downloaded.
///
/// Both return ready-to-play audio Data (mp3 / wav) or nil;
/// nil always means "fall back to the system voice", never
/// silence and never a fake success.
enum RemoteTTSEngine {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    static func synthesize(
        text: String, baseURL: String, apiKey: String,
        model: String, voice: String
    ) async -> Data? {
        let endpoint = TTSPolicy.speechEndpoint(baseURL: baseURL)
        guard let url = URL(string: endpoint) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json",
                         forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)",
                             forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: TTSPolicy.speechBody(
                text: text, model: model, voice: voice))
        guard request.httpBody != nil else { return nil }
        do {
            let (data, response) = try await session.data(
                for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200, data.count > 512
            else { return nil }
            return data
        } catch {
            return nil
        }
    }
}

/// Local sherpa-onnx VITS. The engine instance is cached per
/// model folder (loading a VITS model takes ~1 s; replies
/// must not pay it every time) and generation runs on a
/// serial background queue — the C shim is not thread-safe
/// for concurrent generation on one instance.
/// Queue-serialized internally, hence @unchecked Sendable.
final class SherpaTTSEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "resona.voice.tts")
    private var handle: OpaquePointer?
    private var loadedDir: String?

    /// WAV data for `text`, or nil when the library/model is
    /// missing or generation fails (caller falls back).
    func synthesize(text: String, modelDir: String) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                continuation.resume(
                    returning: self?.generate(
                        text: text, modelDir: modelDir))
            }
        }
    }

    private func generate(text: String, modelDir: String) -> Data? {
        if loadedDir != modelDir {
            if let handle { resona_tts_destroy(handle) }
            handle = nil
            loadedDir = nil
            guard let libDir = NativeASRLibrary.directory,
                  let files = Self.modelFiles(in: modelDir)
            else { return nil }
            var err = [CChar](repeating: 0, count: 512)
            let created = libDir.withCString { lib in
                files.model.withCString { model in
                    files.tokens.withCString { tokens in
                        (files.lexicon ?? "").withCString { lex in
                            resona_tts_create(
                                lib, model, tokens,
                                files.lexicon == nil ? nil : lex,
                                &err, Int32(err.count))
                        }
                    }
                }
            }
            guard let created else { return nil }
            handle = created
            loadedDir = modelDir
        }
        guard let handle else { return nil }
        var samples: UnsafeMutablePointer<Float>?
        var count: Int32 = 0
        var sampleRate: Int32 = 0
        let ok = text.withCString { cText in
            resona_tts_generate(handle, cText, &samples, &count,
                                &sampleRate)
        }
        guard ok == 1, let samples, count > 0, sampleRate > 0
        else { return nil }
        defer { free(samples) }
        let floats = Array(
            UnsafeBufferPointer(start: samples, count: Int(count)))
        return Self.wavData(samples: floats,
                            sampleRate: Int(sampleRate))
    }

    /// VITS package layout: one .onnx (prefer a plain
    /// model.onnx / *.onnx not marked int8), tokens.txt,
    /// optional lexicon.txt.
    static func modelFiles(in dir: String)
        -> (model: String, tokens: String, lexicon: String?)? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir)
        else { return nil }
        let onnx = names.filter { $0.hasSuffix(".onnx") }.sorted()
        guard let model = onnx.first(where: { $0 == "model.onnx" })
            ?? onnx.first(where: { !$0.contains("int8") })
            ?? onnx.first,
            names.contains("tokens.txt")
        else { return nil }
        return (dir + "/" + model, dir + "/tokens.txt",
                names.contains("lexicon.txt")
                    ? dir + "/lexicon.txt" : nil)
    }

    /// 16-bit mono WAV wrapping for AVAudioPlayer.
    static func wavData(samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        let byteCount = samples.count * 2
        func append32(_ value: UInt32) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 4))
        }
        func append16(_ value: UInt16) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 2))
        }
        data.append(Data("RIFF".utf8))
        append32(UInt32(36 + byteCount))
        data.append(Data("WAVEfmt ".utf8))
        append32(16)
        append16(1) // PCM
        append16(1) // mono
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))
        append16(2)
        append16(16)
        data.append(Data("data".utf8))
        append32(UInt32(byteCount))
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            append16(UInt16(bitPattern: Int16(clamped * 32767)))
        }
        return data
    }
}

/// Plays synthesized audio data (mp3/wav) for the remote and
/// local providers; the system provider keeps using
/// AVSpeechSynthesizer in SpeechOutput.
@MainActor
final class AudioDataPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var onFinished: (() -> Void)?
    var isPlaying: Bool { player?.isPlaying ?? false }

    @discardableResult
    func play(_ data: Data) -> Bool {
        stop()
        guard let player = try? AVAudioPlayer(data: data)
        else { return false }
        player.delegate = self
        self.player = player
        return player.play()
    }

    func stop() {
        player?.stop()
        player = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(
        _ player: AVAudioPlayer, successfully flag: Bool
    ) {
        Task { @MainActor in
            self.player = nil
            self.onFinished?()
        }
    }
}
