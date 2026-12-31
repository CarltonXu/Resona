import AVFoundation
import Combine
import CoreAudio
import AppKit
import Foundation

/// Session store (blueprint §2.1/§4, §5.3 slice 6 — last slice).
///
/// Sole owner of the live-session domain: the session state machine,
/// dual-track capture orchestration, ASR callback attribution
/// (SessionID + drain gate), the partial-commit cursor, whisper
/// routing, stop-finalization, and media-import sessions (the
/// import pipeline lives in MediaImportService.swift as an extension
/// of this store). Pure decisions live in SessionCore.swift /
/// SessionLifecycle.swift; this store executes them.
///
/// Cross-domain work is NOT done here: the composition root
/// (AppState) wires the hooks below to the library/intelligence
/// stores (blueprint §2.8). Views, the floating panel and the pet
/// observe this store directly; AppState no longer forwards or
/// mirrors any of this state.

/// Isolated high-frequency meter & timer state so 10 Hz audio level updates
/// and 2 Hz elapsed timer ticks only redraw tiny wave/timer views instead of
/// triggering full-tree SwiftUI diffs on sidebar and Smart Minutes views.
@MainActor
final class LiveMeterState: ObservableObject {
    @Published var systemLevel: Double = 0
    @Published var micLevel: Double = 0
    @Published var elapsed: TimeInterval = 0

