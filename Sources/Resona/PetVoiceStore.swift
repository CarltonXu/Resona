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
}

@MainActor
final class PetVoiceStore: ObservableObject {
    @Published private(set) var status: PetVoiceStatus = .off
    @Published private(set) var bubbleText: String?
    @Published private(set) var partialText: String = ""
    @Published private(set) var level: Double = 0
    @Published private(set) var isSpeaking = false
    @Published private(set) var isCommandListening = false

    private let settings: AppSettings
    private var actions: PetVoiceActions?
    private let wakeService = WakeWordService()
    private let speech = SpeechOutput()
    private var machine = VoiceInteractionMachine()

    private let micEngine = AVAudioEngine()
    private var micRunning = false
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

    init(settings: AppSettings) {
        self.settings = settings
        wakeService.onWake = { [weak self] in
            Task { @MainActor in self?.wakeDetected() }
        }
        speech.onFinished = { [weak self] in
            self?.isSpeaking = false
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
            status = .listening
            startMic()
            startTicking()
            return
        }
        let renamed = builtFor != nil && builtFor?.name != name
        do {
            try wakeService.start(modelDir: dir, name: name)
            builtFor = (name, dir)
            machine.enable()
            status = .listening
            startMic()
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

    private func ensureWakeModelThrottled() {
        guard Date().timeIntervalSince(lastEnsureAt) > 60
        else { return }
        lastEnsureAt = Date()
        actions?.ensureWakeModel()
    }

    // MARK: - Voice input (wake / click / menu / chat mic)

    private func wakeDetected() {
        let now = Date().timeIntervalSince1970
        guard machine.wakeDetected(now: now) else { return }
        beginCommandWindow()
    }

    /// Click-voice entry: long-press the pet, menu item, or
    /// the chat panel's mic button. Same command window as
    /// wake, reachable with wake listening off.
    func beginVoiceInput() {
        let now = Date().timeIntervalSince1970
        guard machine.beginCommand(now: now) else { return }
        beginCommandWindow()
    }

    func cancelVoiceInput() {
        guard machine.isCommandListening else { return }
        finishCommandWindow(text: nil, feedback: nil)
    }

    private func beginCommandWindow() {
        interruptSpeech()
        lastInteractionAt = Date()
        isCommandListening = true
        partialText = ""
        commandFinalText = nil
        bubbleText = settings.l10n.t("voice.listening")
        bubbleUntil = .distantFuture
        actions?.reactToWake()
        startMic()
        startTicking()
        startCommandASR()
    }

    private func startCommandASR() {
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
            showFeedback(settings.l10n.t("voice.notHeard"),
                         speak: false)
            return
        }
        recentDropPhrases.append(
            (text, Date().addingTimeInterval(30)))
        let route = CommandRouter.route(text, petName: petName)
        if let command = route.command {
            if command == .stopSpeaking {
                interruptSpeech()
                bubbleText = nil
                return
            }
            if let line = actions?.execute(command) {
                showFeedback(line)
            } else {
                bubbleText = nil
            }
            return
        }
        let question = route.question.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard question.count >= 2 else {
            showFeedback(settings.l10n.t("voice.notHeard"),
                         speak: false)
            return
        }
        if actions?.ask(question) == true {
            showFeedback(settings.l10n.t("voice.questionSent"),
                         speak: false)
        } else {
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
        guard speak, shouldSpeakNow() else { return }
        speech.speak(SpeechPolicy.spokenText(text),
                     isChinese: settings.l10n.isChinese)
        isSpeaking = speech.isSpeaking
    }

    /// A 问问它 answer: bubble carries the gist beside the
    /// chat stream, TTS reads it when allowed. Skipped
    /// entirely while recording (chat stream still shows it).
    func speakAnswer(_ text: String) {
        guard shouldSpeakNow() else { return }
        if actions?.isChatOpen() != true {
            bubbleText = SpeechPolicy.spokenText(
                text, maxChars: 90)
            bubbleUntil = Date().addingTimeInterval(7)
            startTicking()
        }
        speech.speak(SpeechPolicy.spokenText(text),
                     isChinese: settings.l10n.isChinese)
        isSpeaking = speech.isSpeaking
    }

    func interruptSpeech() {
        speech.interrupt()
        isSpeaking = false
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

    private func startMic() {
        guard !micRunning,
              MicrophoneRecorder.hasValidDefaultInputDevice()
        else { return }
        let input = micEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0
        else { return }
        converter = PCM16Converter()
        input.installTap(onBus: 0, bufferSize: 4096,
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
        } catch {
            input.removeTap(onBus: 0)
            if status == .listening { status = .micDenied }
        }
    }

    private func stopMicIfIdle() {
        guard micRunning, !machine.isCommandListening,
              machine.state == .off || !settings.petWakeEnabled
        else { return }
        micEngine.inputNode.removeTap(onBus: 0)
        micEngine.stop()
        micRunning = false
        level = 0
    }

    private func handlePCM(_ pcm: Data, rms: Double) {
        switch machine.state {
        case .wakeListening:
            wakeService.feed(pcm16: pcm)
        case .commandListening:
            level = min(1, rms * 6)
            commandEngine?.feed(track: .mic, pcm16: pcm)
        case .off, .cooldown:
            break // consumed and dropped; nothing is stored
        }
    }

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
