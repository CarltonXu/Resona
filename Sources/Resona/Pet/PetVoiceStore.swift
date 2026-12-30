import AVFoundation
import Foundation

/// Pet voice domain — state owner and orchestrator.
///
/// Single owner of everything voice: listening state machine,
/// microphone tap, wake spotter, command ASR capture, bubble
/// text, spoken replies. Cross-domain effects (start/stop a
/// session, detach, open windows, ask the Copilot, download
/// the wake model) are injected as `PetVoiceActions` closures
/// by the composition root — this store never reaches into
/// Session/Perception/Intelligence/Setup directly, matching
/// the blueprint's one-way dependency rule.
///
/// Privacy, stated plainly (also in settings + menu): while
/// wake listening is on, the microphone feeds only the local
/// keyword spotter; audio is consumed frame by frame, never
/// written to disk and never uploaded. Command speech is
/// transcribed locally by the existing ASR engine; only the
/// resulting text can reach the LLM, through the same 问问它
/// path and gates as typed questions.
struct PetVoiceActions {
    /// Execute a fast command; returns the short feedback
    /// line to bubble/speak, nil for silence.
    var execute: (CommandRoute) -> String?
    /// Open-question route into 问问它 (suggestion only).
    /// False when the Copilot is not configured/busy.
    var ask: (String) -> Bool
    var isRecording: () -> Bool
    var isFinalizing: () -> Bool
    var isSpeakerphoneAudioPlaying: () -> Bool = { false }
    var isChatOpen: () -> Bool
    /// Wake reaction: unhide + poke the pet.
    var reactToWake: () -> Void
    /// Installed wake-model directory, nil when not downloaded.
    var wakeModelDir: () -> String?
    /// Kick off the pinned wake-model download (SetupStore).
    var ensureWakeModel: () -> Void
}

enum PetVoiceStatus: Equatable {
    case off
    case waitingOnboarding
    case listening
    case downloadingModel
    case modelMissing
    case libraryMissing
    case unsupportedName
    case nameTooShort
    case micDenied
    /// Permission granted but the mic engine would not start
    /// (no input device / device busy). Distinct from denied
    /// so the status line can say what to actually fix —
    /// previously this read as "listening" while deaf.
    case micUnavailable
}

/// Isolated 24 Hz meter state so SwiftUI only re-renders tiny waveform/level leaves.
@MainActor
final class PetVoiceMeterState: ObservableObject {
    @Published var wakeLevel: Double = 0
    @Published var level: Double = 0
    @Published var voiceBars: [Double] = [0.14, 0.20, 0.28, 0.20, 0.14]
}

@MainActor
final class PetVoiceStore: ObservableObject {
    @Published private(set) var status: PetVoiceStatus = .off
    @Published private(set) var bubbleText: String?
    @Published private(set) var partialText: String = ""
    let meterState = PetVoiceMeterState()
    @Published private(set) var speakingMessageID: UUID?
    @Published private(set) var isSpeaking = false
    @Published private(set) var isCommandListening = false
    @Published private(set) var continuousVoiceMode = false
    /// Wake diagnostics for the settings test row: live mic
    /// level while wake-listening, frames actually received,
    /// and spotted hits. A status of .listening with zero
    /// frames is exactly the silent-deaf failure Carlton hit.
    @Published private(set) var wakeHitCount = 0
    @Published private(set) var ttsTestRunning = false
    @Published private(set) var ttsTestSuccess: Bool?
    @Published private(set) var ttsTestMessage: String = ""
    @Published private(set) var lastWakeHitAt: Date?
    @Published private(set) var micFramesReceived = 0
    @Published private(set) var micIsRunning = false
    @Published private(set) var lastWakeHit: WakeHit?

    private let settings: AppSettings
    private var actions: PetVoiceActions?
    private let wakeService = WakeWordService()
    private let speech: SpeechOutput
    private var machine = VoiceInteractionMachine()
    private var bargeInDetector = BargeInDetector()
    private var voiceMeter = PetVoiceMeter()
    private var awaitingContinuousAnswer = false
    private var continuousAutoResumeTask: Task<Void, Never>?
    private var wakeStartTask: Task<Void, Never>?

    private let micEngine = AVAudioEngine()
    private var micRunning = false
    /// True while SessionStore owns the microphone hardware tap and feeds
    /// PCM16 + RMS here, avoiding two competing AVAudioEngine input taps.
    private var externalMicActive = false

    private var commandEngine: ASREngine?
    private var commandStartTask: Task<Void, Never>?
    private var commandSettleTask: Task<Void, Never>?
    private var commandGeneration = 0
    private var commandSegments: [String] = []
    private var commandPendingAudio: [Data] = []
    private var isCommandStarting = false

