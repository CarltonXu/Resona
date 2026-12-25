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
    var execute: (PetCommand) -> String?
    /// Open-question route into 问问它 (suggestion only).
    /// False when the Copilot is not configured/busy.
    var ask: (String) -> Bool
    var isRecording: () -> Bool
    var isFinalizing: () -> Bool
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

@MainActor
final class PetVoiceStore: ObservableObject {
    @Published private(set) var status: PetVoiceStatus = .off
    @Published private(set) var bubbleText: String?
    @Published private(set) var partialText: String = ""
    @Published private(set) var level: Double = 0
    @Published private(set) var voiceBars: [Double] = [0.16, 0.28, 0.42, 0.28, 0.16]
    @Published private(set) var speakingMessageID: UUID?
    @Published private(set) var isSpeaking = false
    @Published private(set) var isCommandListening = false
    @Published private(set) var continuousVoiceMode = false
    /// Wake diagnostics for the settings test row: live mic
    /// level while wake-listening, frames actually received,
    /// and spotted hits. A status of .listening with zero
    /// frames is exactly the silent-deaf failure Carlton hit.
    @Published private(set) var wakeLevel: Double = 0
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

    private let micEngine = AVAudioEngine()
    private var micRunning = false
    /// True while SessionStore owns the microphone hardware tap and feeds
    /// PCM16 + RMS here, avoiding two competing AVAudioEngine input taps.
    private var externalMicActive = false
    private var converter = PCM16Converter()