    var elapsedLabel: String {
        let total = Int(elapsed)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

@MainActor
final class SessionStore: ObservableObject {
    // MARK: - Published session state (sole owner)
    @Published var state: SessionState = .idle
    @Published var currentKind: RecordingKind = .meeting
    @Published var finalizingRecordingID: String?
    @Published var segments: [Segment] = []
    /// Streaming previews of the in-progress utterance, one per track.
    /// Display-only: never persisted, replaced by the final segment.
    @Published var partialSegments: [Track: Segment] = [:]
    @Published var viewingLiveSession: Bool = false
    @Published var sessionTranslateEnabled: Bool = true
    @Published var isWhisperListening: Bool = false
    /// Mic device-change notice shown in the UI (recovered / lost).
    /// Device failures are never silent (blueprint §2.1 P1-6).
    @Published var deviceNotice: String?
    /// Speaker-echo dedup notice ("检测到外放，已自动去重"),
    /// throttled and auto-expiring; see CrossTrackEchoFilter.
    @Published var echoNotice: String?
    /// Prolonged silence notice ("已连续 5 分钟未检测到声音，是否忘记停止录制？")
    @Published var silenceNotice: String?
    /// A recording was kept, but one or more persistence steps failed.
    /// The directory remains recoverable and this notice is separate from
    /// the live capture state.
    @Published var persistenceNotice: String?
    /// Mic track is down (device lost, recovery pending/failed)
    /// while the session itself continues.
    @Published var micTrackInterrupted: Bool = false
    /// Media-import session state (import pipeline: MediaImportService).
    @Published var isImportingMedia: Bool = false
    @Published var importProgress: Double = 0
    @Published var importMediaTitle: String = ""
    @Published var importStatusText: String = ""
    @Published var importQueueCount: Int = 0
    var pendingImportQueue: [URL] = []
    var batchImportFailures: [String] = []
    /// High-frequency levels & elapsed timer isolated from the store.
    let meter = LiveMeterState()

    // MARK: - Composition-root hooks (blueprint §2.8)
    /// Error banner surface (nil clears). AppState owns the banner
    /// because library/intelligence errors share it.
    var onError: ((String?) -> Void)?
    var onSessionBegan: (() -> Void)?
    /// (committed, recording, directory, allSegments)
    var onSegmentsCommitted: (([Segment], Recording, URL, [Segment]) -> Void)?
    /// Fired immediately when Stop is triggered (before ASR flush & audio merge)
    /// and once ASR drain finishes so the sidebar lists the new recording at once.
    var onSessionStopping: ((Recording, [Segment], URL) -> Void)?
    /// (recording, segments, directory, whisperQuestion, selectedIDAtStop)
    var onSessionFinished: ((Recording, [Segment], URL, String?, String?) -> Void)?
    /// (question, contextSegments, recordingID)
    var onWhisperQuestion: ((String, [Segment], String?) -> Void)?
    var selectedRecordingIDProvider: (() -> String?)?
    /// Attached-window context at capture start (blueprint §2.9),
    /// resolved by the composition root from PerceptionStore.
    var attachedSourceProvider: (() -> AttachedWindowContext?)?
    /// External mutual-exclusion guard (e.g., VideoWatch active). Returning
    /// a non-nil localized message blocks new captures safely.
    var canStartBlockReason: (() -> String?)?
    /// Pet-voice transcript hygiene, wired by the composition
    /// root: strips the wake phrase (and a just-routed voice
    /// command) from mic segments; nil drops the segment.
    /// Identity when voice is not wired.
    var wakeStripper: ((String) -> String?)?
    /// Single-mic ownership hooks wired to PetVoiceStore: while live
    /// capture owns the mic hardware, PetVoiceStore suspends its
    /// standalone AVAudioEngine and ingests PCM16 + RMS from here.
    var onMicCaptureActiveChanged: ((Bool) -> Void)?
    var onMicPCM: ((Data, Double) -> Void)?
    // Media-import hooks into the library / intelligence stores.
    var onImportRecordingCreated: ((Recording) -> Void)?
    var onImportSegments: ((String, [Segment]) -> Void)?
    var onImportFinished: ((Recording, [Segment], URL) -> Void)?
    var onImportAborted: ((String?) -> Void)?
    var onReTranscribeFinished: ((Recording, [Segment], URL) -> Void)?
    var suppressAutoPostProcessingOnStop = false
    private var activeTrackOverride: CaptureTrackPlan?
    private var activeCustomTitle: String?
    var lastSystemActiveAt: Date?

    // MARK: - Dependencies (injected by the composition root)
    let settings: AppSettings
    let setup: SetupStore
    let store: RecordingStore
    let eventBus: ResonaEventBus
    let voiceprints: VoiceprintStore

    private(set) var currentRecording: Recording?
    private(set) var currentDirectory: URL?
    private var currentCapturePlan: RecordingCapturePlan?
    var activeOperationRecordingID: String?
    var importTask: Task<Void, Never>?
    private var silenceMonitor = SilenceMonitor()
    private var meetingAutoStopTracker = MeetingAutoStopTracker()
    private var lastAutoStopCheckAt: Date = .distantPast
    var onAutoStopped: (@MainActor () -> Void)?

    private var whisperBuffer: [String] = []
    private var whisperLatestPartial: String = ""
    var systemRecorder: SystemTapRecorder?
    var micRecorder: MicrophoneRecorder?
    private var asrEngine: ASREngine?
    private var converters: [Track: PCM16Converter] = [.system: PCM16Converter(), .mic: PCM16Converter()]
    /// Identity of the live (or finalizing) capture session. ASR callbacks
    /// are tagged with it so late segments cannot leak into the next
    /// session; cleared only after stop-finalization has persisted.
    private var activeSessionID: UUID?
    /// Tracks emitted-but-not-yet-applied ASR callbacks plus the engine's
    /// flush-complete signal, so stop can wait for the tail utterance.
    private var callbackGate = CallbackDrainGate()
    private var finalizeTask: Task<Void, Never>?
    private var timer: Timer?
    private var persistTask: Task<Void, Never>?
    private var persistSchedule = LivePersistenceSchedule()
    private var startedAt: Date?
    private var accumulatedElapsed: TimeInterval = 0
    private let levelThrottler = LevelThrottler()
    private let partialTracker = PartialCommitTracker()
    private let speakerTracker = SessionSpeakerTracker()
    private var sessionEmbeddings: [UUID: [Float]] = [:]
    // Mic device-change recovery (P1-6): what the session wanted,
    // which device the mic track is on, and how to rebuild it.
    var micDesired = false
    var systemDesired = false
    var persistAudioFilesToDisk = true
    var audioWriteFailed = false
    var activeMicDeviceID: String?
    var pcmHandler: PCMHandler?
    var micOutputURL: URL?
    /// Recovery segment files (mic-part2.m4a, ...) and their wall-clock start
    /// offsets merged into mic.m4a during stop-finalization.
    var micPartURLs: [URL] = []
    var micPartOffsets: [TimeInterval] = []
    var currentCaptureElapsed: TimeInterval {
        accumulatedElapsed + (state == .recording ? (startedAt.map { Date().timeIntervalSince($0) } ?? 0) : 0)
    }
    var deviceEventTask: Task<Void, Never>?
    var micRestartInFlight = false
    var deviceCancellables: Set<AnyCancellable> = []
    private var lastEchoNoticeAt: Date?
    private var echoNoticeTask: Task<Void, Never>?
    var defaultInputListener: AudioObjectPropertyListenerBlock?

    init(settings: AppSettings, setup: SetupStore, store: RecordingStore,
         eventBus: ResonaEventBus, voiceprints: VoiceprintStore) {
        self.settings = settings
        self.setup = setup
        self.store = store
        self.eventBus = eventBus
        self.voiceprints = voiceprints
        sessionTranslateEnabled = settings.autoTranslateMeeting
    }

    func returnToLiveSession() {
        guard isActive else { return }
        viewingLiveSession = true
    }

    func dismissSilenceNotice() {
        silenceNotice = nil
        silenceMonitor.noteActivity()
    }

    /// Attach (or retitle) during a live session: the recording
    /// adopts the bound source. Detach (nil) never erases a source
    /// the recording already carries.
    func updateAttachedSource(_ source: AttachedWindowContext?) {
        guard let source, var recording = currentRecording,
              let directory = currentDirectory,
              recording.sourceContext != source else { return }
        recording.sourceContext = source
        currentRecording = recording
        do {
            try ensureSessionStorageReady(
                for: recording,
                in: directory,
                lifecycle: activeManifestLifecycle
            )
            try store.saveMetadataOnly(recording: recording, in: directory)
        } catch {
            reportPersistenceFailure(error, in: directory)
        }
    }

    /// Persist per-recording minutes preferences while a session is live.
    func updateCurrentRecordingMetadata(_ mutate: (inout Recording) -> Void) {
        guard var recording = currentRecording,
              let directory = currentDirectory else { return }
        mutate(&recording)
        currentRecording = recording
        do {
            try ensureSessionStorageReady(
                for: recording,
                in: directory,
                lifecycle: activeManifestLifecycle
            )
            try store.saveMetadataOnly(recording: recording, in: directory)
        } catch {
            reportPersistenceFailure(error, in: directory)
        }
    }

    func toggleWhisperCopilot() {
        guard isActive, setup.hasMicrophoneDevice else { return }
        if !isWhisperListening {
            whisperBuffer.removeAll()
            whisperLatestPartial = ""
            isWhisperListening = true
        } else {
            isWhisperListening = false
            var parts = whisperBuffer
            let tail = whisperLatestPartial.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { parts.append(tail) }
            whisperBuffer.removeAll()
            whisperLatestPartial = ""
            let question = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return }
            onWhisperQuestion?(question, segments, currentRecording?.id)
        }
    }

    /// Minutes for the live session or the selected recording —
    /// composition root resolves the target, intelligence executes.

    // MARK: - Session control

    var isRecording: Bool { state == .recording }
    var isPaused: Bool { state == .paused }
    var isActive: Bool { SessionPolicy.isActive(state) }
    /// Stop-finalization in progress: capture has ended but the tail is
    /// still draining. Entry points that assume no live session (media
    /// import, batch translation) must stay closed until this clears.
    var isFinalizing: Bool { SessionPolicy.isFinalizing(state) }

    /// Main record button / menu item: toggles a meeting session.
    func toggle() {
        toggle(kind: .meeting)
    }

    /// Hot key / memo button: toggles a memo session. Never interrupts a
    /// running meeting — a stray Option+Space must not kill a recording.
    func toggleMemo() {
        applyToggle(SessionPolicy.decideToggle(
            state: state, currentKind: currentKind, requestedKind: .memo,
            memoOnly: true, isImportingMedia: isImportingMedia))
    }

    func toggle(kind: RecordingKind) {
        applyToggle(SessionPolicy.decideToggle(
            state: state, currentKind: currentKind, requestedKind: kind,
            memoOnly: false, isImportingMedia: isImportingMedia))
    }

    private func applyToggle(_ decision: SessionPolicy.ToggleDecision) {
        switch decision {
        case .start(let kind): start(kind: kind)
        case .stop: stop()
        case .ignore: break
        }
    }

    func pause() {
        guard SessionPolicy.canPause(state) else { return }
        if let startedAt {
            accumulatedElapsed += Date().timeIntervalSince(startedAt)
        }
        startedAt = nil
        systemRecorder?.isPaused = true
        micRecorder?.isPaused = true
        meter.systemLevel = 0
        meter.micLevel = 0
        state = .paused
    }

    func resume() {
        guard SessionPolicy.canResume(state) else { return }
        startedAt = Date()
        systemRecorder?.isPaused = false
        micRecorder?.isPaused = false
        state = .recording
        if micDesired && micRecorder == nil {
            handleMicDeviceEvent(.deviceConnected)
        }
    }

    func togglePause() {
        if isRecording { pause() } else if isPaused { resume() }
    }

    @discardableResult
    func start(
        kind: RecordingKind,
        trackOverride: CaptureTrackPlan? = nil,
        customTitle: String? = nil,
        suppressAutoPostProcessing: Bool = false
    ) -> Bool {
        if let blockReason = canStartBlockReason?(), !blockReason.isEmpty {
            onError?(blockReason)
            return false
        }
        guard SessionPolicy.canStart(state: state, kind: kind,
                                     isImportingMedia: isImportingMedia) else { return false }
        setup.refreshEngineReady()
        if !setup.engineReady {
            onError?(settings.l10n.t("error.engineNotReady"))
            return false
        }
        setup.refreshPermissions()
        if kind == .memo && !setup.hasMicrophoneDevice {
            onError?(settings.l10n.t("error.noMicDevice"))
            return false
        }
        activeTrackOverride = trackOverride
        activeCustomTitle = customTitle
        suppressAutoPostProcessingOnStop = suppressAutoPostProcessing
        cancelScheduledPersist()
        persistenceNotice = nil
        state = .starting
        currentKind = kind
        onError?(nil)
        segments = []
        partialSegments = [:]
        onSessionBegan?()
        meter.elapsed = 0
        accumulatedElapsed = 0
        partialTracker.reset()
        speakerTracker.reset()
        sessionEmbeddings.removeAll()
        audioWriteFailed = false
        isWhisperListening = false
        whisperBuffer.removeAll()
        whisperLatestPartial = ""
        deviceNotice = nil
        micTrackInterrupted = false
        echoNoticeTask?.cancel()
        echoNoticeTask = nil
        echoNotice = nil
        silenceNotice = nil
        silenceMonitor.reset()
        meetingAutoStopTracker.reset()
        lastAutoStopCheckAt = .distantPast
        lastEchoNoticeAt = nil

        let tracks = captureTracks(for: kind)
        guard tracks.mic else {
            beginCapture(kind: kind)
            return state != .idle
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            wakeThenBeginCapture(kind: kind)
            return true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    self.setup.refreshPermissions()
                    guard granted else {
                        self.state = .idle
                        self.onError?(self.settings.l10n.t("error.micDenied"))
                        return
                    }
                    self.wakeThenBeginCapture(kind: kind)
                }
            }
            return true
        case .denied, .restricted:
            setup.refreshPermissions()
            state = .idle
            onError?(settings.l10n.t("error.micDenied"))
            return false
        @unknown default:
            state = .idle
            onError?(settings.l10n.t("error.micDenied"))
            return false
        }
    }

    private func wakeThenBeginCapture(kind: RecordingKind) {
        if AudioRouteInspector.currentOutputTransportKind() == .bluetooth {
            Task.detached(priority: .userInitiated) {
                AudioConnectionWaker.wakeOutputStream(durationMs: 180)
                await MainActor.run { [weak self] in
                    guard let self, self.state == .starting else { return }
                    self.beginCapture(kind: kind)
                }
            }
        } else {
            beginCapture(kind: kind)
        }
    }

    /// Tracks for a kind (pure plan in SessionCore).
    private func captureTracks(for kind: RecordingKind) -> CaptureTrackPlan {
        if let activeTrackOverride { return activeTrackOverride }
        return CaptureTrackPlan.plan(kind: kind, captureSystem: settings.captureSystem,
                                     captureMic: settings.captureMic,
                                     hasMicrophoneDevice: setup.hasMicrophoneDevice)
    }

    private func beginCapture(kind: RecordingKind) {
        do {
            let tracks = captureTracks(for: kind)
            guard tracks.system || tracks.mic else {
                throw CaptureError.message(settings.l10n.t("error.noTrack"))
            }
            let capturePlan = RecordingCapturePlan(
                capturesSystemAudio: tracks.system,
                capturesMicrophone: tracks.mic,
                savesAudioFiles: settings.saveAudioFiles,
                voiceprintEnabled: settings.voiceprintEnabled
            )
            var (recording, directory) = try store.create(
                kind: kind,
                title: activeCustomTitle,
                capturePlan: capturePlan,
                protect: true
            )
            activeTrackOverride = nil
            activeCustomTitle = nil
            // Stamp the attached source (if any) onto the record:
            // recordings made while watching a window carry where
            // they came from. Detaching later does not erase it.
            if let source = attachedSourceProvider?() {
                recording.sourceContext = source
                try store.save(recording: recording, segments: [], in: directory)
            }
            currentRecording = recording
            currentDirectory = directory
            currentCapturePlan = capturePlan

            let sessionID = UUID()
            activeSessionID = sessionID
            // Fresh gate per session: a stale callback's leave() must
            // never decrement the next session's in-flight count.
            callbackGate = CallbackDrainGate()
            let gate = callbackGate
            let engine = try ASREngineFactory.make(settings: settings)
            engine.onSegment = { [weak self] segment in
                gate.enter()
                Task { @MainActor in
                    self?.append(segment, sessionID: sessionID)
                    gate.leave()
                }
            }
            engine.onPartial = { [weak self] segment in
                gate.enter()
                Task { @MainActor in
                    self?.appendPartial(segment, sessionID: sessionID)
                    gate.leave()
                }
            }
            engine.onFlushComplete = {
                gate.markFlushComplete()
            }
            engine.onError = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.activeSessionID == sessionID else { return }
                    self.onError?(message)
                }
            }
            try engine.start(settings: settings)
            self.asrEngine = engine
            setup.currentEngineLabel = engine.displayName

            let handler: PCMHandler = { [weak self] track, buffer in
                guard let self else { return }
                let rawRMS = Self.rawRMSLevel(buffer)
                if self.levelThrottler.shouldReport(track) {
                    let level = min(rawRMS * 4.0, 1.0)
                    Task { @MainActor in
                        if track == .system {
                            self.meter.systemLevel = level
                            if level > SpeakerphoneEchoGate.systemActiveThreshold {
                                self.lastSystemActiveAt = Date()
                            }
                        } else {
                            self.meter.micLevel = level
                        }
                    }
                }
                guard let converter = self.converters[track],
                      let pcm = converter.convert(buffer)
                else { return }
                engine.feed(track: track, pcm16: pcm)
                if track == .mic, let onMicPCM = self.onMicPCM {
                    Task { @MainActor in
                        onMicPCM(pcm, rawRMS)
                    }
                }
            }

            converters = [
                .system: PCM16Converter(alignToVADFrames: true),
                .mic: PCM16Converter(alignToVADFrames: true),
            ]

            micDesired = tracks.mic
            systemDesired = tracks.system
            persistAudioFilesToDisk = settings.saveAudioFiles
            pcmHandler = handler
            micOutputURL = directory.appendingPathComponent("mic.m4a")

            let enableHardwareAEC = AudioOutputRoutePolicy.shouldEnableHardwareAEC(
                mode: .auto,
                outputTransport: AudioRouteInspector.currentOutputTransportKind(),
                captureSystem: tracks.system
            )

            // Start microphone first so Bluetooth headsets settle into HFP
            // before SystemTapRecorder queries the active output format.
            if tracks.mic {
                onMicCaptureActiveChanged?(true)
                let micRecorder = MicrophoneRecorder(handler: handler)
                micRecorder.onWriteFailure = makeAudioWriteFailureHandler()
                let boundUID = try micRecorder.start(
                    outputURL: persistAudioFilesToDisk ? micOutputURL : nil,
                    preferredDeviceUID: settings.preferredMicUID,
                    enableHardwareAEC: enableHardwareAEC
                )
                self.micRecorder = micRecorder
                activeMicDeviceID = boundUID ?? MicrophoneRecorder.defaultInputDeviceUID()
            }
            if tracks.system {
                let systemRecorder = SystemTapRecorder(handler: handler)
                systemRecorder.onWriteFailure = makeAudioWriteFailureHandler()
                try systemRecorder.start(
                    outputURL: persistAudioFilesToDisk
                        ? directory.appendingPathComponent("system.m4a")
                        : nil
                )
                self.systemRecorder = systemRecorder
            }

            startedAt = Date()
            viewingLiveSession = true
            state = .recording
            do {
                try ensureSessionStorageReady(
                    for: recording,
                    in: directory,
                    lifecycle: .recording
                )
                try store.updateManifest(in: directory, lifecycle: .recording)
            } catch {
                reportPersistenceFailure(error, in: directory)
            }
            startDeviceMonitoring()
            eventBus.publish(.sessionStarted(recordingID: recording.id, kind: kind))
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let now = Date()
                    if let startedAt = self.startedAt {
                        self.meter.elapsed = self.accumulatedElapsed
                            + now.timeIntervalSince(startedAt)
                    } else {
                        self.meter.elapsed = self.accumulatedElapsed
                    }
                    if self.settings.silenceAlertEnabled {
                        let maxLvl = max(self.meter.systemLevel, self.meter.micLevel)
                        if self.silenceMonitor.checkSilence(
                            isRecording: self.isRecording,
                            maxLevel: maxLvl,
                            now: now
                        ) {
                            self.silenceNotice = self.settings.l10n.t("session.silenceAlert")
                        }
                    }
                    if self.settings.autoStopWhenMeetingEnds,
                       self.currentKind == .meeting,
                       self.isRecording,
                       now.timeIntervalSince(self.lastAutoStopCheckAt) >= 4.0 {
                        self.lastAutoStopCheckAt = now
                        let maxLvl = max(self.meter.systemLevel, self.meter.micLevel)
                        let runningIDs = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
                        let processes = MeetingAlertMonitor.activeAudioProcesses()
                        if self.meetingAutoStopTracker.update(
                            enabled: true,
                            isMeetingRecording: true,
                            processes: processes,
                            runningBundleIDs: runningIDs,
                            maxLevel: maxLvl,
                            now: now
                        ) {
                            self.stop()
                            self.onAutoStopped?()
                        }
                    }
                }
            }
        } catch {
            cleanupAfterFailure()
            state = .error("\(error)")
            onError?("\(error)")
        }
    }

    /// Stop capture and finalize asynchronously: recorders stop at once,
    /// but persistence/publication wait until the ASR engine has flushed
    /// its tail segment and every emitted callback has been applied.
    /// `state` stays `.stopping` meanwhile, which blocks starting a new
    /// session (see `start`) and hides the floating panel (not `isActive`).
    /// Stop capture and await ASR drain + disk persistence cleanly.
    func stopAndWait() async -> (recording: Recording, segments: [Segment], directory: URL)? {
        if SessionPolicy.canStop(state) {
            stop()
        }
        await finalizeTask?.value
        guard let rec = currentRecording, let dir = currentDirectory else { return nil }
        return (rec, segments, dir)
    }

    func stop() {
        guard SessionPolicy.canStop(state) else { return }
        // beginCapture always mints an identity; the fallback only guards
        // against ever wedging in a recording state that cannot stop.
        let sessionID = activeSessionID ?? UUID()
        activeSessionID = sessionID
        cancelScheduledPersist()
        state = .stopping
        finalizingRecordingID = currentRecording?.id
        deviceEventTask?.cancel()
        deviceEventTask = nil
        timer?.invalidate()
        timer = nil
        micRecorder?.stop()
        systemRecorder?.stop()
        micRecorder = nil
        systemRecorder = nil
        if micDesired {
            onMicCaptureActiveChanged?(false)
        }
        let engine = asrEngine
        asrEngine = nil
        if let engine {
            if let tailSys = converters[.system]?.flushRemainder() {
                engine.feed(track: .system, pcm16: tailSys)
            }
            if let tailMic = converters[.mic]?.flushRemainder() {
                engine.feed(track: .mic, pcm16: tailMic)
            }
        }
        let gate = callbackGate
        let selectedIDAtStop = selectedRecordingIDProvider?()
        if let recording = currentRecording, let directory = currentDirectory {
            do {
                try ensureSessionStorageReady(
                    for: recording,
                    in: directory,
                    lifecycle: .stopping
                )
                try store.updateManifest(in: directory, lifecycle: .stopping)
            } catch {
                reportPersistenceFailure(error, in: directory)
            }
        }
        if var provisional = currentRecording, let dir = currentDirectory {
            provisional.endedAt = Date()
            onSessionStopping?(provisional, segments, dir)
        }
        // Whisper listening stays on during the drain so the tail of the
        // question is collected too; finalize composes and asks it.
        finalizeTask = Task { @MainActor [weak self] in
            await self?.finalizeStop(
                sessionID: sessionID, engine: engine, gate: gate,
                selectedIDAtStop: selectedIDAtStop)
        }
    }

    private func finalizeStop(
        sessionID: UUID, engine: ASREngine?, gate: CallbackDrainGate,
        selectedIDAtStop: String?
    ) async {
        let owningDirectory = currentDirectory
        defer {
            finalizeTask = nil
            if let owningDirectory {
                store.unprotectDirectory(owningDirectory)
            }
        }
        // The drain timeout runs from stop initiation and races engine
        // stop itself: a hung engine must not wedge the app in
        // `.stopping` before the wait loop is even reached.
        let waitStart = ProcessInfo.processInfo.systemUptime
        if let engine {
            // Native stop flushes synchronously on its queue; Python stop
            // closes stdin and the worker flushes before emitting `done`.
            Task.detached(priority: .userInitiated) {
                engine.stop()
            }
        } else {
            gate.markFlushComplete()
        }
        while activeSessionID == sessionID {
            let snapshot = gate.snapshot
            if SessionLifecycle.shouldFinishFinalizing(
                flushCompleted: snapshot.flushCompleted,
                inFlight: snapshot.inFlight,
                elapsed: ProcessInfo.processInfo.systemUptime - waitStart,
                timeout: 15.0
            ) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard activeSessionID == sessionID else { return }
        let finalizingIDSnapshot = currentRecording?.id
        activeSessionID = nil

        if settings.voiceprintEnabled, !segments.isEmpty {
            let snapshot = segments
            let embeddings = sessionEmbeddings
            let refined = await Self.refinedSegments(
                snapshot,
                embeddings: embeddings,
                profiles: voiceprints.profiles,
                isChinese: settings.l10n.isChinese
            )
            guard state == .stopping, currentRecording?.id == finalizingIDSnapshot else { return }
            applyRefinedSpeakerIdentities(from: refined)
        }
        let finishedDirectory = currentDirectory
        var persistenceFailed = false
        if let recording = currentRecording, let directory = currentDirectory {
            // Save drained segments immediately before checkpoint/mic merge, leaving
            // `endedAt` unsealed until audio files finish finalizing so an interrupted
            // exit still qualifies for crash recovery.
            do {
                let repaired = try ensureSessionStorageReady(
                    for: recording,
                    in: directory,
                    lifecycle: .stopping
                )
                if !repaired {
                    try store.save(recording: recording, segments: segments, in: directory)
                }
            } catch {
                persistenceFailed = true
                reportPersistenceFailure(error, in: directory)
            }
            let embeddingsSaved = voiceprints.saveRecordingEmbeddings(sessionEmbeddings, in: directory)
            if !sessionEmbeddings.isEmpty && !embeddingsSaved {
                persistenceFailed = true
                let message = settings.l10n.t("voiceprint.saveEvidenceFailed")
                let error = NSError(domain: "Resona.Persistence", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: message
                ])
                reportPersistenceFailure(error, in: directory)
            }
            if !sessionEmbeddings.isEmpty && embeddingsSaved {
                do {
                    try store.updateManifest(
                        in: directory,
                        completedArtifacts: [.embeddings]
                    )
                } catch {
                    persistenceFailed = true
                    reportPersistenceFailure(error, in: directory)
                }
            }
            onSessionStopping?(recording, segments, directory)
        }
        // Compose any whisper question now that the drain has collected
        // its tail; it is asked below against this recording explicitly.
        var whisperQuestion: String?
        if isWhisperListening {
            var parts = whisperBuffer
            let tail = whisperLatestPartial.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { parts.append(tail) }
            let question = parts.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !question.isEmpty { whisperQuestion = question }
        }
        // Finalize rolling 30s checkpoints and merge any mic recovery parts back into
        // system.m4a / mic.m4a before sealing `endedAt`.
        let partURLsSnapshot = micPartURLs
        let partOffsetsSnapshot = micPartOffsets
        if let directory = finishedDirectory {
            do {
                if let recording = currentRecording {
                    try ensureSessionStorageReady(
                        for: recording,
                        in: directory,
                        lifecycle: .finalizing
                    )
                }
                try store.updateManifest(in: directory, lifecycle: .finalizing)
            } catch {
                persistenceFailed = true
                reportPersistenceFailure(error, in: directory)
            }
        }
        if persistAudioFilesToDisk, let directory = finishedDirectory {
            let sysURL = directory.appendingPathComponent("system.m4a")
            let micTargetURL = micOutputURL ?? directory.appendingPathComponent("mic.m4a")
            do {
                try await Task.detached(priority: .userInitiated) {
                    _ = try CheckpointM4AAudioWriter.finalizeCheckpoints(
                        in: directory, prefix: "system", into: sysURL)
                    _ = try CheckpointM4AAudioWriter.finalizeCheckpoints(
                        in: directory, prefix: "mic", into: micTargetURL)
                    for partURL in partURLsSnapshot {
                        let prefix = partURL.deletingPathExtension().lastPathComponent
                        _ = try CheckpointM4AAudioWriter.finalizeCheckpoints(
                            in: directory, prefix: prefix, into: partURL)
                    }
                    if !partURLsSnapshot.isEmpty {
                        let fm = FileManager.default
                        var timedParts: [MicPartMerger.TimedPart] = []
                        if fm.fileExists(atPath: micTargetURL.path) {
                            timedParts.append(MicPartMerger.TimedPart(url: micTargetURL, startOffset: 0))
                        }
                        for (idx, partURL) in partURLsSnapshot.enumerated() where fm.fileExists(atPath: partURL.path) {
                            let offset = idx < partOffsetsSnapshot.count ? partOffsetsSnapshot[idx] : -1
                            timedParts.append(MicPartMerger.TimedPart(url: partURL, startOffset: offset))
                        }
                        try MicPartMerger.finalize(timedParts: timedParts, into: micTargetURL)
                        Self.removeMicPartOffsets(in: directory)
                    }
                }.value
            } catch {
                persistenceFailed = true
                onError?(settings.l10n.t("session.micMergeFailed"))
                reportPersistenceFailure(error, in: directory)
            }
            micPartURLs = []
            micPartOffsets = []
        } else if !micPartURLs.isEmpty {
            micPartURLs = []
            micPartOffsets = []
        }
        var finishedRecording = currentRecording
        let finishedSegments = segments
        if var recording = finishedRecording, let directory = finishedDirectory {
            recording.endedAt = Date()
            currentRecording = recording
            finishedRecording = recording
            do {
                let repaired = try ensureSessionStorageReady(
                    for: recording,
                    in: directory,
                    lifecycle: .finalizing
                )
                if !repaired {
                    try store.save(recording: recording, segments: finishedSegments, in: directory)
                }
            } catch {
                persistenceFailed = true
                reportPersistenceFailure(error, in: directory)
            }
            do {
                if persistenceFailed || audioWriteFailed {
                    try store.updateManifest(in: directory, lifecycle: .recoverable)
                } else {
                    try store.updateManifest(
                        in: directory,
                        lifecycle: .completed,
                        completedArtifacts: Self.manifestAudioArtifacts(in: directory)
                    )
                }
            } catch {
                persistenceFailed = true
                reportPersistenceFailure(error, in: directory)
            }
        }
        sessionEmbeddings.removeAll()
        systemLevelReset()
        echoNoticeTask?.cancel()
        echoNoticeTask = nil
        echoNotice = nil
        silenceNotice = nil
        partialSegments = [:]
        partialTracker.reset()
        meetingAutoStopTracker.reset()
        lastAutoStopCheckAt = .distantPast
        viewingLiveSession = false
        isWhisperListening = false
        whisperBuffer.removeAll()
        whisperLatestPartial = ""
        resetDeviceRecoveryState()
        sessionTranslateEnabled = settings.autoTranslateMeeting
        finalizingRecordingID = nil
        currentCapturePlan = nil
        state = .idle
        // Composition root lands on the finished recording, publishes
        // sessionFinished, runs stop-time automation and asks any
        // whisper question against this recording (blueprint §2.8).
        if let rec = finishedRecording, let dir = finishedDirectory {
            onSessionFinished?(rec, finishedSegments, dir,
                               whisperQuestion, selectedIDAtStop)
        }
        suppressAutoPostProcessingOnStop = false
    }

    private func cleanupAfterFailure() {
        cancelScheduledPersist()
        let hadMic = micDesired
        resetDeviceRecoveryState()
        micRecorder?.stop()
        systemRecorder?.stop()
        asrEngine?.stop()
        micRecorder = nil
        systemRecorder = nil
        asrEngine = nil
        if hadMic {
            onMicCaptureActiveChanged?(false)
        }
        activeTrackOverride = nil
        activeCustomTitle = nil
        suppressAutoPostProcessingOnStop = false
        activeSessionID = nil
        finalizingRecordingID = nil
        if let dir = currentDirectory {
            if segments.isEmpty {
                try? FileManager.default.removeItem(at: dir)
            }
            store.unprotectDirectory(dir)
        }
        currentRecording = nil
        currentDirectory = nil
        currentCapturePlan = nil
    }

    private func appendPartial(_ segment: Segment, sessionID: UUID) {
        guard SessionLifecycle.acceptsCallback(
            sessionID: sessionID, activeSessionID: activeSessionID, state: state
        ), isActive || state == .stopping else { return }
        var segment = segment
        if segment.track == .mic {
            let systemActiveRecently = lastSystemActiveAt.map {
                Date().timeIntervalSince($0) < SpeakerphoneEchoGate.systemActiveWindowSeconds
            } ?? false
            if SpeakerphoneEchoGate.shouldSuppressMicPreview(
                systemActiveRecently: systemActiveRecently,
                micLevel: meter.micLevel,
                systemLevel: meter.systemLevel
            ) {
                partialSegments[.mic] = nil
                return
            }
        }
        if segment.track == .mic, let wakeStripper {
            guard let cleaned = wakeStripper(segment.text) else {
                partialSegments[segment.track] = nil
                return
            }
            segment.text = cleaned
            segment.rawText = cleaned
        }
        if isWhisperListening && segment.track == .mic {
            // Whisper is an annotation on the live transcript, not a
            // diversion: the same speech must still reach the record.
            // Speaker echo of the remote side is not the user's
            // question, though — keep it out of the whisper buffer.
            whisperLatestPartial = CrossTrackEchoFilter.isEcho(
                mic: segment,
                reference: systemReferenceSegments(around: segment.start))
                ? "" : segment.text
        }
        let (newlyCommitted, remaining) = partialTracker.processPartial(segment)
        if !newlyCommitted.isEmpty {
            commitFinalSegments(newlyCommitted)
        }
        var displayRemaining = remaining
        if segment.track == .mic, let remaining {
            let systemActiveRecently = lastSystemActiveAt.map {
                Date().timeIntervalSince($0) < SpeakerphoneEchoGate.systemActiveWindowSeconds
            } ?? false
            if SpeakerphoneEchoGate.shouldSuppressMicPreview(
                systemActiveRecently: systemActiveRecently,
                micLevel: meter.micLevel,
                systemLevel: meter.systemLevel
            ) || CrossTrackEchoFilter.isEcho(
                mic: remaining,
                reference: systemReferenceSegments(around: remaining.start)
            ) {
                displayRemaining = nil
            }
        }
        partialSegments[segment.track] = displayRemaining
        if segment.track == .system, let micPartial = partialSegments[.mic],
           CrossTrackEchoFilter.isEcho(
               mic: micPartial,
               reference: systemReferenceSegments(around: micPartial.start)) {
            // The system partial just revealed the mic preview as
            // echo (mic preview arrived first).
            partialSegments[.mic] = nil
        }
    }

    private func append(_ segment: Segment, sessionID: UUID) {
        // Accept the owning session's tail during `.stopping`; reject
        // stale callbacks from a previous session outright.
        guard SessionLifecycle.acceptsCallback(
            sessionID: sessionID, activeSessionID: activeSessionID, state: state
        ) else { return }
        var segment = segment
        if segment.track == .mic, let wakeStripper {
            guard let cleaned = wakeStripper(segment.text) else {
                partialSegments[segment.track] = nil
                return
            }
            segment.text = cleaned
            segment.rawText = cleaned
        }
        if isWhisperListening && segment.track == .mic {
            let clean = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Speaker echo must not become part of the question.
            if !clean.isEmpty,
               !CrossTrackEchoFilter.isEcho(
                   mic: segment,
                   reference: systemReferenceSegments(around: segment.start)) {
                whisperBuffer.append(clean)
            }
            whisperLatestPartial = ""
            // Fall through: whisper speech is also transcript speech.
        }
        partialSegments[segment.track] = nil
        silenceMonitor.noteActivity()
        if silenceNotice != nil { silenceNotice = nil }
        let finalSentences = settings.voiceprintEnabled
            ? TranscriptSplitter.splitAtSpeakerChanges(
                partialTracker.processFinal(segment), source: segment)
            : partialTracker.processFinal(segment)
        let evidenceIDs = partialTracker.takeFinalEvidenceSegmentIDs(for: segment.track)
        guard !finalSentences.isEmpty || !evidenceIDs.isEmpty else { return }
        commitFinalSegments(finalSentences, originalFinal: segment, earlyIDs: evidenceIDs)
    }

    /// Recent committed system sentences plus the live system
    /// partial — the authoritative reference for echo dedup.
    /// Empty when no system track is captured (memo / mic-only),
    /// which makes the filter a no-op.
    private func systemReferenceSegments(around start: Double) -> [Segment] {
        // Window around the mic start: long system utterances may
        // have started well before it, and the 2–3 sentence joins
        // need system sentences that start after it (mic VAD
        // merged what the system track split). Keep the nearest
        // 24 so a late mic final is not crowded out by newer
        // system sentences that cannot be its source.
        var reference: [Segment] = []
        var scanned = 0
        for segment in segments.reversed() {
            // segments is sorted by start; everything further is older.
            if segment.start < start - 90 { break }
            scanned += 1
            if scanned > 400 { break }
            if segment.track == .system, segment.start <= start + 30 {
                reference.append(segment)
            }
        }
        if reference.count > 24 {
            reference = Array(reference
                .sorted { abs($0.start - start) < abs($1.start - start) }
                .prefix(24))
        }
        reference.sort { $0.start < $1.start }
        if let systemPartial = partialSegments[.system] {
            reference.append(systemPartial)
        }
        return reference
    }

    /// First echo suppression shows the notice; repeats within the
    /// throttle window stay silent. Auto-expires so it never goes
    /// stale on screen (e.g. after switching to headphones).
    private func noteEchoSuppressed() {
        let now = Date()
        guard CrossTrackEchoFilter.shouldShowNotice(
            lastShownAt: lastEchoNoticeAt, now: now) else { return }
        lastEchoNoticeAt = now
        echoNotice = settings.l10n.t("session.echoDeduped")
        echoNoticeTask?.cancel()
        echoNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.echoNotice = nil
        }
    }

    func dismissEchoNotice() {
        echoNoticeTask?.cancel()
        echoNoticeTask = nil
        echoNotice = nil
    }

    static func transientCleanedSegments(_ segments: inout [Segment]) {
        for index in segments.indices {
            segments[index].tempEmbedding = nil
            segments[index].speakerWindows = []
        }
    }

    static func refinedSegments(
        _ snapshot: [Segment], embeddings: [UUID: [Float]],
        profiles: [SpeakerProfile], isChinese: Bool
    ) async -> [Segment] {
        await Task.detached(priority: .utility) {
            var refined = snapshot
            SpeakerTimeline.refine(
                segments: &refined,
                embeddings: embeddings,
                profiles: profiles,
                isChinese: isChinese
            )
            return refined
        }.value
    }

    private func applyRefinedSpeakerIdentities(from refined: [Segment]) {
        var byID: [UUID: Segment] = [:]
        byID.reserveCapacity(refined.count)
        for segment in refined {
            byID[segment.id] = segment
        }
        var updatedSegments = segments
        for index in updatedSegments.indices {
            guard !updatedSegments[index].speakerLocked,
                  let updated = byID[updatedSegments[index].id] else { continue }
            updatedSegments[index].speakerID = updated.speakerID
            updatedSegments[index].speakerName = updated.speakerName
            updatedSegments[index].speakerRole = updated.speakerRole
        }
        segments = updatedSegments
    }

    private func commitFinalSegments(
        _ incoming: [Segment],
        originalFinal: Segment? = nil,
        earlyIDs: [UUID] = []
    ) {
        var incoming = incoming
        let earlyTargets = earlyIDs.compactMap { id in
            segments.first(where: { $0.id == id })
        }
        guard !incoming.isEmpty || !earlyTargets.isEmpty else { return }
        let first = incoming.first ?? earlyTargets[0]
        // Reference snapshot before this batch lands, shared by the
        // mic-suppression and system-retro-removal paths below.
        // Batches are single-track today (split from one segment),
        // but neither path assumes it.
        let reference = systemReferenceSegments(
            around: incoming.map { $0.start }.min() ?? first.start)
        if incoming.contains(where: { $0.track == .mic }),
           !reference.isEmpty {
            // Speaker echo: suppress before voiceprint resolution,
            // persistence, event bus, minutes/translation/Scout —
            // a suppressed sentence reaches none of them.
            let (kept, suppressed) = CrossTrackEchoFilter.partitionMicSegments(
                incoming, reference: reference)
            if !suppressed.isEmpty { noteEchoSuppressed() }
            for segment in suppressed {
                sessionEmbeddings[segment.id] = nil
            }
            incoming = kept
        }
        guard !incoming.isEmpty || !earlyTargets.isEmpty else { return }
        var evidenceTargets = earlyTargets + incoming
        if settings.voiceprintEnabled {
            SpeakerTimeline.attribute(
                source: originalFinal ?? incoming.first ?? earlyTargets[0],
                sentences: &evidenceTargets,
                embeddings: &sessionEmbeddings,
                tracker: speakerTracker,
                profiles: voiceprints.profiles,
                isChinese: settings.l10n.isChinese
            )
        } else {
            for id in earlyIDs { sessionEmbeddings[id] = nil }
        }
        Self.transientCleanedSegments(&evidenceTargets)
        for target in evidenceTargets {
            if let index = segments.firstIndex(where: { $0.id == target.id }) {
                segments[index] = target
            }
        }
        let resolved = evidenceTargets.filter { target in
            incoming.contains(where: { $0.id == target.id })
        }
        if resolved.isEmpty {
            schedulePersist()
            return
        }
        for seg in resolved {
            if originalFinal == nil {
                segments.append(seg)
                continue
            }
            let beforeCount = segments.count
            let beforeLastID = segments.last?.id
            TranscriptCoalescer.coalesce(seg, into: &segments)
            if segments.count == beforeCount,
               let keptID = beforeLastID,
               segments.last?.id == keptID,
               keptID != seg.id,
               let incomingEmb = sessionEmbeddings.removeValue(forKey: seg.id) {
                if let existingEmb = sessionEmbeddings[keptID] {
                    sessionEmbeddings[keptID] = VoiceprintVector.mergeCentroid(
                        existing: existingEmb,
                        existingCount: 1,
                        newSamples: [incomingEmb]
                    )
                } else {
                    sessionEmbeddings[keptID] = incomingEmb
                }
            }
        }
        segments.sort { $0.start < $1.start }
        if resolved.contains(where: { $0.track == .system }) {
            // The mic final sometimes wins the race against the
            // system final for the same remote sentence. Remove
            // the just-committed mic echo from the live transcript
            // and re-persist below; past sessions are untouched.
            let windowStart = (resolved.map { $0.start }.min() ?? first.start) - 1
            let windowEnd = (resolved.map { $0.end }.max() ?? first.end)
                + CrossTrackEchoFilter.maxEchoStartLagSeconds
            let recentMic = segments.filter {
                $0.track == .mic && $0.start >= windowStart && $0.start <= windowEnd
            }
            let echoIDs = CrossTrackEchoFilter.echoSegmentIDs(
                in: recentMic, reference: reference + resolved)
            if !echoIDs.isEmpty {
                let removed = segments.filter { echoIDs.contains($0.id) }
                segments.removeAll { echoIDs.contains($0.id) }
                for id in echoIDs { sessionEmbeddings[id] = nil }
                // The echo may have reached the whisper buffer
                // before the system final revealed it; it is not
                // the user's question.
                whisperBuffer.removeAll {
                    CrossTrackEchoFilter.isMostlyEchoText(
                        $0, removed: removed)
                }
                if CrossTrackEchoFilter.isMostlyEchoText(
                    whisperLatestPartial, removed: removed) {
                    whisperLatestPartial = ""
                }
                noteEchoSuppressed()
            }
        }
        schedulePersist()
        if let recID = currentRecording?.id {
            eventBus.publish(.transcriptCommitted(segments: resolved, recordingID: recID))
        }
        // Live minutes + live translation are intelligence-domain
        // subscribers, wired by the composition root. Backfill comes
        // back through applyTranslation(segmentID:...) by segment id.
        if let recording = currentRecording, let directory = currentDirectory {
            onSegmentsCommitted?(resolved, recording, directory, segments)
        }
    }

    /// Translation backfill from the intelligence store, addressed
    /// by segment id so a late result can never land on the wrong
    /// utterance; unknown ids (session already replaced) drop.
    func applyTranslation(segmentID: UUID, translation: String?, error: String?) {
        guard isActive || isFinalizing,
              let index = segments.firstIndex(where: { $0.id == segmentID })
        else { return }
        if let translation {
            segments[index].translation = translation
            schedulePersist()
        } else if let error {
            segments[index].translationError = error
        }
    }

    /// Embeddings collected this session (read-only snapshot for tagging).
    var currentSessionEmbeddings: [UUID: [Float]] {
        sessionEmbeddings
    }

    /// Embeddings collected this session for the given segments
    /// (speaker tagging reads them via the composition root).
    func embeddings(forSegmentIDs ids: [UUID]) -> [[Float]] {
        ids.compactMap { sessionEmbeddings[$0] }
    }

    /// Apply a speaker identity to an explicit set of live segments.
    /// Returns false when no live segment matched.
    @discardableResult
    func applySpeakerTag(
        segmentIDs: Set<UUID>,
        profileID: String?,
        name: String,
        role: String?
    ) -> Bool {
        var updated = segments
        var matched = false
        for index in updated.indices where segmentIDs.contains(updated[index].id) {
            updated[index].speakerID = profileID ?? updated[index].speakerID
            updated[index].speakerName = name
            updated[index].speakerRole = role
            updated[index].speakerLocked = true
            matched = true
        }
        return matched && persistSpeakerSegments(updated)
    }

    @discardableResult
    func applySpeakerIdentityEdits(
        _ edits: [SpeakerIdentityEdit],
        recordingID: String,
        directory: URL
    ) -> Bool {
        guard currentRecording?.id == recordingID,
              currentDirectory?.standardizedFileURL == directory.standardizedFileURL,
              !edits.isEmpty else { return false }
        guard let updated = VoiceprintEditPolicy.applying(edits, to: segments) else { return false }
        return persistSpeakerSegments(updated)
    }

    func publishPersistedSpeakerSegments(_ updated: [Segment]) {
        cancelScheduledPersist()
        segments = updated
    }

    @discardableResult
    private func persistSpeakerSegments(_ updated: [Segment]) -> Bool {
        guard isActive, !isImportingMedia,
              let recording = currentRecording,
              let directory = currentDirectory else { return false }
        do {
            try ensureSessionStorageReady(
                for: recording,
                in: directory,
                lifecycle: activeManifestLifecycle
            )
            try VoiceprintTransaction.perform(store: voiceprints, directories: [directory]) {
                try store.saveSegmentsOnly(updated, in: directory)
            }
            publishPersistedSpeakerSegments(updated)
            return true
        } catch {
            let message = settings.l10n.tf("voiceprint.transactionFailed", error.localizedDescription)
            persistenceNotice = message
            onError?(message)
            return false
        }
    }

    /// Sync updated profile metadata onto matching live segments.
    func syncSpeakerProfile(id: String, name: String, role: String?) {
        var updated = segments
        var matched = false
        for index in updated.indices where updated[index].speakerID == id {
            updated[index].speakerName = name
            updated[index].speakerRole = role
            matched = true
        }
        if matched { persistSpeakerSegments(updated) }
    }

    /// Reassign segments when two voiceprint profiles are merged.
    func replaceSpeakerProfile(fromID: String, toID: String, name: String, role: String?) {
        var updated = segments
        var matched = false
        for index in updated.indices where updated[index].speakerID == fromID {
            updated[index].speakerID = toID
            updated[index].speakerName = name
            updated[index].speakerRole = role
            matched = true
        }
        if matched { persistSpeakerSegments(updated) }
    }

    /// Unbind deleted voiceprint profile ID on live segments while preserving speaker display labels.
    func clearSpeakerProfile(id: String) {
        var updated = segments
        var matched = false
        for index in updated.indices where updated[index].speakerID == id {
            updated[index].speakerID = nil
            matched = true
        }
        if matched { persistSpeakerSegments(updated) }
    }

    /// Update a live segment's text inline (user typo/term correction).
    func updateSegmentText(id: UUID, text: String) {
        guard let idx = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[idx].text = text
        schedulePersist()
    }

    private func schedulePersist() {
        let clock = ContinuousClock()
        guard let ticket = persistSchedule.schedule(
            sessionID: activeSessionID, state: state, now: clock.now
        ) else { return }
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let action = self?.scheduledPersistAction(for: ticket, now: clock.now) {
                switch action {
                case .discard:
                    return
                case .sleep(let deadline):
                    do { try await clock.sleep(until: deadline, tolerance: .zero) } catch { return }
                case .save:
                    self?.persistTask = nil
                    self?.persist()
                    return
                }
            }
        }
    }

    private func scheduledPersistAction(
        for ticket: LivePersistenceSchedule.Ticket, now: ContinuousClock.Instant
    ) -> LivePersistenceSchedule.Action {
        persistSchedule.action(for: ticket, activeSessionID: activeSessionID, state: state, now: now)
    }

    private func cancelScheduledPersist() {
        persistSchedule.cancel()
        persistTask?.cancel()
        persistTask = nil
    }

    func ownsRecording(id: String) -> Bool {
        if activeOperationRecordingID == id {
            return true
        }
        if SessionPolicy.isSessionBusy(state: state, isImportingMedia: isImportingMedia) {
            return currentRecording?.id == id || finalizingRecordingID == id
        }
        return false
    }

    private var activeManifestLifecycle: RecordingLifecycle {
        state == .stopping ? .stopping : .recording
    }

    @discardableResult
    private func ensureSessionStorageReady(
        for recording: Recording,
        in directory: URL,
        lifecycle: RecordingLifecycle
    ) throws -> Bool {
        let recreated = try store.ensureDirectoryAndManifest(
            for: recording,
            in: directory,
            lifecycle: lifecycle,
            capturePlan: currentCapturePlan
        )
        if recreated {
            try store.save(recording: recording, segments: segments, in: directory)
        }
        return recreated
    }

    private func persist() {
        guard let recording = currentRecording, let directory = currentDirectory else { return }
        do {
            let recreated = try ensureSessionStorageReady(
                for: recording,
                in: directory,
                lifecycle: activeManifestLifecycle
            )
            if !recreated {
                try store.save(recording: recording, segments: segments, in: directory,
                               includeMarkdown: false)
            }
            persistenceNotice = nil
        } catch {
            reportPersistenceFailure(error, in: directory)
        }
    }

    private func reportPersistenceFailure(_ error: Error, in directory: URL) {
        let detail = SessionLifecycle.normalizedFailureDetail(error.localizedDescription)
        let message = settings.l10n.tf("session.persistenceFailed", detail)
        persistenceNotice = message
        onError?(message)
        try? store.updateManifest(
            in: directory,
            lifecycle: .recoverable,
            failureMessage: detail
        )
    }


    private static func manifestAudioArtifacts(in directory: URL) -> Set<RecordingArtifact> {
        var artifacts = Set<RecordingArtifact>()
        if AudioFileCommit.isReadable(directory.appendingPathComponent("system.m4a")) {
            artifacts.insert(.systemAudio)
        }
        if AudioFileCommit.isReadable(directory.appendingPathComponent("mic.m4a")) {
            artifacts.insert(.micAudio)
        }
        return artifacts
    }

    private func systemLevelReset() {
        meter.systemLevel = 0
        meter.micLevel = 0
        lastSystemActiveAt = nil
    }

    var elapsedLabel: String {
        meter.elapsedLabel
    }

    /// Last lines for the floating panel, including live previews.
    /// Live segments for the active recording session (always reflects the
    /// ongoing session even when browsing history in the main window).
    var liveSegments: [Segment] {
        (segments + partialSegments.values).sorted { $0.start < $1.start }
    }

    var recentSegments: [Segment] {
        Array(liveSegments.suffix(4))
    }


    // MARK: - Levels

    private static func rawRMSLevel(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let frames = Int(buffer.frameLength)
        var sum: Float = 0
        let channelCount = Int(buffer.format.channelCount)
        for channel in 0..<channelCount {
            for frame in stride(from: 0, to: frames, by: 16) {
                let sample = channels[channel][frame]
                sum += sample * sample
            }
        }
        let count = Float(max(frames / 16, 1) * channelCount)
        return Double(sqrt(sum / count))
    }
}

/// Throttles level callbacks from audio threads to about 10 per second.
final class LevelThrottler {
    private var lastReport: [Track: Date] = [:]
    private let lock = NSLock()

    func shouldReport(_ track: Track) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if let last = lastReport[track], now.timeIntervalSince(last) < 0.1 {
            return false
        }
        lastReport[track] = now
        return true
    }
}
