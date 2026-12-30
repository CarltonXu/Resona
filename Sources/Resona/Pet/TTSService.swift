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

struct SherpaTTSFiles: Equatable {
    let resolvedDir: String
    let model: String
    let tokens: String
    let lexicon: String?
    let dataDir: String?
    let dictDir: String?
    let ruleFsts: String?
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
    private var loadedSpeakerCount: Int = 1

    deinit {
        if let handle { resona_tts_destroy(handle) }
    }

    /// WAV data for `text`, or nil when the library/model is
    /// missing or generation fails (caller falls back).
    func synthesize(text: String, modelDir: String, sid: Int = 0, speed: Double = 1.0) async -> Data? {
        await synthesizeDetailed(text: text, modelDir: modelDir, sid: sid, speed: speed).data
    }

    /// Pre-load the Sherpa VITS model off the main thread to eliminate first-turn lag.
    func prewarm(modelDir: String) {
        let trimmedDir = modelDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDir.isEmpty else { return }
        queue.async { [weak self] in
            guard let self else { return }
            _ = self.ensureLoadedHandle(modelDir: trimmedDir)
        }
    }

    func synthesizeDetailed(
        text: String,
        modelDir: String,
        sid: Int = 0,
        speed: Double = 1.0
    ) async -> TTSProbeResult {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: TTSProbeResult(
                        data: nil, ok: false, message: "Engine released"))
                    return
                }
                continuation.resume(
                    returning: self.generate(
                        text: text, modelDir: modelDir, sid: sid, speed: speed))
            }
        }
    }

    private enum LoadOutcome {
        case ready(SherpaTTSFiles)
        case failed(TTSProbeResult)
    }

    private func ensureLoadedHandle(modelDir: String) -> LoadOutcome {
        let trimmedDir = modelDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let files = Self.modelFiles(in: trimmedDir) else {
            return .failed(TTSProbeResult(
                data: nil,
                ok: false,
                message: Self.diagnoseMissingFiles(in: trimmedDir)
            ))
        }
        if loadedDir != files.resolvedDir {
            if let handle { resona_tts_destroy(handle) }
            handle = nil
            loadedDir = nil
            loadedSpeakerCount = 1
            guard let libDir = NativeASRLibrary.directory else {
                return .failed(TTSProbeResult(
                    data: nil,
                    ok: false,
                    message: "Missing sherpa-onnx runtime library (enable & install Native ASR first)"
                ))
            }
            var err = [CChar](repeating: 0, count: 512)
            let created = libDir.withCString { lib in
                files.model.withCString { model in
                    files.tokens.withCString { tokens in
                        (files.lexicon ?? "").withCString { lex in
                            (files.dataDir ?? "").withCString { dataDir in
                                (files.dictDir ?? "").withCString { dictDir in
                                    (files.ruleFsts ?? "").withCString { fsts in
                                        resona_tts_create(
                                            lib, model, tokens,
                                            files.lexicon == nil ? nil : lex,
                                            files.dataDir == nil ? nil : dataDir,
                                            files.dictDir == nil ? nil : dictDir,
                                            files.ruleFsts == nil ? nil : fsts,
                                            &err, Int32(err.count)
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
            guard let created else {
                let rawErr = String(cString: err)
                let msg = rawErr.isEmpty ? "Failed to initialize Sherpa VITS model" : rawErr
                return .failed(TTSProbeResult(data: nil, ok: false, message: msg))
            }
            handle = created
            loadedDir = files.resolvedDir
            loadedSpeakerCount = max(1, Int(resona_tts_num_speakers(created)))
        }
        return .ready(files)
    }

    private func generate(text: String, modelDir: String, sid: Int, speed: Double) -> TTSProbeResult {
        let files: SherpaTTSFiles
        switch ensureLoadedHandle(modelDir: modelDir) {
        case .ready(let f): files = f
        case .failed(let err): return err
        }
        guard let handle else {
            return TTSProbeResult(data: nil, ok: false, message: "Sherpa TTS handle unavailable")
        }

        let clampedSID = max(0, min(sid, loadedSpeakerCount - 1))
        let startedAt = Date()
        var samples: UnsafeMutablePointer<Float>?
        var count: Int32 = 0
        var sampleRate: Int32 = 0
        let ok = text.withCString { cText in
            resona_tts_generate(handle, cText, Int32(clampedSID), Float(speed), &samples, &count, &sampleRate)
        }
        guard ok == 1, let samples, count > 0, sampleRate > 0 else {
            return TTSProbeResult(
                data: nil,
                ok: false,
                message: "Sherpa synthesis returned no audio (check tokens/lexicon/espeak-ng-data compatibility)"
            )
        }
        defer { free(samples) }
        let floats = Array(UnsafeBufferPointer(start: samples, count: Int(count)))
        let wav = Self.wavData(samples: floats, sampleRate: Int(sampleRate))
        let ms = Int((Date().timeIntervalSince(startedAt) * 1000).rounded())
        let kb = String(format: "%.1f KB", Double(wav.count) / 1024.0)
        let extras = [
            files.dataDir != nil ? "espeak-ng-data" : nil,
            files.dictDir != nil ? "dict" : nil,
            files.lexicon != nil ? "lexicon" : nil,
            files.ruleFsts != nil ? "fst" : nil,
        ].compactMap { $0 }.joined(separator: "+")
        let suffix = extras.isEmpty ? "" : " · \(extras)"
        return TTSProbeResult(
            data: wav,
            ok: true,
            message: "Sherpa OK · \(sampleRate) Hz · \(kb) · \(ms) ms\(suffix)"
        )
    }

    /// VITS package layout: one .onnx (prefer `model.onnx` / non-`int8`),
    /// `tokens.txt`, optional `lexicon.txt`, `espeak-ng-data/`, `dict/`, and `.fst` rules.
    /// Also resolves one extracted subfolder if the user selects the archive's wrapper folder.
    static func modelFiles(in dir: String) -> SherpaTTSFiles? {
        if let direct = directModelFiles(in: dir) {
            return direct
        }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        let subdirs = entries.compactMap { name -> String? in
            guard !name.hasPrefix(".") else { return nil }
            let full = (dir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: full, isDirectory: &isDir) && isDir.boolValue ? full : nil
        }
        if subdirs.count == 1, let nested = directModelFiles(in: subdirs[0]) {
            return nested
        }
        return nil
    }

    private static func directModelFiles(in dir: String) -> SherpaTTSFiles? {
        let fm = FileManager.default
        var isRootDir: ObjCBool = false
        guard fm.fileExists(atPath: dir, isDirectory: &isRootDir),
              isRootDir.boolValue,
              let names = try? fm.contentsOfDirectory(atPath: dir)
        else { return nil }
        let onnx = names.filter { $0.hasSuffix(".onnx") }.sorted()
        guard let model = onnx.first(where: { $0 == "model.onnx" })
            ?? onnx.first(where: { !$0.contains("int8") })
            ?? onnx.first,
            names.contains("tokens.txt")
        else { return nil }

        let pathOf: (String) -> String = { (dir as NSString).appendingPathComponent($0) }
        var isDir: ObjCBool = false
        let dataCandidate = pathOf("espeak-ng-data")
        let dataDir = (fm.fileExists(atPath: dataCandidate, isDirectory: &isDir) && isDir.boolValue)
            ? dataCandidate : nil
        isDir = false
        let dictCandidate = pathOf("dict")
        let dictDir = (fm.fileExists(atPath: dictCandidate, isDirectory: &isDir) && isDir.boolValue)
            ? dictCandidate : nil

        let preferredFstOrder = ["phone.fst", "date.fst", "number.fst", "new_heteronym.fst"]
        let allFsts = names.filter { $0.hasSuffix(".fst") }
        let orderedFsts = preferredFstOrder.filter { allFsts.contains($0) }
            + allFsts.filter { !preferredFstOrder.contains($0) }.sorted()
        let ruleFsts = orderedFsts.isEmpty ? nil : orderedFsts.map(pathOf).joined(separator: ",")

        return SherpaTTSFiles(
            resolvedDir: dir,
            model: pathOf(model),
            tokens: pathOf("tokens.txt"),
            lexicon: names.contains("lexicon.txt") ? pathOf("lexicon.txt") : nil,
            dataDir: dataDir,
            dictDir: dictDir,
            ruleFsts: ruleFsts
        )
    }

    static func diagnoseMissingFiles(in dir: String) -> String {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard !dir.isEmpty, fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue,
              let names = try? fm.contentsOfDirectory(atPath: dir)
        else {
            return "Folder does not exist: \(dir)"
        }
        let hasOnnx = names.contains { $0.hasSuffix(".onnx") }
        let hasTokens = names.contains("tokens.txt")
        var missing: [String] = []
        if !hasOnnx { missing.append(".onnx model") }
        if !hasTokens { missing.append("tokens.txt") }
        if !missing.isEmpty {
            return "Missing \(missing.joined(separator: " & ")) in folder"
        }
        return "Invalid VITS model folder layout"
    }

    static func speakerCountHintAsync(in dir: String) async -> Int {
        await Task.detached(priority: .utility) {
            speakerCountHint(in: dir)
        }.value
    }

    static func speakerCountHint(in dir: String) -> Int {
        guard let files = modelFiles(in: dir) else { return 1 }
        if let matched = SherpaTTSPreset.allCases.first(where: {
            files.resolvedDir.hasSuffix($0.folderName)
        }) {
            return matched.speakerCount
        }
        let speakersFile = (files.resolvedDir as NSString).appendingPathComponent("speakers.txt")
        if let content = try? String(contentsOfFile: speakersFile, encoding: .utf8) {
            let lines = content.split(whereSeparator: \.isNewline).count
            if lines > 1 { return lines }
        }
        return 1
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

import CoreAudio

/// Detects whether default macOS audio output is headphones/headset (zero room bleed)
/// vs built-in/external speakers (echo will reach the microphone).
enum AudioOutputRouter {
    private static let headphonesDataSource: UInt32 = 0x6864706e // 'hdpn'
    private static let builtInSpeakerDataSource: UInt32 = 0x6973706b // 'ispk'

    static func isHeadphonesConnected() -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID
        ) == noErr, devID != kAudioObjectUnknown else {
            return false
        }

        var srcAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSource: UInt32 = 0
        var srcSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(devID, &srcAddr, 0, nil, &srcSize, &dataSource) == noErr {
            if dataSource == headphonesDataSource { return true }
            if dataSource == builtInSpeakerDataSource { return false }
        }

        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(devID, &tAddr, 0, nil, &tSize, &transport) == noErr {
            if transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE {
                let nameLower = deviceName(devID)?.lowercased() ?? ""
                let looksLikeExternalSpeaker = [
                    "speaker", "soundbar", "homepod", "jbl", "bose soundlink", "marshall", "音箱", "音响"
                ].contains { nameLower.contains($0) }
                return !looksLikeExternalSpeaker
            }
        }
        return false
    }

    private static func deviceName(_ devID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(devID, &addr, 0, nil, &size, &cfStr) == noErr,
              let name = cfStr?.takeRetainedValue()
        else { return nil }
        return name as String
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
        player.volume = 1.0
        self.player = player
        return player.play()
    }

    /// Lower playback to ~2% (-34dB) during speaker echo confirmation so room
    /// speaker bleed collapses while human speech stays audible at the mic.
    func setDucked(_ ducked: Bool) {
        player?.setVolume(ducked ? 0.02 : 1.0, fadeDuration: 0.04)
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

    nonisolated func audioPlayerDecodeErrorDidOccur(
        _ player: AVAudioPlayer, error: Error?
    ) {
        Task { @MainActor in
            self.player = nil
            self.onFinished?()
        }
    }
}