    private var bubbleUntil: Date = .distantPast
    private var tickTimer: Timer?
    private var builtFor: (name: String, dir: String)?
    private var lastEnsureAt: Date = .distantPast
    private var lastInteractionAt: Date = .distantPast
    /// Settings changed mid-command-window: reconcile after
    /// the window closes instead of rebuilding under it.
    private var pendingApply = false
    /// Recently routed command utterances, kept briefly so
    /// the same words can be stripped from a live transcript.
    private var recentDropPhrases: [(phrase: String, until: Date)] = []
    /// Rolling pre-roll PCM chunks recorded while TTS is speaking so confirmed
    /// barge-in never clips the user's opening syllables.
    private var bargeInPreRoll: [(pcm: Data, at: Date)] = []
    /// Spoken TTS texts retained briefly to filter out post-playback acoustic self-echo.
    private var recentSpokenUtterances: [(text: String, until: Date)] = []

    init(settings: AppSettings) {
        self.settings = settings
        self.speech = SpeechOutput(settings: settings)
        wakeService.onWake = { [weak self] tokens, duration in
            Task { @MainActor in
                self?.wakeDetected(tokens: tokens,
                                   duration: duration)
            }
        }
        speech.onPlaybackStarted = { [weak self] in
            self?.handlePlaybackStarted()
        }
        speech.onFinished = { [weak self] in
            self?.handleSpeechFinished()
        }
    }

    func bind(actions: PetVoiceActions) {
        self.actions = actions
        applySettings()
    }

    var petName: String {
        PetNamePolicy.normalized(
            settings.petName, isChinese: settings.l10n.isChinese)
    }

    // MARK: - Settings reconciliation

