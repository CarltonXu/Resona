import AVFoundation
import Combine
import AppKit
import UniformTypeIdentifiers
import Foundation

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

/// Single source of truth for UI state and the capture session lifecycle.
/// One session pipeline serves both recording kinds: a meeting captures
/// system + mic per settings and translates live; a memo captures mic
/// only and feeds the insight layer instead. Kind is a parameter, never
/// a second code path.
@MainActor
final class AppState: ObservableObject {
    // MARK: - Session
    @Published var state: SessionState = .idle
    @Published var currentKind: RecordingKind = .meeting
    @Published var segments: [Segment] = []
    /// Streaming previews of the in-progress utterance, one per track.
    /// Display-only: never persisted, replaced by the final segment.
    @Published var partialSegments: [Track: Segment] = [:]
    // Detail-page collapsible sections (history review stays uncluttered).
    @Published var insightExpanded: Bool = false
    @Published var qaExpanded: Bool = false
    /// Floating panel collapsed/expanded + detail tab (presentation
    /// state; moves with the presentation slice).
    @Published var overlayCollapsed: Bool = false
    @Published var overlayExpanded: Bool = false
    @Published var detailTab: String = "transcript" // "minutes" | "transcript"
    /// Selected settings section (custom static sidebar navigation).
    @Published var settingsTab: String = "general"
    @Published var lastError: String?
    /// High-frequency levels & elapsed timer isolated from AppState.
    let meter = LiveMeterState()

    // MARK: - Library
    /// Composition root holds the library store; views observe it
    /// directly (blueprint §5.3 slice 3 — no objectWillChange forwarding).
    let library: LibraryStore
    /// Composition root holds the intelligence store; views observe
    /// it directly (blueprint §5.3 slice 4 — no forwarding).
    let intelligence: IntelligenceStore
    var displayedMinutesMarkdown: String {
        ((isActive || isFinalizing) && viewingLiveSession)
            ? intelligence.liveMinutesMarkdown
            : library.selectedMinutesMarkdown
    }
    /// Composition root holds the update store; views observe it directly
    /// (blueprint §5.3 sample slice — no objectWillChange forwarding).
    let updater = UpdateService()
    @Published var showUpdateSheet: Bool = false

    // MARK: - Onboarding / engine setup
    /// Composition root holds the setup store; views observe it directly
    /// (blueprint §5.3 slice 2 — no objectWillChange forwarding).
    let setup: SetupStore
    @Published var isRecordingHotKey: Bool = false
    private var hotKeyMonitor: Any?

    @Published var isImportingMedia: Bool = false
    @Published var importProgress: Double = 0
    @Published var importMediaTitle: String = ""
    @Published var importStatusText: String = ""
    @Published var viewingLiveSession: Bool = false
    @Published var sessionTranslateEnabled: Bool = true
    var importTask: Task<Void, Never>?

    let settings = AppSettings()
    let store = RecordingStore()
    let eventBus = ResonaEventBus()
    let voiceprints = VoiceprintStore()
    @Published var taggingSegment: Segment?
    @Published var isWhisperListening: Bool = false
    private var whisperBuffer: [String] = []
    private var whisperLatestPartial: String = ""
    private let hotKey = HotKeyManager()

    private var systemRecorder: SystemTapRecorder?
    private var micRecorder: MicrophoneRecorder?
    private var asrEngine: ASREngine?
    private var converters: [Track: PCM16Converter] = [.system: PCM16Converter(), .mic: PCM16Converter()]
    private var currentRecording: Recording?
    private var currentDirectory: URL?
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
    private var updateCheckTask: Task<Void, Never>?
    private var lastUpdateCheckAt: Date = .distantPast
    private var startedAt: Date?
    private var accumulatedElapsed: TimeInterval = 0
    private let levelThrottler = LevelThrottler()
    private let partialTracker = PartialCommitTracker()
    private let speakerTracker = SessionSpeakerTracker()
    private var sessionEmbeddings: [UUID: [Float]] = [:]
    private var cancellables: Set<AnyCancellable> = []

