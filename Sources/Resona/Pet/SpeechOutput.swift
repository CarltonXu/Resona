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
    /// Fired on the main actor when speech ends or is cut.
    var onFinished: (() -> Void)?
    /// Bumped on every speak/interrupt so a slow remote
    /// synthesis cannot start talking after being superseded.
    private var generation = 0

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
        synthesizer.delegate = self
        player.onFinished = { [weak self] in
            self?.finish()
        }
    }

    func speak(_ text: String, isChinese: Bool) {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        interrupt()
        generation += 1
        let gen = generation
        isSpeaking = true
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
            Task { @MainActor [weak self] in
                let data = await RemoteTTSEngine.synthesize(
                    provider: provider,
                    text: trimmed, baseURL: config.baseURL,
                    apiKey: config.apiKey, model: config.model,
                    voice: config.voice,
                    styleInstruction: style,
                    speed: speed,
                    groupID: groupID)
                guard let self, gen == self.generation
                else { return }
                if let data, self.player.play(data) {
                    return
                }
                self.speakSystem(trimmed, isChinese: isChinese)
            }
        case .sherpa:
            let dir = settings.ttsSherpaModelDir
                .trimmingCharacters(in: .whitespaces)
            guard !dir.isEmpty else {
                speakSystem(trimmed, isChinese: isChinese)
                return
            }
            Task { @MainActor [weak self] in
                let data = await self?.sherpa.synthesize(
                    text: trimmed, modelDir: dir)
                guard let self, gen == self.generation
                else { return }
                if let data, self.player.play(data) {
                    return
                }
                self.speakSystem(trimmed, isChinese: isChinese)
            }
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
            if let data = await sherpa.synthesize(text: trimmed, modelDir: dir),
               gen == generation,
               player.play(data) {
                let kb = String(format: "%.1f KB", Double(data.count) / 1024.0)
                return TTSProbeResult(data: data, ok: true, message: "Sherpa OK · \(kb)")
            }
            if gen == generation { finish() }
            return TTSProbeResult(
                data: nil,
                ok: false,
                message: settings.l10n.t("voice.ttsSherpaFailed")
            )
        }
    }

    private func speakSystem(_ text: String, isChinese: Bool) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(isChinese: isChinese)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func interrupt() {
        generation += 1
        player.stop()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    private func finish() {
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