    private var commandEngine: ASREngine?
    private var commandGeneration = 0
    private var commandFinalText: String?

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
            wakeService.stop()
            builtFor = nil
            machine.disable()
            status = .nameTooShort
            stopMicIfIdle()
            return
        }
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
        do {
            try wakeService.start(modelDir: dir, name: name)
            builtFor = (name, dir)
            machine.enable()
            status = startMic() ? .listening : .micUnavailable
            startTicking()
            if renamed {
                showFeedback(settings.l10n.tf(
                    "voice.renamed", name, name))
            }
        } catch let error as WakeWordError {
            builtFor = nil
            machine.disable()
            switch error {
            case .libraryMissing: status = .libraryMissing
            case .modelMissing:
                status = .modelMissing
                ensureWakeModelThrottled()
            case .unsupportedName: status = .unsupportedName
            case .engineFailed: status = .modelMissing
            }
            stopMicIfIdle()
        } catch {
            status = .modelMissing
            stopMicIfIdle()
        }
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

    private func wakeDetected(tokens: String = "",
                              duration: Double = 0) {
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
        bargeInDetector.reset()
        bargeInPreRoll.removeAll()
        lastInteractionAt = Date()
        isCommandListening = true
        partialText = ""
        commandFinalText = nil
        voiceMeter.reset()
        voiceBars = [0.16, 0.30, 0.45, 0.30, 0.16]
        bubbleText = settings.l10n.t(
            continuousVoiceMode ? "voice.continuousListening" : "voice.listening")
        bubbleUntil = .distantFuture
        actions?.reactToWake()
        startMic()
        startTicking()
        startCommandASR(preRollChunks: preRollChunks)
    }

    private func startCommandASR(preRollChunks: [Data] = []) {
        commandGeneration += 1
        let generation = commandGeneration
        do {
            let engine = try ASREngineFactory.make(
                settings: settings)
            engine.onPartial = { [weak self] segment in
                Task { @MainActor in
                    guard let self,
                          generation == self.commandGeneration,
                          self.machine.isCommandListening
                    else { return }
                    let cleaned = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty, cleaned != self.partialText {
                        self.machine.extendCommand(now: Date().timeIntervalSince1970)
                    }
                    self.partialText = segment.text
                }
            }
            engine.onSegment = { [weak self] segment in
                Task { @MainActor in
                    guard let self,
                          generation == self.commandGeneration,
                          self.machine.isCommandListening
                    else { return }
                    let text = segment.text.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    self.finishCommandWindow(text: text)
                }
            }
            try engine.start(settings: settings)
            for chunk in preRollChunks {
                engine.feed(track: .mic, pcm16: chunk)
            }
            commandEngine = engine
        } catch {
            // No local ASR (engine not set up): say so and
            // leave typing as the path — never fake listening.
            finishCommandWindow(
                text: nil,
                feedback: settings.l10n.t("voice.asrUnavailable"))
        }
    }

    /// Close the command window and route what was heard:
    /// fast command locally, otherwise 问问它.
    private func finishCommandWindow(text: String?,
                                     feedback: String? = nil) {
        commandGeneration += 1
        commandEngine?.stop()
        commandEngine = nil
        isCommandListening = false
        partialText = ""
        level = 0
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
            showFeedback(feedback)
            return
        }
        guard let text,
              !text.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
        else {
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
            (text, Date().addingTimeInterval(30)))
        let route = CommandRouter.route(text, petName: petName)
        if let command = route.command {
            if command == .stopSpeaking {
                continuousAutoResumeTask?.cancel()
                continuousVoiceMode = false
                awaitingContinuousAnswer = false
                interruptSpeech()
                stopMicIfIdle()
                bubbleText = nil
                return
            }
            if command == .endContinuousVoice {
                stopContinuousVoice(feedback: settings.l10n.t("voice.continuousEnded"))
                return
            }
            if let line = actions?.execute(command) {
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
        bubbleText = text
        bubbleUntil = Date().addingTimeInterval(4.5)
        startTicking()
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
            if continuousVoiceMode || settings.petWakeEnabled {
                _ = startMic()
            }
        } else if continuousVoiceMode && !awaitingContinuousAnswer {
            scheduleContinuousResume(after: 0.4)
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
            wakeLevel = 0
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
        let input = micEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0
        else { return false }
        converter = PCM16Converter()
        input.installTap(onBus: 0, bufferSize: 2048,
                         format: format) { [weak self] buffer, _ in
            guard let self,
                  let pcm = self.converter.convert(buffer)
            else { return }
            let rms = Self.rms(buffer)
            Task { @MainActor in self.handlePCM(pcm, rms: rms) }
        }
        micEngine.prepare()
        do {
            try micEngine.start()
            micRunning = true
            micIsRunning = true
            observeMicConfigChange()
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
                object: micEngine, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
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
        guard micRunning, !machine.isCommandListening,
              !continuousVoiceMode,
              !(isSpeaking && settings.petWakeEnabled),
              machine.state == .off || !settings.petWakeEnabled
        else { return }
        micEngine.inputNode.removeTap(onBus: 0)
        micEngine.stop()
        micRunning = false
        micIsRunning = false
        level = 0
        wakeLevel = 0
    }

    private var framesSincePublish = 0
    private func handlePCM(_ pcm: Data, rms: Double) {
        // Publish diagnostics at ~2 Hz, not per audio buffer.
        framesSincePublish += 1
        if framesSincePublish >= 12 {
            micFramesReceived += framesSincePublish
            framesSincePublish = 0
        }
        if isSpeaking && !machine.isCommandListening && !externalMicActive
            && (continuousVoiceMode || settings.petWakeEnabled) {
            let bargeMode = VoiceBargeInMode.from(settings.voiceBargeInMode)
            if bargeMode == .auto {
                let nowDate = Date()
                appendBargeInPreRoll(pcm, now: nowDate)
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
                    let preRoll = snapshotAndClearBargeInPreRoll(seconds: 0.50)
                    interruptSpeech()
                    beginVoiceInput(preRollChunks: preRoll)
                    return
                }
            }
        }
        switch machine.state {
        case .wakeListening:
            wakeLevel = min(1, rms * 6)
            wakePeakLevel = max(wakePeakLevel * 0.98, wakeLevel)
            feedWake(pcm, rms: rms)
        case .commandListening:
            let (meterLevel, _) = voiceMeter.hear(rms: rms)
            level = meterLevel
            let weights = [0.52, 0.84, 1.0, 0.84, 0.52]
            voiceBars = weights.enumerated().map { idx, w in
                let offset = idx.isMultiple(of: 2) ? 0.06 : -0.04
                return min(1.0, max(0.10, meterLevel * w + (meterLevel > 0.05 ? offset : 0)))
            }
            commandEngine?.feed(track: .mic, pcm16: pcm)
        case .off, .cooldown:
            wakeLevel = 0 // consumed and dropped; nothing stored
        }
    }

    private var wakeGate = WakeVADGate()
    private var gainSmoother = WakeGainSmoother()
    private var preRoll: [(pcm: Data, rms: Double, at: Date)] = []
    private var wakePeakLevel: Double = 0

    /// Wake-path preprocessing: VAD gate with pre-roll (the
    /// first syllable is never clipped, silence never reaches
    /// the spotter), smoothed AGC, DC removal. Command ASR
    /// keeps the raw stream — only spotting is conditioned.
    private func feedWake(_ pcm: Data, rms: Double) {
        let now = Date()
        if wakeGate.shouldFeed(
            rms: rms, now: now.timeIntervalSince1970) {
            for frame in preRoll {
                wakeService.feed(pcm16: conditioned(
                    frame.pcm, rms: frame.rms))
            }
            preRoll.removeAll()
            wakeService.feed(pcm16: conditioned(pcm, rms: rms))
        } else {
            preRoll.append((pcm, rms, now))
            let cutoff = now.addingTimeInterval(
                -WakeVADGate.preRollSeconds)
            preRoll.removeAll { $0.at < cutoff }
        }
    }

    private func conditioned(_ pcm: Data, rms: Double) -> Data {
        let gain = gainSmoother.next(rms: rms)
        let samples = pcm.withUnsafeBytes {
            Array($0.bindMemory(to: Int16.self))
        }
        guard !samples.isEmpty else { return pcm }
        // DC removal: cheap mics carry a DC offset that
        // wastes fbank dynamic range.
        let mean = Double(samples.reduce(0) { $0 + Int($1) })
            / Double(samples.count)
        let centered = samples.map {
            Int16(clamping: Int((Double($0) - mean).rounded()))
        }
        let scaled = WakeGainPolicy.scaled(centered, gain: gain)
        return scaled.withUnsafeBytes { Data($0) }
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
            // Command window timed out: route a partial if
            // one was heard, else close quietly.
            let partial = partialText.trimmingCharacters(
                in: .whitespacesAndNewlines)
            finishCommandWindow(
                text: partial.isEmpty ? nil : partial)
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
