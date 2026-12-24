import AVFoundation
import Foundation

/// Spoken replies (platform layer of the pet voice domain).
///
/// System TTS only (AVSpeechSynthesizer): no network, no
/// bundled voice model. PetVoiceStore decides *whether* to
/// speak (SpeechPolicy: toggle, never into a live recording);
/// this class only speaks, interrupts, and reports finishing.
/// A new utterance always interrupts the current one — the
/// pet never talks over itself, and wake/click interrupt via
/// `interrupt()` from the store.
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private(set) var isSpeaking = false
    /// Fired on the main actor when speech ends or is cut.
    var onFinished: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, isChinese: Bool) {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        interrupt()
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = Self.voice(isChinese: isChinese)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func interrupt() {
        guard synthesizer.isSpeaking else {
            isSpeaking = false
            return
        }
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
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
        Task { @MainActor in
            self.isSpeaking = false
            self.onFinished?()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            self.isSpeaking = false
            self.onFinished?()
        }
    }
}