    /// Reconcile listening with settings. Called by the
    /// composition root on launch and whenever name / wake
    /// toggle / onboarding / setup state changes. Idempotent:
    /// an unchanged name+model does not rebuild the spotter.
    func applySettings() {
        guard actions != nil else { return }
        if machine.isCommandListening {
            pendingApply = true
            return
        }
        guard settings.petWakeEnabled else {
            wakeStartTask?.cancel()
            wakeStartTask = nil
            machine.disable()
            wakeService.stop()
            builtFor = nil
            status = .off
            stopMicIfIdle()
            return
        }
        guard settings.hasCompletedOnboarding else {
            status = .waitingOnboarding
            return
        }
        let name = petName
        guard PetNamePolicy.isWakeable(name) else {
            wakeStartTask?.cancel()
            wakeStartTask = nil
            wakeService.stop()
            builtFor = nil
            machine.disable()
            status = .nameTooShort
            stopMicIfIdle()
            return
        }
        speech.prewarmSherpaIfNeeded()
        guard let dir = actions?.wakeModelDir() else {
            if status != .downloadingModel {
                // Default-on must be visible, not silent: say
                // the one-time model download is happening.
                showFeedback(
                    settings.l10n.t("voice.statusDownloading"),
                    speak: false)
            }
            status = .downloadingModel
            ensureWakeModelThrottled()
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) {
                [weak self] _ in
                Task { @MainActor in self?.applySettings() }
            }
            return
        default:
            wakeStartTask?.cancel()
            wakeStartTask = nil
            wakeService.stop()
            builtFor = nil
            machine.disable()
            status = .micDenied
            stopMicIfIdle()
            return
        }
        if builtFor?.name == name, builtFor?.dir == dir,
           wakeService.isRunning {
            machine.enable()
            status = startMic() ? .listening : .micUnavailable
            startTicking()
            return
        }
        let renamed = builtFor != nil && builtFor?.name != name
        wakeStartTask?.cancel()
        wakeStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.wakeService.startAsync(modelDir: dir, name: name)
                guard !Task.isCancelled else { return }
                self.builtFor = (name, dir)
                self.machine.enable()
                self.status = self.startMic() ? .listening : .micUnavailable
                self.startTicking()
                if renamed {
                    self.showFeedback(self.settings.l10n.tf(
                        "voice.renamed", name, name))
                }
            } catch is CancellationError {
                return
            } catch let error as WakeWordError {
                self.builtFor = nil
                self.machine.disable()
                switch error {
                case .libraryMissing: self.status = .libraryMissing
                case .modelMissing:
                    self.status = .modelMissing
                    self.ensureWakeModelThrottled()
                case .unsupportedName: self.status = .unsupportedName
                case .engineFailed: self.status = .modelMissing
                }
                self.stopMicIfIdle()
            } catch {
                self.status = .modelMissing
                self.stopMicIfIdle()
            }
        }
    }

    func prewarmTTS() {
        speech.prewarmSherpaIfNeeded()
    }

    /// Settings "recheck" / wake-test entry: re-run the full
    /// reconciliation (permission, model, mic) on demand.
    func recheckWake() {
        applySettings()
    }

    private func ensureWakeModelThrottled() {
        guard Date().timeIntervalSince(lastEnsureAt) > 60
        else { return }
        lastEnsureAt = Date()
        actions?.ensureWakeModel()
    }

    // MARK: - Voice input (wake / click / menu / chat mic)

    /// Continuous passive mic state (exposed read-only for cross-domain alert filtering).
    var isWakeMicRunning: Bool { micRunning }

    private func wakeDetected(tokens: String = "",
                              duration: Double = 0) {
        if externalMicActive && actions?.isSpeakerphoneAudioPlaying() == true {
            return
        }
        if isSpeaking {
            let allowWake = VoiceBargeInMode.from(settings.voiceBargeInMode) == .wakeOnly
                || continuousVoiceMode
            guard allowWake else { return }
        }
        wakeHitCount += 1
        lastWakeHitAt = Date()
        lastWakeHit = WakeHit(
            tokens: tokens, durationSeconds: duration,
            peakLevel: wakePeakLevel, at: Date())
        let now = Date().timeIntervalSince1970
        guard machine.wakeDetected(now: now) else { return }
        beginCommandWindow()
    }

    /// Click-voice entry: long-press the pet, menu item, or
    /// the chat panel's mic button. Same command window as
    /// wake, reachable with wake listening off.
    func beginVoiceInput(preRollChunks: [Data] = []) {
        continuousAutoResumeTask?.cancel()
        continuousAutoResumeTask = nil
        awaitingContinuousAnswer = false
        let now = Date().timeIntervalSince1970
        let timeout = continuousVoiceMode
            ? WakeTuning.continuousTimeoutSeconds
            : WakeTuning.commandTimeoutSeconds
        guard machine.beginCommand(now: now, timeout: timeout) else { return }
        beginCommandWindow(preRollChunks: preRollChunks)
    }

    func toggleContinuousVoiceMode() {
        if continuousVoiceMode {
            stopContinuousVoice(feedback: nil)
        } else {
            continuousVoiceMode = true
            beginVoiceInput()
        }
    }

    func stopContinuousVoice(feedback: String? = nil) {
        continuousAutoResumeTask?.cancel()
        continuousAutoResumeTask = nil
        awaitingContinuousAnswer = false
        continuousVoiceMode = false
        if isSpeaking {
            interruptSpeech()
        }
        if machine.isCommandListening {
            finishCommandWindow(text: nil, feedback: feedback)
            return
        }
        stopMicIfIdle()
        if let feedback {
            showFeedback(feedback, speak: false)
        }
    }

    func cancelVoiceInput() {
        continuousAutoResumeTask?.cancel()
        continuousAutoResumeTask = nil
        awaitingContinuousAnswer = false
        continuousVoiceMode = false
        if isSpeaking { interruptSpeech() }
        guard machine.isCommandListening else {
            stopMicIfIdle()
            return
        }
        finishCommandWindow(text: nil, feedback: nil)
    }

    private func beginCommandWindow(preRollChunks: [Data] = []) {
        interruptSpeech()
        speech.prewarmSherpaIfNeeded()
        bargeInDetector.reset()
        bargeInPreRoll.removeAll()
        lastInteractionAt = Date()
        isCommandListening = true
        partialText = ""
        commandSegments = []
        commandPendingAudio = []
        voiceMeter.reset()
        meterState.voiceBars = voiceMeter.bars
        if actions?.isChatOpen() != true {
            bubbleText = settings.l10n.t(
                continuousVoiceMode ? "voice.continuousListening" : "voice.listening")
            bubbleUntil = .distantFuture
        }
        actions?.reactToWake()
        startMic()
        startTicking()
        startCommandASR(preRollChunks: preRollChunks)
    }

    private func startCommandASR(preRollChunks: [Data] = []) {
        commandStartTask?.cancel()
        commandSettleTask?.cancel()
        commandSettleTask = nil
        commandGeneration += 1
        let generation = commandGeneration
        isCommandStarting = true
        commandPendingAudio = preRollChunks
        let settingsSnapshot = settings

        commandStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let engine = try await Task.detached(priority: .userInitiated) {
                    let eng = try ASREngineFactory.make(settings: settingsSnapshot, enableVoiceprint: false)
                    try eng.start(settings: settingsSnapshot)
                    return eng
                }.value
                guard generation == self.commandGeneration,
                      self.machine.isCommandListening,
                      !Task.isCancelled else {
                    Task.detached(priority: .utility) { engine.stop() }
                    return
                }
                engine.onPartial = { [weak self] segment in
                    Task { @MainActor in
                        guard let self,
                              generation == self.commandGeneration,
                              self.machine.isCommandListening
                        else { return }
                        let cleaned = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let combined = self.combinedCommandText(trailingPartial: cleaned)
                        if !combined.isEmpty {
                            self.commandSettleTask?.cancel()
                            self.machine.extendCommand(now: Date().timeIntervalSince1970)
                        }
                        self.partialText = combined
                    }
                }
                engine.onSegment = { [weak self] segment in
                    Task { @MainActor in
                        guard let self,
                              generation == self.commandGeneration,
                              self.machine.isCommandListening
                        else { return }
                        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        let route = CommandRouter.route(text, petName: self.petName)
                        if route.command == .stopSpeaking || route.command == .endContinuousVoice {
                            self.finishCommandWindow(text: text)
                            return
                        }
                        self.commandSegments.append(text)
                        let joined = self.combinedCommandText()
                        self.partialText = joined
                        self.machine.extendCommand(now: Date().timeIntervalSince1970)
                        self.scheduleCommandSettle(generation: generation)
                    }
                }
                self.commandEngine = engine
                self.isCommandStarting = false
                let buffered = self.commandPendingAudio
                self.commandPendingAudio = []
                for chunk in buffered {
                    engine.feed(track: .mic, pcm16: chunk)
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == self.commandGeneration else { return }
                self.isCommandStarting = false
                self.commandPendingAudio = []
                self.continuousAutoResumeTask?.cancel()
                self.continuousAutoResumeTask = nil
                self.awaitingContinuousAnswer = false
                self.continuousVoiceMode = false
                self.finishCommandWindow(
                    text: nil,
                    feedback: self.settings.l10n.t("voice.asrUnavailable"))
            }
        }
    }

    private func scheduleCommandSettle(generation: Int) {
        commandSettleTask?.cancel()
        commandSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.85))
            guard !Task.isCancelled,
                  let self,
                  generation == self.commandGeneration,
                  self.machine.isCommandListening else { return }
            let joined = self.combinedCommandText()
            self.finishCommandWindow(text: joined.isEmpty ? nil : joined)
        }
    }

    private func combinedCommandText(trailingPartial: String = "") -> String {
        let sep = settings.l10n.isChinese ? "" : " "
        var parts = commandSegments
        let tail = trailingPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            if let last = parts.last, last.contains(tail) || tail == last {
                // Already absorbed by finalized segment
            } else {
                parts.append(tail)
            }
        }
        return parts.joined(separator: sep).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Close the command window and route what was heard:
    /// fast command locally, otherwise 问问它.
    private func finishCommandWindow(text: String?,
                                     feedback: String? = nil) {
        let fallbackText = combinedCommandText(trailingPartial: partialText)
        commandStartTask?.cancel()
        commandStartTask = nil
        commandSettleTask?.cancel()
        commandSettleTask = nil
        isCommandStarting = false
        commandSegments = []
        commandPendingAudio = []
        commandGeneration += 1
        let stoppingEngine = commandEngine
        commandEngine = nil
        if let stoppingEngine {
            Task.detached(priority: .utility) { stoppingEngine.stop() }
        }
        if settings.petWakeEnabled && wakeService.isRunning {
            wakeService.resetStream()
        }
        isCommandListening = false
        partialText = ""
        meterState.level = 0
        machine.finishCommand(
            now: Date().timeIntervalSince1970,
            wakeEnabled: settings.petWakeEnabled
                && status == .listening)
        lastInteractionAt = Date()
        stopMicIfIdle()
        if pendingApply {
            pendingApply = false
            // Deferred settings reconciliation; feedback below
            // still shows after it.
            DispatchQueue.main.async { [weak self] in
                self?.applySettings()
            }
        }

        if let feedback {
            continuousVoiceMode = false
            awaitingContinuousAnswer = false
            showFeedback(feedback)
            return
        }
        let resolved = (text ?? fallbackText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolved.isEmpty else {
            if continuousVoiceMode {
                continuousVoiceMode = false
                awaitingContinuousAnswer = false
                stopMicIfIdle()
                showFeedback(settings.l10n.t("voice.continuousStandby"),
                             speak: false)
            } else {
                showFeedback(settings.l10n.t("voice.notHeard"),
                             speak: false)
            }
            return
        }
        recentDropPhrases.append(
            (resolved, Date().addingTimeInterval(30)))
        let route = CommandRouter.route(resolved, petName: petName)
        if let command = route.command {
            if command == .stopSpeaking {
                interruptSpeech()
                if continuousVoiceMode {
                    bubbleText = nil
                    scheduleContinuousResume(after: 0.45)
                } else {
                    stopMicIfIdle()
                    bubbleText = nil
                }
                return
            }
            if command == .endContinuousVoice {
                stopContinuousVoice(feedback: settings.l10n.t("voice.continuousEnded"))
                return
            }
            if let line = actions?.execute(route) {
                showFeedback(line)
            } else {
                bubbleText = nil
                if continuousVoiceMode {
                    scheduleContinuousResume(after: 0.35)
                }
            }
            return
        }
        let question = route.question.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard question.count >= 2 else {
            if continuousVoiceMode {
                scheduleContinuousResume(after: 0.3)
                showFeedback(settings.l10n.t("voice.notHeard"),
                             speak: false)
            } else {
                showFeedback(settings.l10n.t("voice.notHeard"),
                             speak: false)
            }
            return
        }
        if isRecentSelfEcho(question) {
            bubbleText = nil
            if continuousVoiceMode {
                scheduleContinuousResume(after: 0.28)
            }
            return
        }
        if actions?.ask(question) == true {
            awaitingContinuousAnswer = continuousVoiceMode
            showFeedback(settings.l10n.t("voice.questionSent"),
                         speak: false)
        } else {
            continuousVoiceMode = false
            awaitingContinuousAnswer = false
            stopMicIfIdle()
            showFeedback(
                settings.l10n.t("voice.askUnavailable"))
        }
    }

    // MARK: - Speech out

    /// Bubble + (policy permitting) spoken short feedback.
    /// The bubble always shows; speech never goes into a
    /// live recording.
    func showFeedback(_ text: String, speak: Bool = true) {
        if actions?.isChatOpen() != true {
            bubbleText = text
            bubbleUntil = Date().addingTimeInterval(4.5)
            startTicking()
        } else {
            bubbleText = nil
        }
        guard speak, shouldSpeakNow() else {
            if speak && continuousVoiceMode && !awaitingContinuousAnswer {
                scheduleContinuousResume(after: 0.5)
            }
            return
        }
        startSpeechAndMonitorBargeIn(SpeechPolicy.spokenText(text))
    }

    func testSpeechConfiguration(_ text: String) {
        guard !ttsTestRunning else { return }
        ttsTestRunning = true
        ttsTestSuccess = nil
        ttsTestMessage = ""
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.speech.testSpeak(
                SpeechPolicy.spokenText(text),
                isChinese: self.settings.l10n.isChinese
            )
            self.ttsTestRunning = false
            self.ttsTestSuccess = result.ok
            self.ttsTestMessage = result.message
            self.isSpeaking = self.speech.isSpeaking
        }
    }

    /// A 问问它 answer: bubble carries the gist beside the
    /// chat stream, TTS reads it when allowed. Skipped
    /// entirely while recording (chat stream still shows it).
    func speakAnswer(_ text: String) {
        awaitingContinuousAnswer = false
        guard shouldSpeakNow() else {
            if continuousVoiceMode {
                scheduleContinuousResume(after: 0.55)
            }
            return
        }
        if actions?.isChatOpen() != true {
            bubbleText = SpeechPolicy.spokenText(
                text, maxChars: 90)
            bubbleUntil = Date().addingTimeInterval(7)
            startTicking()
        }
        startSpeechAndMonitorBargeIn(SpeechPolicy.spokenReplyText(text, maxChars: 900))
    }

    /// Replay or stop speaking a specific message bubble from the Pet Chat UI.
    func toggleSpeakMessage(id: UUID, text: String) {
        if isSpeaking && speakingMessageID == id {
            interruptSpeech()
            return
        }
        guard !(actions?.isRecording() ?? false),
              !(actions?.isFinalizing() ?? false)
        else { return }
        let spoken = SpeechPolicy.spokenReplyText(text, maxChars: 1500)
        guard !spoken.isEmpty else { return }
        speakingMessageID = id
        startSpeechAndMonitorBargeIn(spoken)
    }

    func noteContinuousTurnFailed() {
        guard awaitingContinuousAnswer || continuousVoiceMode else { return }
        awaitingContinuousAnswer = false
        if continuousVoiceMode && !isSpeaking && !machine.isCommandListening {
            scheduleContinuousResume(after: 0.65)
        }
    }

    private func startSpeechAndMonitorBargeIn(_ spoken: String) {
        bargeInDetector.reset()
        bargeInPreRoll.removeAll()
        recordSpokenForEchoGuard(spoken, ttl: 20.0)
        speech.speak(spoken, isChinese: settings.l10n.isChinese)
        isSpeaking = speech.isSpeaking
        if isSpeaking {
            if speech.hasStartedPlayback {
                handlePlaybackStarted()
            }
            if continuousVoiceMode || settings.petWakeEnabled
                || VoiceBargeInMode.from(settings.voiceBargeInMode) == .auto {
                _ = startMic()
            }
        } else if continuousVoiceMode && !awaitingContinuousAnswer {
            scheduleContinuousResume(after: 0.4)
        }
    }

    func handlePreferredMicChanged() {
        guard micRunning, !externalMicActive else { return }
        micEngine.inputNode.removeTap(onBus: 0)
        micEngine.stop()
        micRunning = false
        micIsRunning = false
        if settings.petWakeEnabled || continuousVoiceMode || isSpeaking || machine.isCommandListening {
            _ = startMic()
        }
    }

    private func handlePlaybackStarted() {
        guard isSpeaking else { return }
        let env: BargeInEnvironment = AudioOutputRouter.isHeadphonesConnected()
            ? .headphones
            : .speakerNoAEC
        bargeInDetector.noteSpeechStarted(at: Date().timeIntervalSince1970, environment: env)
        bargeInPreRoll.removeAll()
    }

    private func handleSpeechFinished() {
        isSpeaking = false
        speakingMessageID = nil
        bargeInDetector.reset()
        bargeInPreRoll.removeAll()
        refreshSpokenEchoTailWindow(seconds: 6.0)
        stopMicIfIdle()
        if continuousVoiceMode && !machine.isCommandListening && !awaitingContinuousAnswer {
            scheduleContinuousResume(after: 0.42)
        }
    }

    private func scheduleContinuousResume(after seconds: Double) {
        continuousAutoResumeTask?.cancel()
        continuousAutoResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self,
                  self.continuousVoiceMode,
                  !self.machine.isCommandListening,
                  !self.isSpeaking,
                  !self.awaitingContinuousAnswer
            else { return }
            self.beginVoiceInput()
        }
    }

    func interruptSpeech() {
        speech.interrupt()
        isSpeaking = false
        speakingMessageID = nil
        bargeInDetector.reset()
        refreshSpokenEchoTailWindow(seconds: 6.0)
        stopMicIfIdle()
    }

    private func recordSpokenForEchoGuard(_ text: String, ttl: TimeInterval) {
        let now = Date()
        recentSpokenUtterances.removeAll { $0.until < now }
        recentSpokenUtterances.append((text: text, until: now.addingTimeInterval(ttl)))
    }

    private func refreshSpokenEchoTailWindow(seconds: TimeInterval) {
        let cutoff = Date().addingTimeInterval(seconds)
        let now = Date()
        recentSpokenUtterances = recentSpokenUtterances
            .filter { $0.until >= now }
            .map { (text: $0.text, until: min($0.until, cutoff)) }
    }

    private func isRecentSelfEcho(_ heard: String) -> Bool {
        let now = Date()
        recentSpokenUtterances.removeAll { $0.until < now }
        guard !recentSpokenUtterances.isEmpty else { return false }
        return TTSOutputEchoMatcher.isSelfEcho(
            heard: heard,
            spokenUtterances: recentSpokenUtterances.map(\.text)
        )
    }

    private func appendBargeInPreRoll(_ pcm: Data, now: Date) {
        bargeInPreRoll.append((pcm: pcm, at: now))
        let cutoff = now.addingTimeInterval(-0.55)
        bargeInPreRoll.removeAll { $0.at < cutoff }
    }

    private func snapshotAndClearBargeInPreRoll(seconds: TimeInterval) -> [Data] {
        let cutoff = Date().addingTimeInterval(-seconds)
        let slices = bargeInPreRoll.filter { $0.at >= cutoff }.map(\.pcm)
        bargeInPreRoll.removeAll()
        return slices
    }

    /// TTS toggle flipped off in settings/menu.
    func speechSettingChanged() {
        if !settings.petSpeechEnabled { interruptSpeech() }
    }

    private func shouldSpeakNow() -> Bool {
        SpeechPolicy.shouldSpeak(
            enabled: settings.petSpeechEnabled,
            isRecording: actions?.isRecording() ?? false,
            isFinalizing: actions?.isFinalizing() ?? false)
    }

    // MARK: - Transcript hygiene

    /// Strip the wake phrase (and a just-routed command
    /// utterance) from a mic transcript segment. Returns nil
    /// to drop the segment. Only active while wake listening
    /// is on or just after a voice interaction — with wake
    /// off, saying the name twice in a meeting is content.
    func stripTranscript(_ text: String) -> String? {
        let active = settings.petWakeEnabled
            || Date().timeIntervalSince(lastInteractionAt) < 30
        guard active else { return text }
        let now = Date()
        recentDropPhrases.removeAll { $0.until < now }
        return WakeStripper.strip(
            text,
            wakePhrases: WakeStripper.phrases(forName: petName),
            dropPhrases: recentDropPhrases.map(\.phrase))
    }

    // MARK: - Microphone

    /// Returns whether the mic is actually capturing. The
    /// status line must never claim "listening" on a dead
    /// engine (Carlton 2026-12-25: status said listening,
    /// wake never fired, nothing to diagnose from).
    /// Hand microphone ownership over to/from SessionStore's live capture tap.
    func setExternalMicActive(_ active: Bool) {
        guard externalMicActive != active else { return }
        externalMicActive = active
        if active {
            if micRunning {
                micEngine.inputNode.removeTap(onBus: 0)
                micEngine.stop()
                micRunning = false
            }
            micIsRunning = true
        } else {
            micIsRunning = false
            meterState.wakeLevel = 0
            if settings.petWakeEnabled && status == .listening {
                let ok = startMic()
                if !ok { status = .micUnavailable }
            }
        }
    }

    /// Receive PCM16 + RMS from SessionStore's active mic tap while sharing hardware.
    func ingestExternalMicPCM(_ pcm: Data, rms: Double) {
        guard externalMicActive else { return }
        handlePCM(pcm, rms: rms)
    }

    @discardableResult
    private func startMic() -> Bool {
        if externalMicActive {
            micIsRunning = true
            return true
        }
        if micRunning { return true }
        guard MicrophoneRecorder.hasValidDefaultInputDevice()
        else { return false }
        observeMicConfigChange()
        let input = micEngine.inputNode
        let preferredUID = settings.preferredMicUID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !preferredUID.isEmpty,
           var targetDeviceID = AudioDeviceCatalog.deviceID(forUID: preferredUID),
           let audioUnit = input.audioUnit {
            _ = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &targetDeviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0
        else { return false }
        // Thread-safe: captured and owned exclusively by the CoreAudio tap callback.
        let tapConverter = PCM16Converter()
        input.installTap(onBus: 0, bufferSize: 2048,
                         format: format) { [weak self] buffer, _ in
            guard let self,
                  let pcm = tapConverter.convert(buffer)
            else { return }
            let rms = Self.rms(buffer)
            Task { @MainActor in self.handlePCM(pcm, rms: rms) }
        }
        micEngine.prepare()
        do {
            try micEngine.start()
            micRunning = true
            micIsRunning = true
            return true
        } catch {
            input.removeTap(onBus: 0)
            if status == .listening { status = .micUnavailable }
            return false
        }
    }

    /// Headset plug/unplug or default-device switch stops
    /// AVAudioEngine silently; without this the pet stayed
    /// "listening" on a dead engine until relaunch.
    private var micConfigObserver: NSObjectProtocol?
    private func observeMicConfigChange() {
        guard micConfigObserver == nil else { return }
        micConfigObserver = NotificationCenter.default
            .addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: micEngine, queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.micRunning else { return }
                    self.micEngine.inputNode.removeTap(onBus: 0)
                    self.micEngine.stop()
                    self.micRunning = false
                    self.micIsRunning = false
                    let ok = self.startMic()
                    if self.settings.petWakeEnabled,
                       self.status == .listening
                        || self.status == .micUnavailable {
                        self.status = ok ? .listening
                                         : .micUnavailable
                    }
                }
            }
    }

    private func stopMicIfIdle() {
        let keepForBargeIn = isSpeaking
            && (settings.petWakeEnabled || VoiceBargeInMode.from(settings.voiceBargeInMode) == .auto)
        guard micRunning, !machine.isCommandListening,
              !continuousVoiceMode,
              !keepForBargeIn,
              machine.state == .off || !settings.petWakeEnabled
        else { return }
        micEngine.inputNode.removeTap(onBus: 0)
        micEngine.stop()
        micRunning = false
        micIsRunning = false
        meterState.level = 0
        meterState.wakeLevel = 0
    }

    private var framesSincePublish = 0
    private func handlePCM(_ pcm: Data, rms: Double) {
        // Publish diagnostics at ~2 Hz, not per audio buffer.
        framesSincePublish += 1
        if framesSincePublish >= 12 {
            micFramesReceived += framesSincePublish
            framesSincePublish = 0
        }
        if isSpeaking && !machine.isCommandListening && !externalMicActive {
            let bargeMode = VoiceBargeInMode.from(settings.voiceBargeInMode)
            if bargeMode == .auto {
                let nowDate = Date()
                if speech.hasStartedPlayback
                    && (bargeInDetector.phase == .monitoring || bargeInDetector.phase == .verifyingDuck) {
                    appendBargeInPreRoll(pcm, now: nowDate)
                }
                let decision = bargeInDetector.evaluate(
                    rms: rms,
                    now: nowDate.timeIntervalSince1970,
                    isOutputPausedDuringProbe: speech.isOutputPausedDuringProbe
                )
                switch decision {
                case .none:
                    break
                case .beginDuckProbe:
                    speech.setDucked(true)
                case .cancelDuckProbe:
                    speech.setDucked(false)
                case .confirmBargeIn:
                    let preRoll = snapshotAndClearBargeInPreRoll(seconds: 0.34)
                    interruptSpeech()
                    beginVoiceInput(preRollChunks: preRoll)
                    return
                }
            }
        }
        switch machine.state {
        case .wakeListening:
            if externalMicActive && actions?.isSpeakerphoneAudioPlaying() == true {
                meterState.wakeLevel = 0
                return
            }
            let wakeLvl = min(1, rms * 6)
            meterState.wakeLevel = wakeLvl
            wakePeakLevel = max(wakePeakLevel * 0.98, wakeLvl)
            feedWake(pcm, rms: rms)
        case .commandListening:
            let (meterLevel, _) = voiceMeter.hear(rms: rms)
            meterState.level = meterLevel
            meterState.voiceBars = voiceMeter.bars
            if isCommandStarting {
                commandPendingAudio.append(pcm)
                if commandPendingAudio.count > 120 {
                    commandPendingAudio.removeFirst(commandPendingAudio.count - 120)
                }
            } else {
                commandEngine?.feed(track: .mic, pcm16: pcm)
            }
        case .off, .cooldown:
            meterState.wakeLevel = 0 // consumed and dropped; nothing stored
        }
    }

    private var wakeGate = WakeVADGate()
    private var wasWakeGateOpen = false
    private var preRoll: [(pcm: Data, rms: Double, at: Date)] = []
    private var wakePeakLevel: Double = 0

    /// Wake-path preprocessing: VAD gate with pre-roll (the
    /// first syllable is never clipped, silence never reaches
    /// the spotter), smoothed AGC, DC removal on WakeWordService queue.
    private func feedWake(_ pcm: Data, rms: Double) {
        let now = Date()
        let open = wakeGate.shouldFeed(
            rms: rms, now: now.timeIntervalSince1970)
        if open {
            for frame in preRoll {
                wakeService.feedConditioned(
                    pcm16: frame.pcm, rms: frame.rms)
            }
            preRoll.removeAll()
            wakeService.feedConditioned(pcm16: pcm, rms: rms)
        } else {
            if wasWakeGateOpen {
                wakeService.resetStream()
            }
            preRoll.append((pcm, rms, now))
            let cutoff = now.addingTimeInterval(
                -WakeVADGate.preRollSeconds)
            preRoll.removeAll { $0.at < cutoff }
        }
        wasWakeGateOpen = open
    }

    /// Lift quiet-mic frames toward the level the KWS model
    /// expects (WakeGainPolicy); loud frames pass through.
    private static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0],
              buffer.frameLength > 0 else { return 0 }
        var sum = 0.0
        let frames = Int(buffer.frameLength)
        for i in 0..<frames {
            sum += Double(channel[i]) * Double(channel[i])
        }
        return sqrt(sum / Double(frames))
    }

    // MARK: - Tick (timeout / cooldown / bubble expiry)

    private func startTicking() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(
            withTimeInterval: 0.25, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let now = Date().timeIntervalSince1970
        if machine.tick(
            now: now,
            wakeEnabled: settings.petWakeEnabled
                && status == .listening) {
            // Command window timed out: route accumulated text if
            // any was heard, else close quietly.
            finishCommandWindow(text: nil)
        }
        if !machine.isCommandListening,
           bubbleText != nil, Date() >= bubbleUntil {
            bubbleText = nil
        }
        stopMicIfIdle()
        if machine.state == .off, bubbleText == nil {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }
}
