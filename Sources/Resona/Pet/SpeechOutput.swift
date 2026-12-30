import AVFoundation
import Foundation

/// Spoken replies (platform layer of the pet voice domain).
///
/// Provider routing (Carlton 2026-12-25): system voice by
/// default; the user may plug in an OpenAI-compatible TTS
/// endpoint or a local sherpa-onnx VITS model (TTSService).
/// Any non-system failure — unconfigured, network error,
/// missing model/library — falls back to the system voice
/// for that utterance, so the pet never goes mute.
///
/// PetVoiceStore decides *whether* to speak (SpeechPolicy:
/// toggle, never into a live recording); this class only
/// speaks, interrupts, and reports finishing. A new utterance
/// always interrupts the current one — the pet never talks
/// over itself, and wake/click interrupt via `interrupt()`.
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let player = AudioDataPlayer()
    private let sherpa = SherpaTTSEngine()
    private let settings: AppSettings
    private(set) var isSpeaking = false
    /// True once audio output actually started playing through hardware
    /// (distinguishing remote/Sherpa synthesis wait from audible playback).
    private(set) var hasStartedPlayback = false
    /// True when System AVSpeechSynthesizer was paused during a speaker echo check.
    private(set) var isOutputPausedDuringProbe = false
    private var usingSystemSynthesizer = false
    /// Fired on the main actor the moment audio output physically starts.
    var onPlaybackStarted: (() -> Void)?
    /// Fired on the main actor when speech ends or is cut.
    var onFinished: (() -> Void)?
    /// Bumped on every speak/interrupt so a slow remote
    /// synthesis cannot start talking after being superseded.
    private var generation = 0
    private var speakTask: Task<Void, Never>?
    private var systemWatchdogTask: Task<Void, Never>?
    private var playContinuation: CheckedContinuation<Bool, Never>?

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
        synthesizer.delegate = self
        player.onFinished = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let cont = self.playContinuation {
                    self.playContinuation = nil
                    cont.resume(returning: true)
                } else {
                    self.finish()
                }
            }
        }
    }

    func prewarmSherpaIfNeeded() {
        guard TTSProvider.from(settings.ttsProvider) == .sherpa else { return }
        let dir = settings.ttsSherpaModelDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dir.isEmpty else { return }
        sherpa.prewarm(modelDir: dir)
    }

    func speak(_ text: String, isChinese: Bool) {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        interrupt()
        generation += 1
        let gen = generation
        isSpeaking = true
        hasStartedPlayback = false
        isOutputPausedDuringProbe = false
        usingSystemSynthesizer = false
        let provider = TTSProvider.from(settings.ttsProvider)
        switch provider {
        case .system:
            speakSystem(trimmed, isChinese: isChinese)
        case .mimo, .openai, .elevenlabs, .qwen, .minimax:
            guard let config = TTSPolicy.remoteConfig(
                provider: provider,
                reuseLLM: settings.ttsReuseLLMConfig,
                ttsBaseURL: settings.ttsBaseURL,
                ttsAPIKey: settings.ttsAPIKeyInput,
                llmBaseURL: settings.translationBaseURL,
                llmAPIKey: settings.apiKey,
                model: settings.ttsModel,
                voice: settings.ttsVoice)
            else {
                speakSystem(trimmed, isChinese: isChinese)
                return
            }
            let style = settings.ttsStyleInstruction
            let speed = settings.ttsSpeed
            let groupID = settings.ttsGroupID
            let chunks = SpeechSentenceSplitter.split(trimmed)
            speakChunks(chunks, isChinese: isChinese, gen: gen) { chunk in
                await RemoteTTSEngine.synthesize(
                    provider: provider,
                    text: chunk, baseURL: config.baseURL,
                    apiKey: config.apiKey, model: config.model,
                    voice: config.voice,
                    styleInstruction: style,
                    speed: speed,
                    groupID: groupID)
            }
        case .sherpa:
            let dir = settings.ttsSherpaModelDir
                .trimmingCharacters(in: .whitespaces)
            guard !dir.isEmpty else {
                speakSystem(trimmed, isChinese: isChinese)
                return
            }
            let speed = settings.ttsSpeed
            let sid = settings.ttsSherpaSpeakerID
            let chunks = SpeechSentenceSplitter.split(trimmed)
            speakChunks(chunks, isChinese: isChinese, gen: gen) { [weak sherpa] chunk in
                await sherpa?.synthesize(
                    text: chunk, modelDir: dir, sid: sid, speed: speed)
            }
        }
    }

    /// Pipelined sentence-by-sentence playback: pre-synthesizes sentence N+1
    /// concurrently while sentence N plays, cutting post-LLM latency drastically.
    private func speakChunks(
        _ chunks: [String],
        isChinese: Bool,
        gen: Int,
        synthesize: @escaping @Sendable (String) async -> Data?
    ) {
        guard !chunks.isEmpty else {
            finish()
            return
        }
        speakTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if gen == self.generation, self.isSpeaking, !self.usingSystemSynthesizer {
                    self.finish()
                }
            }
            var currentTask: Task<Data?, Never>? = Task {
                await synthesize(chunks[0])
            }
            for idx in chunks.indices {
                guard gen == self.generation, !Task.isCancelled else {
                    currentTask?.cancel()
                    return
                }
                let nextTask: Task<Data?, Never>? = (idx + 1 < chunks.count)
                    ? Task { await synthesize(chunks[idx + 1]) }
                    : nil
                let data = await currentTask?.value
                currentTask = nextTask
                guard gen == self.generation, !Task.isCancelled else {
                    nextTask?.cancel()
                    return
                }
                guard let data else {
                    nextTask?.cancel()
                    let remainder = chunks[idx...].joined(separator: isChinese ? "" : " ")
                    self.speakSystem(remainder, isChinese: isChinese)
                    return
                }
                let completed = await self.playChunk(data, gen: gen)
                if !completed || gen != self.generation || Task.isCancelled {
                    nextTask?.cancel()
                    return
                }
            }
            if gen == self.generation, !Task.isCancelled {
                self.finish()
            }
        }
    }

    private func playChunk(_ data: Data, gen: Int) async -> Bool {
        guard gen == generation else { return false }
        return await withCheckedContinuation { continuation in
            guard gen == self.generation, self.player.play(data) else {
                continuation.resume(returning: false)
                return
            }
            self.playContinuation = continuation
            self.usingSystemSynthesizer = false
            if !self.hasStartedPlayback {
                self.hasStartedPlayback = true
                self.onPlaybackStarted?()
            }
        }
    }

    /// Briefly suppress or duck speaker output during barge-in verification.
    func setDucked(_ ducked: Bool) {
        guard isSpeaking else { return }
        if usingSystemSynthesizer {
            if ducked {
                if !isOutputPausedDuringProbe {
                    if synthesizer.pauseSpeaking(at: .immediate) {
                        isOutputPausedDuringProbe = true
                    }
                }
            } else if isOutputPausedDuringProbe {
                isOutputPausedDuringProbe = false
                _ = synthesizer.continueSpeaking()
            }
        } else {
            isOutputPausedDuringProbe = false
            player.setDucked(ducked)
        }
    }

    /// Diagnostic test playback used from Settings so the user hears the active
    /// engine AND sees exact HTTP/model/fallback status.
    func testSpeak(_ text: String, isChinese: Bool) async -> TTSProbeResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TTSProbeResult(data: nil, ok: false, message: "Empty text")
        }
        interrupt()
        generation += 1
        let gen = generation
        isSpeaking = true
        let provider = TTSProvider.from(settings.ttsProvider)
        switch provider {
        case .system:
            speakSystem(trimmed, isChinese: isChinese)
            return TTSProbeResult(data: nil, ok: true, message: "System Voice")
        case .mimo, .openai, .elevenlabs, .qwen, .minimax:
            guard let config = TTSPolicy.remoteConfig(
                provider: provider,
                reuseLLM: settings.ttsReuseLLMConfig,
                ttsBaseURL: settings.ttsBaseURL,
                ttsAPIKey: settings.ttsAPIKeyInput,
                llmBaseURL: settings.translationBaseURL,
                llmAPIKey: settings.apiKey,
                model: settings.ttsModel,
                voice: settings.ttsVoice)
            else {
                finish()
                return TTSProbeResult(
                    data: nil,
                    ok: false,
                    message: settings.l10n.t("voice.ttsMissingEndpoint")
                )
            }
            let result = await RemoteTTSEngine.synthesizeDetailed(
                provider: provider,
                text: trimmed,
                baseURL: config.baseURL,
                apiKey: config.apiKey,
                model: config.model,
                voice: config.voice,
                styleInstruction: settings.ttsStyleInstruction,
                speed: settings.ttsSpeed,
                groupID: settings.ttsGroupID
            )
            guard gen == generation else { return result }
            if let data = result.data, player.play(data) {
                hasStartedPlayback = true
                onPlaybackStarted?()
                return result
            }
            finish()
            return result
        case .sherpa:
            let dir = settings.ttsSherpaModelDir.trimmingCharacters(in: .whitespaces)
            guard !dir.isEmpty else {
                finish()
                return TTSProbeResult(
                    data: nil,
                    ok: false,
                    message: settings.l10n.t("voice.ttsMissingSherpaDir")
                )
            }
            let result = await sherpa.synthesizeDetailed(
                text: trimmed, modelDir: dir,
                sid: settings.ttsSherpaSpeakerID, speed: settings.ttsSpeed)
            guard gen == generation else { return result }
            if let data = result.data, player.play(data) {
                hasStartedPlayback = true
                onPlaybackStarted?()
                return result
            }
            finish()
            return result
        }
    }

    private func speakSystem(_ text: String, isChinese: Bool) {
        systemWatchdogTask?.cancel()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(isChinese: isChinese)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        usingSystemSynthesizer = true
        isSpeaking = true
        let gen = generation
        let timeoutSec = min(90.0, max(10.0, Double(text.count) * 0.38 + 8.0))
        systemWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSec))
            guard !Task.isCancelled, let self,
                  self.generation == gen,
                  self.usingSystemSynthesizer,
                  self.isSpeaking,
                  !self.synthesizer.isSpeaking,
                  !self.synthesizer.isPaused
            else { return }
            self.finish()
        }
        synthesizer.speak(utterance)
    }

    func interrupt() {
        generation += 1
        speakTask?.cancel()
        speakTask = nil
        systemWatchdogTask?.cancel()
        systemWatchdogTask = nil
        if let cont = playContinuation {
            playContinuation = nil
            cont.resume(returning: false)
        }
        hasStartedPlayback = false
        isOutputPausedDuringProbe = false
        usingSystemSynthesizer = false
        player.stop()
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    private func finish() {
        systemWatchdogTask?.cancel()
        systemWatchdogTask = nil
        guard isSpeaking else { return }
        hasStartedPlayback = false
        isOutputPausedDuringProbe = false
        usingSystemSynthesizer = false
        isSpeaking = false
        onFinished?()
    }

    /// Prefer a zh-CN voice for Chinese replies (the pet's
    /// name and confirmations are Chinese-first), en-US
    /// otherwise; nil lets the system pick by content.
    private static func voice(isChinese: Bool)
        -> AVSpeechSynthesisVoice? {
        let preferred = isChinese ? ["zh-CN", "zh-TW", "zh-HK"]
                                  : ["en-US", "en-GB"]
        for language in preferred {
            if let voice = AVSpeechSynthesisVoice(
                language: language) {
                return voice
            }
        }
        return nil
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didStart utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            guard self.isSpeaking, self.usingSystemSynthesizer else { return }
            self.hasStartedPlayback = true
            self.onPlaybackStarted?()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in self.finish() }
    }
}
