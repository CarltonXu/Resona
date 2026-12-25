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
struct TTSProbeResult {
    let data: Data?
    let ok: Bool
    let message: String
}

/// Multi-provider remote TTS engine supporting OpenAI `/audio/speech`,
/// Xiaomi MiMo (`/chat/completions` audio), ElevenLabs, Alibaba Qwen-TTS,
/// and MiniMax T2A v2. Any failure returns nil data so `SpeechOutput` falls
/// back gracefully, while diagnostics surface in Settings testing.
enum RemoteTTSEngine {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    static func synthesize(
        provider: TTSProvider = .openai,
        text: String, baseURL: String, apiKey: String,
        model: String, voice: String,
        styleInstruction: String = "",
        speed: Double = 1.0,
        groupID: String = ""
    ) async -> Data? {
        await synthesizeDetailed(
            provider: provider,
            text: text, baseURL: baseURL, apiKey: apiKey,
            model: model, voice: voice,
            styleInstruction: styleInstruction,
            speed: speed,
            groupID: groupID
        ).data
    }

    static func synthesizeDetailed(
        provider: TTSProvider,
        text: String, baseURL: String, apiKey: String,
        model: String, voice: String,
        styleInstruction: String = "",
        speed: Double = 1.0,
        groupID: String = ""
    ) async -> TTSProbeResult {
        guard let spec = TTSPolicy.buildRequestSpec(
            provider: provider,
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            voice: voice,
            text: text,
            styleInstruction: styleInstruction,
            speed: speed,
            groupID: groupID
        ), let url = URL(string: spec.url) else {
            return TTSProbeResult(data: nil, ok: false, message: "Invalid TTS endpoint URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (k, v) in spec.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: spec.body) else {
            return TTSProbeResult(data: nil, ok: false, message: "Failed to encode TTS request")
        }
        request.httpBody = bodyData

        let startedAt = Date()
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return TTSProbeResult(data: nil, ok: false, message: "No HTTP response")
            }
            guard (200...299).contains(http.statusCode) else {
                let serverMsg = TTSPolicy.extractJSONErrorMessage(from: data)
                    ?? String(data: data.prefix(240), encoding: .utf8)
                    ?? ""
                let msg = serverMsg.isEmpty
                    ? "HTTP \(http.statusCode)"
                    : "HTTP \(http.statusCode): \(serverMsg)"
                return TTSProbeResult(data: nil, ok: false, message: msg)
            }

            let decoded = TTSPolicy.decodeAudioResponse(data: data, mode: spec.responseMode)
            var audioData = decoded.audio
            if audioData == nil, let remoteURL = decoded.remoteURL {
                let (fetched, fetchResp) = try await session.data(from: remoteURL)
                if let fHttp = fetchResp as? HTTPURLResponse,
                   (200...299).contains(fHttp.statusCode),
                   fetched.count > 64 {
                    audioData = fetched
                }
            }
            guard let finalAudio = audioData else {
                return TTSProbeResult(
                    data: nil,
                    ok: false,
                    message: decoded.errorMessage ?? "Empty audio response"
                )
            }
            let ms = Int((Date().timeIntervalSince(startedAt) * 1000).rounded())
            let kb = String(format: "%.1f KB", Double(finalAudio.count) / 1024.0)
            return TTSProbeResult(
                data: finalAudio,
                ok: true,
                message: "OK · \(voice) · \(kb) · \(ms) ms"
            )
        } catch {
            return TTSProbeResult(data: nil, ok: false, message: error.localizedDescription)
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