    init() {
        setup = SetupStore(settings: settings)
        library = LibraryStore(store: store, settings: settings)
        intelligence = IntelligenceStore(
            settings: settings, library: library, store: store, eventBus: eventBus)
        // Forward settings changes so views observing AppState refresh
        // when toggles/sliders change in Settings or the floating bar.
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        voiceprints.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        library.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.viewingLiveSession = false
            self.intelligence.selectionChanged()
        }
        intelligence.onError = { [weak self] message in
            self?.lastError = message
        }
        intelligence.liveDirectoryProvider = { [weak self] recordingID in
            guard let self, self.currentRecording?.id == recordingID else { return nil }
            return self.currentDirectory
        }
        intelligence.sessionIsMeeting = { [weak self] in
            self?.currentKind == .meeting
        }
        intelligence.liveSegmentsProvider = { [weak self] in
            self?.segments ?? []
        }
        intelligence.liveRecordingIDProvider = { [weak self] in
            guard let self, self.isActive || self.isFinalizing else { return nil }
            return self.currentRecording?.id
        }
        library.onError = { [weak self] message in
            self?.lastError = message
        }
        sessionTranslateEnabled = settings.autoTranslateMeeting
        settings.applyAppearance()
        store.pruneEmptyInterruptedRecordings()
        setup.onMicPermissionGranted = { [weak self] in
            guard let self else { return }
            if self.lastError == self.settings.l10n.t("error.micDenied") {
                self.lastError = nil
            }
        }
        setup.refreshPermissions()
        setup.refreshEngineReady()
        library.refresh()
        hotKey.onPressed = { [weak self] in
            Task { @MainActor in self?.toggleMemo() }
        }
        applyHotKeySetting()
        settings.$memoHotKeyEnabled
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyHotKeySetting() }
            }
            .store(in: &cancellables)
        settings.$memoHotKeyCode
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyHotKeySetting() }
            }
            .store(in: &cancellables)
        settings.$memoHotKeyModifiers
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyHotKeySetting() }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
            .merge(with: NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.setup.refreshPermissions()
                    self?.maybeAutoCheckUpdates()
                }
            }
            .store(in: &cancellables)

        if settings.hasCompletedOnboarding && settings.autoCheckUpdates {
            updateCheckTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                while !Task.isCancelled {
                    guard let self else { break }
                    self.maybeAutoCheckUpdates(forceIntervalBypass: self.lastUpdateCheckAt == .distantPast)
                    try? await Task.sleep(for: .seconds(1800))
                }
            }
        }
    }

    private func maybeAutoCheckUpdates(forceIntervalBypass: Bool = false) {
        guard settings.hasCompletedOnboarding,
              settings.autoCheckUpdates,
              !setup.showOnboarding
        else { return }
        if !forceIntervalBypass && Date().timeIntervalSince(lastUpdateCheckAt) < 900 {
            return
        }
        lastUpdateCheckAt = Date()
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.updater.checkForUpdates(
                manual: false,
                skippedVersion: self.settings.skippedUpdateVersion
            )
        }
    }

    func checkForUpdates(manual: Bool = true) {
        lastUpdateCheckAt = Date()
        Task { @MainActor in
            if let release = await updater.checkForUpdates(
                manual: manual,
                skippedVersion: manual ? "" : settings.skippedUpdateVersion
            ) {
                if manual {
                    showUpdateSheet = true
                } else if !isActive {
                    showUpdateSheet = true
                }
                _ = release
            }
        }
    }

    func skipAvailableUpdate() {
        if let release = updater.availableRelease {
            settings.skippedUpdateVersion = release.version
            updater.dismissAvailable()
        }
        showUpdateSheet = false
    }

    func returnToLiveSession() {
        guard isActive else { return }
        viewingLiveSession = true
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
            askCopilot(question)
        }
    }

    /// Minutes for the live session or the selected recording —
    /// composition root resolves the target, intelligence executes.
    func generateMinutes() {
        let targetRecording = isActive ? currentRecording : library.selectedRecording
        let targetSegments = isActive ? segments : library.selectedSegments
        let targetDir = isActive ? currentDirectory
            : targetRecording.map { store.directory(for: $0) }
        guard let recording = targetRecording, let directory = targetDir else { return }
        intelligence.generateMinutes(
            recording: recording, segments: targetSegments,
            directory: directory, isFinal: !isActive, live: isActive)
    }

    func copyMinutes() {
        intelligence.copyMinutes(displayedMinutesMarkdown)
    }

    func askCopilot(_ question: String) {
        askCopilot(
            question,
            contextSegments: isActive ? segments : library.selectedSegments,
            recordingID: isActive ? currentRecording?.id : library.selectedRecordingID)
    }

    /// Explicit-context variant: stop-finalization asks against the
    /// just-finished recording even if the user reselected another one
    /// while the tail was draining.
    func askCopilot(_ question: String, contextSegments: [Segment], recordingID: String?) {
        intelligence.askCopilot(
            question: question, contextSegments: contextSegments, recordingID: recordingID)
    }

    func tagSpeaker(
        for segment: Segment,
        existingProfileID: String?,
        name: String,
        role: String,
        relationship: String,
        notes: String
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty || existingProfileID != nil else { return }

        let targetSpeakerID = segment.speakerID
        let inLive = isActive && viewingLiveSession
        let targetSegments = inLive ? segments : library.selectedSegments

        var collectedEmbeddings: [[Float]] = []
        if inLive {
            for seg in targetSegments where (targetSpeakerID != nil && seg.speakerID == targetSpeakerID) || seg.id == segment.id {
                if let emb = sessionEmbeddings[seg.id] {
                    collectedEmbeddings.append(emb)
                }
            }
        } else if let rec = library.selectedRecording {
            let saved = voiceprints.loadRecordingEmbeddings(in: store.directory(for: rec))
            for seg in targetSegments where (targetSpeakerID != nil && seg.speakerID == targetSpeakerID) || seg.id == segment.id {
                if let emb = saved[seg.id] {
                    collectedEmbeddings.append(emb)
                }
            }
        }

        let profile: SpeakerProfile
        if let existingProfileID,
           let existing = voiceprints.profiles.first(where: { $0.id == existingProfileID }) {
            profile = voiceprints.upsertProfile(
                existingID: existing.id,
                name: trimmedName.isEmpty ? existing.name : trimmedName,
                role: role.isEmpty ? existing.role : role,
                relationship: relationship.isEmpty ? existing.relationship : relationship,
                notes: notes,
                embeddings: collectedEmbeddings
            )
        } else {
            profile = voiceprints.upsertProfile(
                name: trimmedName,
                role: role,
                relationship: relationship,
                notes: notes,
                embeddings: collectedEmbeddings
            )
        }

        let roleVal = profile.role.isEmpty ? nil : profile.role
        if inLive {
            for i in segments.indices where (targetSpeakerID != nil && segments[i].speakerID == targetSpeakerID) || segments[i].id == segment.id {
                segments[i].speakerID = profile.id
                segments[i].speakerName = profile.name
                segments[i].speakerRole = roleVal
            }
            schedulePersist()
        } else if let rec = library.selectedRecording {
            library.updateSelectedSegments(for: rec.id) { selected in
                for i in selected.indices where (targetSpeakerID != nil && selected[i].speakerID == targetSpeakerID) || selected[i].id == segment.id {
                    selected[i].speakerID = profile.id
                    selected[i].speakerName = profile.name
                    selected[i].speakerRole = roleVal
                }
            }
            try? store.save(recording: rec, segments: library.selectedSegments, in: store.directory(for: rec))
        }

        eventBus.publish(.speakerTagged(speakerID: profile.id, name: profile.name))
        taggingSegment = nil
    }

    private func applyHotKeySetting() {
        if settings.memoHotKeyEnabled {
            hotKey.register(keyCode: settings.memoHotKeyCode,
                            modifiers: settings.memoHotKeyModifiers)
        } else {
            hotKey.unregister()
        }
    }

    func toggleHotKeyRecording() {
        if isRecordingHotKey {
            stopHotKeyRecording()
        } else {
            isRecordingHotKey = true
            hotKey.unregister()
            hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 { // Escape cancels
                    Task { @MainActor in self.stopHotKeyRecording() }
                    return nil
                }
                let mods = AppSettings.carbonModifiers(from: event.modifierFlags)
                guard mods != 0 else { return nil }
                Task { @MainActor in
                    self.settings.memoHotKeyCode = UInt32(event.keyCode)
                    self.settings.memoHotKeyModifiers = mods
                    self.stopHotKeyRecording()
                }
                return nil
            }
        }
    }

    func stopHotKeyRecording() {
        isRecordingHotKey = false
        if let hotKeyMonitor {
            NSEvent.removeMonitor(hotKeyMonitor)
            self.hotKeyMonitor = nil
        }
        applyHotKeySetting()
    }

    // MARK: - Session control

    var isRecording: Bool { state == .recording }
    var isPaused: Bool { state == .paused }
    var isActive: Bool { isRecording || isPaused }
    /// Stop-finalization in progress: capture has ended but the tail is
    /// still draining. Entry points that assume no live session (media
    /// import, batch translation) must stay closed until this clears.
    var isFinalizing: Bool { state == .stopping }

    /// Main record button / menu item: toggles a meeting session.
    func toggle() {
        toggle(kind: .meeting)
    }

    /// Hot key / memo button: toggles a memo session. Never interrupts a
    /// running meeting — a stray Option+Space must not kill a recording.
    func toggleMemo() {
        if isActive {
            if currentKind == .memo { stop() }
        } else {
            start(kind: .memo)
        }
    }

    func toggle(kind: RecordingKind) {
        if isActive {
            stop()
        } else {
            start(kind: kind)
        }
    }

    func pause() {
        guard isRecording else { return }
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
        guard isPaused else { return }
        startedAt = Date()
        systemRecorder?.isPaused = false
        micRecorder?.isPaused = false
        state = .recording
    }

    func togglePause() {
        if isRecording { pause() } else if isPaused { resume() }
    }

    func start(kind: RecordingKind) {
        guard state == .idle || isError else { return }
        setup.refreshEngineReady()
        if !setup.engineReady {
            lastError = settings.l10n.t("error.engineNotReady")
            return
        }
        setup.refreshPermissions()
        if kind == .memo && !setup.hasMicrophoneDevice {
            lastError = settings.l10n.t("error.noMicDevice")
            return
        }
        state = .starting
        currentKind = kind
        lastError = nil
        segments = []
        partialSegments = [:]
        intelligence.beginSession()
        meter.elapsed = 0
        accumulatedElapsed = 0
        partialTracker.reset()
        speakerTracker.reset()
        sessionEmbeddings.removeAll()
        isWhisperListening = false
        whisperBuffer.removeAll()
        whisperLatestPartial = ""

        let tracks = captureTracks(for: kind)
        guard tracks.mic else {
            beginCapture(kind: kind)
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            beginCapture(kind: kind)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    self.setup.refreshPermissions()
                    guard granted else {
                        self.state = .idle
                        self.lastError = self.settings.l10n.t("error.micDenied")
                        return
                    }
                    self.beginCapture(kind: kind)
                }
            }
        case .denied, .restricted:
            setup.refreshPermissions()
            state = .idle
            lastError = settings.l10n.t("error.micDenied")
        @unknown default:
            state = .idle
            lastError = settings.l10n.t("error.micDenied")
        }
    }

    private var isError: Bool {
        if case .error = state { return true }
        return false
    }

    /// Tracks for a kind: memos are mic-only by definition; meetings
    /// follow the capture toggles (skipping mic when no hardware exists).
    private func captureTracks(for kind: RecordingKind) -> (system: Bool, mic: Bool) {
        switch kind {
        case .memo:
            return (system: false, mic: setup.hasMicrophoneDevice)
        case .meeting:
            return (system: settings.captureSystem,
                    mic: settings.captureMic && setup.hasMicrophoneDevice)
        }
    }

    private func beginCapture(kind: RecordingKind) {
        do {
            let tracks = captureTracks(for: kind)
            guard tracks.system || tracks.mic else {
                throw CaptureError.message(settings.l10n.t("error.noTrack"))
            }
            let (recording, directory) = try store.create(kind: kind)
            currentRecording = recording
            currentDirectory = directory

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
                    self.lastError = message
                }
            }
            try engine.start(settings: settings)
            self.asrEngine = engine
            setup.currentEngineLabel = engine.displayName

            let handler: PCMHandler = { [weak self] track, buffer in
                guard let self else { return }
                if self.levelThrottler.shouldReport(track) {
                    let level = Self.rmsLevel(buffer)
                    Task { @MainActor in
                        if track == .system {
                            self.meter.systemLevel = level
                        } else {
                            self.meter.micLevel = level
                        }
                    }
                }
                guard let converter = self.converters[track],
                      let pcm = converter.convert(buffer)
                else { return }
                engine.feed(track: track, pcm16: pcm)
            }

            converters = [.system: PCM16Converter(), .mic: PCM16Converter()]

            // Start microphone first so Bluetooth headsets settle into HFP
            // before SystemTapRecorder queries the active output format.
            if tracks.mic {
                let micRecorder = MicrophoneRecorder(handler: handler)
                try micRecorder.start(
                    outputURL: directory.appendingPathComponent("mic.m4a")
                )
                self.micRecorder = micRecorder
            }
            if tracks.system {
                let systemRecorder = SystemTapRecorder(handler: handler)
                try systemRecorder.start(
                    outputURL: directory.appendingPathComponent("system.m4a")
                )
                self.systemRecorder = systemRecorder
            }

            startedAt = Date()
            viewingLiveSession = true
            state = .recording
            eventBus.publish(.sessionStarted(recordingID: recording.id, kind: kind))
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let startedAt = self.startedAt {
                        self.meter.elapsed = self.accumulatedElapsed
                            + Date().timeIntervalSince(startedAt)
                    } else {
                        self.meter.elapsed = self.accumulatedElapsed
                    }
                }
            }
        } catch {
            cleanupAfterFailure()
            state = .error("\(error)")
            lastError = "\(error)"
        }
    }

    /// Stop capture and finalize asynchronously: recorders stop at once,
    /// but persistence/publication wait until the ASR engine has flushed
    /// its tail segment and every emitted callback has been applied.
    /// `state` stays `.stopping` meanwhile, which blocks starting a new
    /// session (see `start`) and hides the floating panel (not `isActive`).
    func stop() {
        guard isActive else { return }
        // beginCapture always mints an identity; the fallback only guards
        // against ever wedging in a recording state that cannot stop.
        let sessionID = activeSessionID ?? UUID()
        activeSessionID = sessionID
        state = .stopping
        timer?.invalidate()
        timer = nil
        persistTask?.cancel()
        persistTask = nil
        micRecorder?.stop()
        systemRecorder?.stop()
        micRecorder = nil
        systemRecorder = nil
        let engine = asrEngine
        asrEngine = nil
        let gate = callbackGate
        let selectedIDAtStop = library.selectedRecordingID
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
        // The drain timeout runs from stop initiation and races engine
        // stop itself: a hung engine must not wedge the app in
        // `.stopping` before the wait loop is even reached.
        let waitStart = Date()
        if let engine {
            // Native stop flushes synchronously on its queue; Python stop
            // closes stdin and the worker flushes before emitting `done`.
            Task.detached(priority: .userInitiated) {
                engine.stop()
            }
        } else {
            gate.markFlushComplete()
        }
        while !SessionLifecycle.shouldFinishFinalizing(
            flushCompleted: gate.snapshot.flushCompleted,
            inFlight: gate.snapshot.inFlight,
            elapsed: Date().timeIntervalSince(waitStart),
            timeout: 4.0
        ) {
            try? await Task.sleep(for: .milliseconds(20))
            guard activeSessionID == sessionID else { return }
        }
        guard activeSessionID == sessionID else { return }
        activeSessionID = nil
        finalizeTask = nil

        var finishedRecording: Recording?
        var finishedDirectory: URL?
        let finishedSegments = segments
        if var recording = currentRecording, let directory = currentDirectory {
            recording.endedAt = Date()
            currentRecording = recording
            try? store.save(recording: recording, segments: segments, in: directory)
            voiceprints.saveRecordingEmbeddings(sessionEmbeddings, in: directory)
            finishedRecording = recording
            finishedDirectory = directory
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
        sessionEmbeddings.removeAll()
        systemLevelReset()
        partialSegments = [:]
        partialTracker.reset()
        viewingLiveSession = false
        overlayExpanded = false
        isWhisperListening = false
        whisperBuffer.removeAll()
        whisperLatestPartial = ""
        sessionTranslateEnabled = settings.autoTranslateMeeting
        state = .idle
        library.refresh()
        // Land on the just-finished recording so insight generation is
        // one click away.
        if let rec = finishedRecording {
            // Land on the finished recording unless the user deliberately
            // selected another one while finalization was draining.
            if library.selectedRecordingID == selectedIDAtStop {
                library.select(id: rec.id)
            }
            if let dir = finishedDirectory {
                eventBus.publish(.sessionFinished(recording: rec, segments: finishedSegments, directory: dir))
                autoTitleAndSummarizeIfNeeded(
                    recording: rec, segments: finishedSegments, directory: dir
                )
                if let whisperQuestion {
                    askCopilot(
                        whisperQuestion,
                        contextSegments: finishedSegments,
                        recordingID: rec.id)
                }
            }
        }
    }

    private func autoTitleAndSummarizeIfNeeded(
        recording: Recording, segments: [Segment], directory: URL
    ) {
        intelligence.autoTitleAndSummarizeIfNeeded(
            recording: recording, segments: segments, directory: directory)
    }

    private func cleanupAfterFailure() {
        micRecorder?.stop()
        systemRecorder?.stop()
        asrEngine?.stop()
        micRecorder = nil
        systemRecorder = nil
        asrEngine = nil
        activeSessionID = nil
        if let dir = currentDirectory, segments.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
        currentRecording = nil
        currentDirectory = nil
    }

    private func appendPartial(_ segment: Segment, sessionID: UUID) {
        guard SessionLifecycle.acceptsCallback(
            sessionID: sessionID, activeSessionID: activeSessionID, state: state
        ), isActive || state == .stopping else { return }
        if isWhisperListening && segment.track == .mic {
            // Whisper is an annotation on the live transcript, not a
            // diversion: the same speech must still reach the record.
            whisperLatestPartial = segment.text
        }
        let (newlyCommitted, remaining) = partialTracker.processPartial(segment)
        if !newlyCommitted.isEmpty {
            commitFinalSegments(newlyCommitted)
        }
        partialSegments[segment.track] = remaining
    }

    private func append(_ segment: Segment, sessionID: UUID) {
        // Accept the owning session's tail during `.stopping`; reject
        // stale callbacks from a previous session outright.
        guard SessionLifecycle.acceptsCallback(
            sessionID: sessionID, activeSessionID: activeSessionID, state: state
        ) else { return }
        if isWhisperListening && segment.track == .mic {
            let clean = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { whisperBuffer.append(clean) }
            whisperLatestPartial = ""
            // Fall through: whisper speech is also transcript speech.
        }
        partialSegments[segment.track] = nil
        let finalSentences = partialTracker.processFinal(segment)
        guard !finalSentences.isEmpty else { return }
        commitFinalSegments(finalSentences)
    }

    private func commitFinalSegments(_ incoming: [Segment]) {
        var resolved = incoming
        if settings.voiceprintEnabled {
            let isChinese = settings.l10n.isChinese
            var sharedSpeaker: (id: String?, name: String?, role: String?)?
            for idx in resolved.indices {
                if resolved[idx].tempEmbedding != nil {
                    speakerTracker.resolve(
                        segment: &resolved[idx],
                        store: voiceprints,
                        isChinese: isChinese
                    )
                    if let emb = resolved[idx].tempEmbedding {
                        sessionEmbeddings[resolved[idx].id] = emb
                        resolved[idx].tempEmbedding = nil
                    }
                    sharedSpeaker = (resolved[idx].speakerID, resolved[idx].speakerName, resolved[idx].speakerRole)
                } else if let shared = sharedSpeaker {
                    resolved[idx].speakerID = shared.id
                    resolved[idx].speakerName = shared.name
                    resolved[idx].speakerRole = shared.role
                }
            }
        }
        segments.append(contentsOf: resolved)
        segments.sort { $0.start < $1.start }
        schedulePersist()
        if isActive, let recording = currentRecording, let directory = currentDirectory {
            intelligence.maybeUpdateLiveMinutes(
                recording: recording, segments: segments, directory: directory)
        }
        if let recID = currentRecording?.id {
            eventBus.publish(.transcriptCommitted(segments: resolved, recordingID: recID))
        }
        // Live translation is a meeting feature; memos go through the
        // insight layer after capture instead. Bounded queue in the
        // intelligence store (P1-8); backfill is segment-id addressed.
        guard currentKind == .meeting, sessionTranslateEnabled,
              intelligence.translationConfigured else { return }
        let context = Array(segments.suffix(4))
        let targetLang = settings.translationTargetLanguage
        for seg in resolved {
            intelligence.enqueueLiveTranslation(
                segment: seg, context: context, targetLanguage: targetLang
            ) { [weak self] translated, failure in
                guard let self,
                      let index = self.segments.firstIndex(where: { $0.id == seg.id })
                else { return }
                if let translated {
                    self.segments[index].translation = translated
                    self.schedulePersist()
                } else if let failure {
                    self.segments[index].translationError = failure
                }
            }
        }
    }

    /// Debounce disk writes during live capture so long meetings do not
    /// rewrite segments.json + recording.md on every single utterance.
    /// `stop()` flushes immediately.
    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func persist() {
        guard let recording = currentRecording, let directory = currentDirectory else { return }
        try? store.save(recording: recording, segments: segments, in: directory)
    }

    private func systemLevelReset() {
        meter.systemLevel = 0
        meter.micLevel = 0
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

    // MARK: - Library (composition-root orchestration only)

    /// Segments shown in the detail pane: live session while capturing,
    /// otherwise the selected library recording.
    var displayedSegments: [Segment] {
        guard (isActive || isFinalizing) && viewingLiveSession else { return library.selectedSegments }
        return liveSegments
    }

    func openDataFolder() {
        NSWorkspace.shared.open(store.rootURL.deletingLastPathComponent())
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Levels

    private static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Double {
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
        let rms = sqrt(sum / count)
        return min(Double(rms) * 4.0, 1.0)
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
