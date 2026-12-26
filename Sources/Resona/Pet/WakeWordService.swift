import CSherpa
import Foundation

/// Wake-word engine (platform layer of the pet voice domain).
///
/// Owns exactly one sherpa-onnx keyword spotter (via the
/// CSherpa shim, dlopen'ed like ASR) built for the pet's
/// current name. It does not own the microphone — PetVoiceStore
/// captures once and fans PCM here and to command ASR — and it
/// never buffers audio to disk: frames are consumed by the
/// spotter and dropped. Renaming rebuilds the spotter with the
/// new keyword; there is no keywords file to go stale.
///
/// Failure is explicit, never faked: missing native library,
/// missing model files, or a name whose sounds the Chinese
/// model cannot represent each surface as a distinct error the
/// store turns into a status line + settings guidance.
enum WakeWordError: Error, Equatable {
    case libraryMissing
    case modelMissing
    /// The name contains sounds outside the model's token
    /// set (rare characters, digits, symbols).
    case unsupportedName
    case engineFailed(String)
}

final class WakeWordService: @unchecked Sendable {
    /// Fired on the service queue when the wake phrase is
    /// spotted, with the decoded tokens + phrase duration
    /// for diagnosis (upstream exposes no trigger score);
    /// the store hops to the main actor.
    var onWake: ((_ tokens: String, _ duration: Double) -> Void)?

    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "resona.voice.kws")
    private var gainSmoother = WakeGainSmoother()

    var isRunning: Bool {
        queue.sync { handle != nil }
    }

    /// (Re)build the spotter for `name` from the model in
    /// `modelDir`. Safe to call while running (rename): the
    /// old spotter is destroyed first.
    func start(modelDir: String, name: String) throws {
        stop()
        let created = try Self.createSpotterHandle(modelDir: modelDir, name: name)
        queue.sync {
            handle = created
            gainSmoother = WakeGainSmoother()
        }
    }

    /// Off-MainActor initialization so dlopen + Zipformer loading never freezes UI.
    func startAsync(modelDir: String, name: String) async throws {
        stop()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                do {
                    let created = try Self.createSpotterHandle(modelDir: modelDir, name: name)
                    if let old = self.handle { resona_kws_destroy(old) }
                    self.handle = created
                    self.gainSmoother = WakeGainSmoother()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func createSpotterHandle(modelDir: String, name: String) throws -> OpaquePointer {
        guard let libDir = NativeASRLibrary.directory else {
            throw WakeWordError.libraryMissing
        }
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: modelDir))
            ?? []
        guard let files = WakeModelFiles.pick(names: names) else {
            throw WakeWordError.modelMissing
        }
        let keyword = try Self.keywordLine(
            name: name,
            tokensPath: modelDir + "/" + files.tokens)
        var err = [CChar](repeating: 0, count: 512)
        let created = libDir.withCString { lib in
            (modelDir + "/" + files.encoder).withCString { enc in
                (modelDir + "/" + files.decoder).withCString { dec in
                    (modelDir + "/" + files.joiner).withCString { joi in
                        (modelDir + "/" + files.tokens).withCString { tok in
                            keyword.withCString { kw in
                                resona_kws_create(
                                    lib, enc, dec, joi, tok, kw,
                                    WakeTuning.keywordsScore,
                                    WakeTuning.keywordsThreshold,
                                    &err, Int32(err.count))
                            }
                        }
                    }
                }
            }
        }
        guard let created else {
            throw WakeWordError.engineFailed(String(cString: err))
        }
        return created
    }

    /// Condition and feed 16 kHz mono PCM16 onto the KWS worker queue (off MainActor).
    func feedConditioned(pcm16: Data, rms: Double) {
        queue.async { [weak self] in
            guard let self, let handle = self.handle else { return }
            let conditioned = self.conditionPCM(pcm16, rms: rms)
            self.feedOnQueue(handle: handle, pcm16: conditioned)
        }
    }

    /// Feed raw 16 kHz mono PCM16 from the store's microphone tap.
    func feed(pcm16: Data) {
        queue.async { [weak self] in
            guard let self, let handle = self.handle else { return }
            self.feedOnQueue(handle: handle, pcm16: pcm16)
        }
    }

    func resetStream() {
        queue.async { [weak self] in
            guard let self, let handle = self.handle else { return }
            resona_kws_reset(handle)
        }
    }

    private func conditionPCM(_ pcm: Data, rms: Double) -> Data {
        let gain = gainSmoother.next(rms: rms)
        let samples = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        guard !samples.isEmpty else { return pcm }
        let mean = Double(samples.reduce(0) { $0 + Int($1) }) / Double(samples.count)
        let centered = samples.map { Int16(clamping: Int((Double($0) - mean).rounded())) }
        let scaled = WakeGainPolicy.scaled(centered, gain: gain)
        return scaled.withUnsafeBytes { Data($0) }
    }

    private func feedOnQueue(handle: OpaquePointer, pcm16: Data) {
        var tokensBuf = [CChar](repeating: 0, count: 256)
        var duration: Float = 0
        let triggered = pcm16.withUnsafeBytes { raw -> Bool in
            let samples = raw.bindMemory(to: Int16.self)
            guard let base = samples.baseAddress else {
                return false
            }
            return resona_kws_feed(
                handle, base, Int32(samples.count),
                &tokensBuf, Int32(tokensBuf.count),
                &duration) == 1
        }
        if triggered {
            self.onWake?(String(cString: tokensBuf),
                         Double(duration))
        }
    }

    func stop() {
        queue.sync {
            if let handle {
                resona_kws_destroy(handle)
                self.handle = nil
            }
        }
    }

    // MARK: - Keyword construction

    /// Keyword line for the doubled name, validated against
    /// the model's own tokens.txt so an unspottable name
    /// fails here with a clear reason instead of silently
    /// never triggering.
    static func keywordLine(name: String,
                            tokensPath: String) throws -> String {
        if let latin = PinyinKeyword.latinKeywordLine(name: name) {
            try validate(latin, tokensPath: tokensPath)
            return latin
        }
        let base = PetNamePolicy.significant(name)
        var tokens: [String] = []
        for char in base {
            if char.isASCII && char.isLetter {
                tokens.append(String(char).uppercased())
            } else if let syllable = pinyinSyllable(for: char) {
                tokens += PinyinKeyword.tokens(
                    forSyllable: syllable)
            } else {
                throw WakeWordError.unsupportedName
            }
        }
        guard tokens.count >= 2 else {
            throw WakeWordError.unsupportedName
        }
        let line = (tokens + tokens).joined(separator: " ")
            + " @" + PetNamePolicy.wakePhrase(name: name)
        try validate(line, tokensPath: tokensPath)
        return line
    }

    private static func validate(_ line: String,
                                 tokensPath: String) throws {
        guard let content = try? String(
            contentsOfFile: tokensPath, encoding: .utf8)
        else { throw WakeWordError.modelMissing }
        let known = Set(content.split(separator: "\n").compactMap {
            $0.split(separator: " ").first.map(String.init)
        })
        let tokens = line.split(separator: " ")
            .dropLast() // @surface
            .map(String.init)
        guard tokens.allSatisfy({ known.contains($0) }) else {
            throw WakeWordError.unsupportedName
        }
    }

    /// Mandarin pinyin with tone marks for one character via
    /// the system transliterator ("鸣" -> "míng"). Nil when
    /// the character has no Mandarin reading (digits, symbols,
    /// rare glyphs) — the caller reports the name unsupported
    /// rather than guessing. Polyphonic characters take the
    /// transliterator's default reading.
    static func pinyinSyllable(for char: Character) -> String? {
        let mutable = NSMutableString(string: String(char))
        CFStringTransform(mutable, nil,
                          kCFStringTransformMandarinLatin, false)
        let result = (mutable as String)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard !result.isEmpty,
              result != String(char).lowercased(),
              result.allSatisfy({ $0.isLetter })
        else { return nil }
        return result
    }
}
