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
    // AI connection test state (onboarding + settings).
    @Published var aiTestRunning: Bool = false
    @Published var aiTestSuccess: Bool?
    @Published var aiTestMessage: String = ""
    /// Selected settings section (custom static sidebar navigation).
    @Published var settingsTab: String = "general"
    @Published var lastError: String?
    /// High-frequency levels & elapsed timer isolated from AppState.
    let meter = LiveMeterState()

    // MARK: - Library
    @Published var recordings: [Recording] = []
    @Published var libraryFilter: LibraryFilter = .all
    @Published var searchQuery: String = ""
    @Published var selectedRecordingID: String?
    @Published var selectedSegments: [Segment] = []
    @Published var selectedInsights: [Insight] = []
    @Published var selectedInsightIndex: Int = 0
    @Published var insightRunning: Bool = false
    @Published var insightError: String?
    @Published var storageBytes: Int64 = 0
    /// Floating panel collapsed to a capsule (waveform + timer).
    @Published var overlayCollapsed: Bool = false
    /// Floating panel expanded to a split two-column live transcript + minutes window.
    @Published var overlayExpanded: Bool = false
    // Rename / delete confirmation state (no State wrapper available).
    @Published var renamingRecordingID: String?
    @Published var renameDraft: String = ""
    @Published var deletingRecording: Recording?
    // Q&A over the selected recording.
    @Published var qaQuestion: String = ""
    @Published var selectedQAs: [QAEntry] = []
    @Published var qaError: String?
    @Published var qaRunning: Bool = false
    // Smart Minutes ("智能纪要") tab & live/saved Markdown state.
    @Published var detailTab: String = "transcript" // "minutes" | "transcript"
    @Published var liveMinutesMarkdown: String = ""
    @Published var selectedMinutesMarkdown: String = ""
    @Published var minutesRunning: Bool = false
    @Published var minutesError: String?
    private var lastMinutesSegmentCount: Int = 0
    private var lastMinutesUpdateAt: Date = .distantPast

    var displayedMinutesMarkdown: String {
        ((isActive || isFinalizing) && viewingLiveSession) ? liveMinutesMarkdown : selectedMinutesMarkdown
    }

    var selectedInsight: Insight? {
        guard selectedInsightIndex >= 0, selectedInsightIndex < selectedInsights.count else {
            return selectedInsights.first
        }
        return selectedInsights[selectedInsightIndex]
    }
    // Daily / weekly digest.
    @Published var digestRunning: Bool = false
    @Published var digestStatus: String?
    @Published var activePlaybackSegmentID: UUID?
    /// Aggregated home overview items (computed off-main-thread in refreshLibrary).
    @Published var weeklyRecordingCount: Int = 0
    @Published var recentSprouts: [(recordingID: String, text: String, isTodo: Bool)] = []
    let playback = PlaybackController()
    /// Composition root holds the update store; views observe it directly
    /// (blueprint §5.3 sample slice — no objectWillChange forwarding).
    let updater = UpdateService()
    @Published var showUpdateSheet: Bool = false

    // MARK: - Onboarding / engine setup
    /// Kept here because State property wrapper is unavailable with this CLT install.
    @Published var onboardingStep: Int = 0
    @Published var showOnboarding: Bool = false
    @Published var micPermissionGranted: Bool = false
    @Published var micPermissionDenied: Bool = false
    @Published var hasMicrophoneDevice: Bool = true
    @Published var micDeviceName: String = ""
    @Published var systemAudioAuthorized: Bool = false
    @Published var systemAudioCheckError: String?
    @Published var isRecordingHotKey: Bool = false
    @Published var setupRunning: Bool = false
    @Published var setupProgress: Double = 0
    @Published var setupStatus: String = ""
    @Published var setupDetail: String = ""
    @Published var setupUseMirror: Bool = false
    @Published var setupLog: String = ""
    @Published var engineReady: Bool = false
    @Published var currentEngineLabel: String = ""
    var setupTask: Task<Void, Never>?
    private var hotKeyMonitor: Any?

    @Published var isImportingMedia: Bool = false
    @Published var importProgress: Double = 0
    @Published var importMediaTitle: String = ""
    @Published var importStatusText: String = ""
    @Published var batchTranslating: Bool = false
    @Published var batchTranslateProgress: Double = 0
    @Published var viewingLiveSession: Bool = false
    @Published var sessionTranslateEnabled: Bool = true
    var importTask: Task<Void, Never>?

    let settings = AppSettings()
    let store = RecordingStore()
    let eventBus = ResonaEventBus()
    let voiceprints = VoiceprintStore()
    let connectors = ConnectorRegistry()
    private var scoutTentacle: ProactiveScoutTentacle?
    @Published var taggingSegment: Segment?
    @Published var liveSprouts: [LiveSproutItem] = []
    @Published var isWhisperListening: Bool = false
    @Published var copilotThinking: Bool = false
    @Published var copilotInput: String = ""
    @Published var connectorTestMessage: String = ""
    @Published var connectorTestSuccess: Bool?
    private var whisperBuffer: [String] = []
    private var whisperLatestPartial: String = ""
    private var llm: LLMClient
    private var translation: TranslationService
    private var insightService: InsightService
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
    private var libraryIndexTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?
    private var lastUpdateCheckAt: Date = .distantPast
    private var startedAt: Date?
    private var accumulatedElapsed: TimeInterval = 0
    private let levelThrottler = LevelThrottler()
    private let partialTracker = PartialCommitTracker()
    private let speakerTracker = SessionSpeakerTracker()
    private var sessionEmbeddings: [UUID: [Float]] = [:]
    /// Lowercased title + transcript per recording id, for library search.
    private var searchIndex: [String: String] = [:]

    private var cancellables: Set<AnyCancellable> = []

    init() {
        llm = LLMClient(settings: settings)
        translation = TranslationService(client: llm)
        insightService = InsightService(client: llm)
        let scout = ProactiveScoutTentacle(appState: self)
        self.scoutTentacle = scout
        eventBus.register(scout)
        // Forward settings changes so views observing AppState refresh
        // when toggles/sliders change in Settings or the floating bar.
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        voiceprints.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        playback.$activeSegmentID
            .receive(on: RunLoop.main)
            .assign(to: &$activePlaybackSegmentID)
        showOnboarding = !settings.hasCompletedOnboarding
        sessionTranslateEnabled = settings.autoTranslateMeeting
        settings.applyAppearance()
        store.pruneEmptyInterruptedRecordings()
        refreshPermissions()
        refreshEngineReady()
        refreshLibrary()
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
                    self?.refreshPermissions()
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
              !showOnboarding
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
        guard isActive, hasMicrophoneDevice else { return }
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

    func askCopilot(_ question: String) {
        askCopilot(
            question,
            contextSegments: isActive ? segments : selectedSegments,
            recordingID: isActive ? currentRecording?.id : selectedRecordingID)
    }

    /// Explicit-context variant: stop-finalization asks against the
    /// just-finished recording even if the user reselected another one
    /// while the tail was draining.
    func askCopilot(_ question: String, contextSegments: [Segment], recordingID: String?) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task { @MainActor [weak self] in
            await self?.scoutTentacle?.answerCopilot(
                question: trimmed,
                recentSegments: contextSegments,
                recordingID: recordingID
            )
        }
    }

    func testNotionConnector() {
        let token = settings.notionToken
        Task { @MainActor in
            let (ok, msg) = await NotionKnowledgeSource.testConnection(token: token)
            connectorTestSuccess = ok
            connectorTestMessage = msg
        }
    }

    func testFeishuConnector() {
        let appID = settings.feishuAppID
        let secret = settings.feishuAppSecret
        Task { @MainActor in
            let (ok, msg) = await FeishuKnowledgeSource.testConnection(appID: appID, appSecret: secret)
            connectorTestSuccess = ok
            connectorTestMessage = msg
        }
    }

    func testCustomConnector() {
        let url = settings.customConnectorURL
        let token = settings.customConnectorToken
        Task { @MainActor in
            let (ok, msg) = await CustomHTTPKnowledgeSource.testConnection(endpoint: url, token: token)
            connectorTestSuccess = ok
            connectorTestMessage = msg
        }
    }

    /// Persist a live sprout / Copilot answer into the recording's Q&A history
    /// so insights surfaced during the meeting remain available afterward.
    func persistSproutAsQA(_ item: LiveSproutItem, recordingID: String) {
        let dir: URL?
        if let rec = recordings.first(where: { $0.id == recordingID }) {
            dir = store.directory(for: rec)
        } else if currentRecording?.id == recordingID {
            dir = currentDirectory
        } else {
            dir = nil
        }
        guard let dir else { return }
        let prefix = item.isCopilotAnswer ? "[Copilot] " : "💡 "
        var answerText = item.answer
        if !item.sources.isEmpty {
            let refs = item.sources.map { "[\($0.sourceName)] \($0.title)" }.joined(separator: " · ")
            answerText += "\n\n> 来源：\(refs)"
        }
        let entry = QAEntry(
            question: prefix + item.title,
            answer: answerText,
            createdAt: Date(),
            model: llm.modelName
        )
        var existing = store.loadQAs(in: dir)
        existing.insert(entry, at: 0)
        try? store.saveQAs(existing, in: dir)
        if selectedRecordingID == recordingID {
            selectedQAs = existing
        }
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
        let targetSegments = inLive ? segments : selectedSegments

        var collectedEmbeddings: [[Float]] = []
        if inLive {
            for seg in targetSegments where (targetSpeakerID != nil && seg.speakerID == targetSpeakerID) || seg.id == segment.id {
                if let emb = sessionEmbeddings[seg.id] {
                    collectedEmbeddings.append(emb)
                }
            }
        } else if let rec = selectedRecording {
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
        } else if let rec = selectedRecording {
            for i in selectedSegments.indices where (targetSpeakerID != nil && selectedSegments[i].speakerID == targetSpeakerID) || selectedSegments[i].id == segment.id {
                selectedSegments[i].speakerID = profile.id
                selectedSegments[i].speakerName = profile.name
                selectedSegments[i].speakerRole = roleVal
            }
            try? store.save(recording: rec, segments: selectedSegments, in: store.directory(for: rec))
        }

        eventBus.publish(.speakerTagged(speakerID: profile.id, name: profile.name))
        taggingSegment = nil
    }

    func translateSelectedRecording() {
        guard !isActive, !isFinalizing, !batchTranslating, let rec = selectedRecording else { return }
        let service = TranslationService(client: LLMClient(settings: settings))
        guard service.isConfigured else { return }
        let dir = store.directory(for: rec)
        let pendingIndices = selectedSegments.indices.filter {
            (selectedSegments[$0].translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !pendingIndices.isEmpty else {
            settings.showTranslation = true
            return
        }

        batchTranslating = true
        batchTranslateProgress = 0
        settings.showTranslation = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            let total = Double(pendingIndices.count)
            let targetLang = self.settings.translationTargetLanguage
            for (step, idx) in pendingIndices.enumerated() {
                guard self.selectedRecordingID == rec.id else { break }
                let seg = self.selectedSegments[idx]
                let contextStart = max(0, idx - 3)
                let context = Array(self.selectedSegments[contextStart..<idx])
                if let translated = try? await service.translate(
                    seg, context: context, targetLanguage: targetLang
                ),
                   !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.selectedSegments[idx].translation = translated
                }
                self.batchTranslateProgress = Double(step + 1) / total
            }
            if self.selectedRecordingID == rec.id {
                try? self.store.save(recording: rec, segments: self.selectedSegments, in: dir)
            }
            self.batchTranslating = false
        }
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

    // MARK: - Engine / onboarding

    func refreshEngineReady() {
        autoRecoverEnginePaths()
        let fm = FileManager.default
        let vadReady = !settings.vadModelPath.isEmpty
            && fm.fileExists(atPath: settings.vadModelPath)
        let senseVoiceReady = !settings.modelDir.isEmpty
            && Self.isValidSenseVoiceDir(URL(fileURLWithPath: settings.modelDir))
        let whisperReady = !settings.whisperModelDir.isEmpty
            && Self.whisperModelFiles(in: URL(fileURLWithPath: settings.whisperModelDir)) != nil
        let modelsReady: Bool
        if settings.asrModelFamily == "whisper" {
            modelsReady = vadReady && whisperReady
        } else {
            modelsReady = vadReady && senseVoiceReady
        }
        // Native engine needs only the models; Python fallback also
        // needs its interpreter.
        let runtimeReady = NativeASRLibrary.isAvailable
            || (!settings.pythonPath.isEmpty
                && fm.fileExists(atPath: settings.pythonPath))
        engineReady = modelsReady && runtimeReady
        currentEngineLabel = ASREngineFactory.currentLabel(settings: settings)
    }

    var isVoiceprintModelInstalled: Bool {
        !settings.speakerModelPath.isEmpty
            && FileManager.default.fileExists(atPath: settings.speakerModelPath)
    }

    var isWhisperInstalled: Bool {
        !settings.whisperModelDir.isEmpty
            && Self.whisperModelFiles(in: URL(fileURLWithPath: settings.whisperModelDir)) != nil
    }

    func openEngineSetup() {
        onboardingStep = 3
        showOnboarding = true
    }

    func refreshPermissions() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        let hasCoreAudioInput = MicrophoneRecorder.hasValidDefaultInputDevice()
        hasMicrophoneDevice = hasCoreAudioInput && !discovery.devices.isEmpty
        micDeviceName = hasMicrophoneDevice ? (discovery.devices.first?.localizedName ?? "") : ""
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        micPermissionGranted = hasMicrophoneDevice && status == .authorized
        micPermissionDenied = hasMicrophoneDevice && (status == .denied || status == .restricted)
        if micPermissionGranted && lastError == settings.l10n.t("error.micDenied") {
            lastError = nil
        }
    }

    func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestMicPermission() {
        refreshPermissions()
        guard hasMicrophoneDevice else { return }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                self?.refreshPermissions()
                self?.micPermissionGranted = granted
            }
        }
    }

    /// Briefly initializes a silent SystemTapRecorder to trigger macOS's
    /// System Audio Recording TCC prompt during onboarding.
    func requestSystemAudioPermission() {
        systemAudioCheckError = nil
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("resona-perm-probe.wav")
        let probe = SystemTapRecorder { _, _ in }
        do {
            try probe.start(outputURL: tmpURL)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                probe.stop()
                try? FileManager.default.removeItem(at: tmpURL)
                self.systemAudioAuthorized = true
            }
        } catch {
            probe.stop()
            try? FileManager.default.removeItem(at: tmpURL)
            systemAudioAuthorized = false
            systemAudioCheckError = "\(error)"
        }
    }

    func openSystemAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func testAIConnection() {
        guard !aiTestRunning else { return }
        guard settings.translationConfigured else {
            aiTestSuccess = false
            aiTestMessage = settings.l10n.t("error.aiNotConfigured")
            return
        }
        aiTestRunning = true
        aiTestSuccess = nil
        aiTestMessage = ""
        let client = LLMClient(settings: settings)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ms = try await client.testConnection()
                self.aiTestSuccess = true
                self.aiTestMessage = self.settings.l10n.tf("ai.testSuccess", ms)
            } catch {
                self.aiTestSuccess = false
                self.aiTestMessage = "\(error)"
            }
            self.aiTestRunning = false
        }
    }

    func finishOnboarding() {
        settings.hasCompletedOnboarding = true
        showOnboarding = false
        onboardingStep = 0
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
        refreshEngineReady()
        if !engineReady {
            lastError = settings.l10n.t("error.engineNotReady")
            return
        }
        refreshPermissions()
        if kind == .memo && !hasMicrophoneDevice {
            lastError = settings.l10n.t("error.noMicDevice")
            return
        }
        state = .starting
        currentKind = kind
        lastError = nil
        segments = []
        partialSegments = [:]
        liveMinutesMarkdown = ""
        minutesError = nil
        lastMinutesSegmentCount = 0
        lastMinutesUpdateAt = .distantPast
        meter.elapsed = 0
        accumulatedElapsed = 0
        partialTracker.reset()
        speakerTracker.reset()
        sessionEmbeddings.removeAll()
        liveSprouts.removeAll()
        isWhisperListening = false
        whisperBuffer.removeAll()
        whisperLatestPartial = ""
        // Rebuild LLM services so fresh settings (provider/key) apply.
        llm = LLMClient(settings: settings)
        translation = TranslationService(client: llm)
        insightService = InsightService(client: llm)
        let scout = ProactiveScoutTentacle(appState: self)
        self.scoutTentacle = scout
        eventBus.register(scout)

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
                    self.refreshPermissions()
                    guard granted else {
                        self.state = .idle
                        self.lastError = self.settings.l10n.t("error.micDenied")
                        return
                    }
                    self.beginCapture(kind: kind)
                }
            }
        case .denied, .restricted:
            refreshPermissions()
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
            return (system: false, mic: hasMicrophoneDevice)
        case .meeting:
            return (system: settings.captureSystem,
                    mic: settings.captureMic && hasMicrophoneDevice)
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
            currentEngineLabel = engine.displayName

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
        let selectedIDAtStop = selectedRecordingID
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
        refreshLibrary()
        // Land on the just-finished recording so insight generation is
        // one click away.
        if let rec = finishedRecording {
            // Land on the finished recording unless the user deliberately
            // selected another one while finalization was draining.
            if selectedRecordingID == selectedIDAtStop {
                selectRecording(id: rec.id)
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
        recording: Recording,
        segments: [Segment],
        directory: URL
    ) {
        guard !segments.isEmpty, llm.isConfigured,
              settings.autoTitleOnStop || settings.autoSummaryOnStop || settings.autoMinutesOnStop
        else { return }
        let service = insightService
        let store = self.store
        let wantTitle = settings.autoTitleOnStop
        let wantSummary = settings.autoSummaryOnStop
        let wantMinutes = settings.autoMinutesOnStop
        Task { @MainActor [weak self] in
            guard let self else { return }
            if wantTitle || wantSummary {
                if let result = try? await service.summarizeTitleAndDescription(
                    recording: recording, segments: segments
                ) {
                    var updated = self.recordings.first { $0.id == recording.id } ?? recording
                    var changed = false
                    if wantTitle, let title = result.title, !title.isEmpty,
                       updated.title.hasPrefix(String(updated.id.prefix(4))) {
                        updated.title = title
                        changed = true
                    }
                    if wantSummary, let summary = result.summary, !summary.isEmpty {
                        updated.summary = summary
                        changed = true
                    }
                    if changed {
                        try? store.save(recording: updated, segments: segments, in: directory)
                        self.refreshLibrary()
                    }
                }
            }
            if wantMinutes {
                if let md = try? await service.generateMinutesMarkdown(
                    recording: recording,
                    segments: segments,
                    existingMarkdown: self.liveMinutesMarkdown,
                    isFinal: true
                ) {
                    try? store.saveMinutesMarkdown(md, in: directory)
                    if self.selectedRecordingID == recording.id {
                        self.selectedMinutesMarkdown = md
                    }
                }
            }
        }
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
        maybeUpdateLiveMinutes()
        if let recID = currentRecording?.id {
            eventBus.publish(.transcriptCommitted(segments: resolved, recordingID: recID))
        }
        // Live translation is a meeting feature; memos go through the
        // insight layer after capture instead.
        guard currentKind == .meeting, sessionTranslateEnabled, translation.isConfigured else { return }
        let context = segments
        let targetLang = settings.translationTargetLanguage
        for seg in resolved {
            Task { [weak self] in
                guard let self else { return }
                do {
                    let translated = try await self.translation.translate(
                        seg, context: context, targetLanguage: targetLang
                    )
                    if let index = self.segments.firstIndex(where: { $0.id == seg.id }) {
                        self.segments[index].translation = translated
                        self.schedulePersist()
                    }
                } catch {
                    if let index = self.segments.firstIndex(where: { $0.id == seg.id }) {
                        self.segments[index].translationError = "\(error)"
                    }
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

    // MARK: - Library

    var filteredRecordings: [Recording] {
        let query = searchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return recordings.filter { recording in
            guard libraryFilter.matches(recording.kind) else { return false }
            guard !query.isEmpty else { return true }
            return (searchIndex[recording.id] ?? recording.title.lowercased())
                .contains(query)
        }
    }

    var selectedRecording: Recording? {
        recordings.first { $0.id == selectedRecordingID }
    }

    /// Segments shown in the detail pane: live session while capturing,
    /// otherwise the selected library recording.
    var displayedSegments: [Segment] {
        guard (isActive || isFinalizing) && viewingLiveSession else { return selectedSegments }
        return liveSegments
    }

    func refreshLibrary() {
        recordings = store.list()
        if let selectedRecordingID,
           !recordings.contains(where: { $0.id == selectedRecordingID }) {
            self.selectedRecordingID = nil
            selectedSegments = []
            selectedInsights = []
            selectedInsightIndex = 0
            selectedQAs = []
        }
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let weeklyCount = recordings.filter { $0.startedAt >= weekAgo }.count
        weeklyRecordingCount = weeklyCount

        let snapshot = recordings
        let store = self.store
        libraryIndexTask?.cancel()
        libraryIndexTask = Task { [weak self] in
            let (bytes, index, sprouts) = await Task.detached(priority: .utility) {
                var built: [String: String] = [:]
                var collectedSprouts: [(recordingID: String, text: String, isTodo: Bool)] = []
                for recording in snapshot {
                    if Task.isCancelled { break }
                    let directory = store.directory(for: recording)
                    let text = store.loadSegments(in: directory)
                        .map { $0.text }
                        .joined(separator: " ")
                    built[recording.id] = (recording.title + " " + text).lowercased()
                    if collectedSprouts.count < 4,
                       let insight = store.loadInsight(in: directory) {
                        for todo in insight.todos where collectedSprouts.count < 4 {
                            collectedSprouts.append((recording.id, todo, true))
                        }
                        for idea in insight.ideas where collectedSprouts.count < 4 {
                            collectedSprouts.append((recording.id, idea, false))
                        }
                    }
                }
                return (store.totalBytes(), built, sprouts: collectedSprouts)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.storageBytes = bytes
            self.searchIndex = index
            self.recentSprouts = sprouts
        }
    }

    func selectRecording(id: String?) {
        viewingLiveSession = false
        selectedRecordingID = id
        insightError = nil
        qaError = nil
        minutesError = nil
        guard let recording = recordings.first(where: { $0.id == id }) else {
            selectedSegments = []
            selectedInsights = []
            selectedInsightIndex = 0
            selectedQAs = []
            selectedMinutesMarkdown = ""
            playback.load(directory: nil, segments: [])
            return
        }
        let directory = store.directory(for: recording)
        selectedSegments = store.loadSegments(in: directory)
        selectedInsights = store.loadInsights(in: directory)
        selectedInsightIndex = 0
        selectedQAs = store.loadQAs(in: directory)
        selectedMinutesMarkdown = store.loadMinutesMarkdown(in: directory)
        playback.load(directory: directory, segments: selectedSegments)
    }

    // MARK: - Smart Minutes (Live & On-Demand)

    private func maybeUpdateLiveMinutes() {
        guard isActive, settings.autoMinutesOnStop, llm.isConfigured, !minutesRunning else { return }
        let newCount = segments.count - lastMinutesSegmentCount
        let elapsedSince = Date().timeIntervalSince(lastMinutesUpdateAt)
        // First pass after >= 4 segments, subsequent passes every >= 6 segments & >= 25s.
        let shouldTrigger = lastMinutesSegmentCount == 0
            ? newCount >= 4
            : (newCount >= 6 && elapsedSince >= 25)
        guard shouldTrigger,
              let recording = currentRecording,
              let directory = currentDirectory else { return }
        lastMinutesSegmentCount = segments.count
        lastMinutesUpdateAt = Date()
        minutesRunning = true
        minutesError = nil
        let snapshot = segments
        let existing = liveMinutesMarkdown
        let service = insightService
        let store = self.store
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let md = try await service.generateMinutesMarkdown(
                    recording: recording,
                    segments: snapshot,
                    existingMarkdown: existing,
                    isFinal: false
                )
                self.liveMinutesMarkdown = md
                try? store.saveMinutesMarkdown(md, in: directory)
            } catch {
                self.minutesError = "\(error)"
            }
            self.minutesRunning = false
        }
    }

    func generateMinutes() {
        let targetRecording = isActive ? currentRecording : selectedRecording
        let targetSegments = isActive ? segments : selectedSegments
        let targetDir = isActive ? currentDirectory : targetRecording.map { store.directory(for: $0) }
        guard let recording = targetRecording, let directory = targetDir, !minutesRunning else { return }
        guard llm.isConfigured else {
            minutesError = settings.l10n.t("error.aiNotConfigured")
            return
        }
        minutesRunning = true
        minutesError = nil
        let existing = displayedMinutesMarkdown
        let isFinal = !isActive
        let service = insightService
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let md = try await service.generateMinutesMarkdown(
                    recording: recording,
                    segments: targetSegments,
                    existingMarkdown: existing,
                    isFinal: isFinal
                )
                try self.store.saveMinutesMarkdown(md, in: directory)
                if self.isActive {
                    self.liveMinutesMarkdown = md
                } else if self.selectedRecordingID == recording.id {
                    self.selectedMinutesMarkdown = md
                }
            } catch {
                self.minutesError = "\(error)"
            }
            self.minutesRunning = false
        }
    }

    func copyMinutes() {
        let md = displayedMinutesMarkdown
        guard !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        copyText(md)
    }

    // MARK: - Insight

    var insightConfigured: Bool { llm.isConfigured }

    func generateInsight() {
        guard let recording = selectedRecording, !insightRunning else { return }
        guard llm.isConfigured else {
            insightError = settings.l10n.t("error.aiNotConfigured")
            return
        }
        insightRunning = true
        insightError = nil
        let segments = selectedSegments
        let directory = store.directory(for: recording)
        Task { [weak self] in
            guard let self else { return }
            do {
                let insight = try await self.insightService.generate(
                    recording: recording, segments: segments
                )
                let updatedList = try self.store.appendInsight(insight, in: directory)
                if self.selectedRecordingID == recording.id {
                    self.selectedInsights = updatedList
                    self.selectedInsightIndex = 0
                }
                var updatedRec = recording
                var changed = false
                if self.settings.autoTitleOnStop,
                   let title = insight.title, !title.isEmpty,
                   recording.title.hasPrefix(String(recording.id.prefix(4))) {
                    updatedRec.title = title
                    changed = true
                }
                if self.settings.autoSummaryOnStop,
                   (updatedRec.summary ?? "").isEmpty {
                    updatedRec.summary = insight.summary
                    changed = true
                }
                if changed {
                    try? self.store.save(recording: updatedRec,
                                         segments: segments, in: directory)
                    self.refreshLibrary()
                }
            } catch {
                self.insightError = "\(error)"
            }
            self.insightRunning = false
        }
    }

    // MARK: - Library management

    var storageLabel: String {
        settings.l10n.tf("library.storage", RecordingStore.formatBytes(storageBytes))
    }

    func beginRename(_ recording: Recording) {
        renamingRecordingID = recording.id
        renameDraft = recording.title
    }

    func commitRename() {
        guard let id = renamingRecordingID,
              var recording = recordings.first(where: { $0.id == id })
        else { renamingRecordingID = nil; return }
        let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            recording.title = title
            let directory = store.directory(for: recording)
            try? store.save(recording: recording,
                            segments: store.loadSegments(in: directory),
                            in: directory)
            refreshLibrary()
        }
        renamingRecordingID = nil
    }

    func toggleFavorite(_ recording: Recording) {
        var updated = recording
        updated.isFavorite.toggle()
        let directory = store.directory(for: recording)
        try? store.save(recording: updated,
                        segments: store.loadSegments(in: directory),
                        in: directory)
        refreshLibrary()
    }

    func deleteRecording(_ recording: Recording) {
        if selectedRecordingID == recording.id {
            playback.load(directory: nil, segments: [])
            selectedRecordingID = nil
            selectedSegments = []
            selectedInsights = []
            selectedInsightIndex = 0
            selectedQAs = []
        }
        try? store.delete(recording: recording)
        deletingRecording = nil
        refreshLibrary()
    }

    func copyTranscript(_ recording: Recording) {
        let directory = store.directory(for: recording)
        let text = store.markdown(
            recording: recording,
            segments: store.loadSegments(in: directory),
            insight: store.loadInsight(in: directory)
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyTodos() {
        guard let insight = selectedInsight, !insight.todos.isEmpty else { return }
        let text = insight.todos.map { "- [ ] \($0)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func exportMarkdown(_ recording: Recording) {
        let directory = store.directory(for: recording)
        let text = store.markdown(
            recording: recording,
            segments: store.loadSegments(in: directory),
            insight: store.loadInsight(in: directory)
        )
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(recording.title).md"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    enum AudioExportMode {
        case system, mic, mixed
    }

    /// Export the original audio: one track as-is, or both tracks mixed
    /// down to a single M4A/WAV file (sample-summed with clamping).
    func exportAudio(_ recording: Recording, mode: AudioExportMode) {
        let directory = store.directory(for: recording)
        let systemURL = RecordingStore.audioFileURL(for: .system, in: directory)
        let micURL = RecordingStore.audioFileURL(for: .mic, in: directory)
        let fm = FileManager.default
        let panel = NSSavePanel()
        switch mode {
        case .system:
            guard let systemURL else {
                lastError = settings.l10n.t("playback.noAudio"); return
            }
            let ext = systemURL.pathExtension
            panel.allowedContentTypes = [ext.lowercased() == "m4a" ? .mpeg4Audio : .wav]
            panel.nameFieldStringValue = "\(recording.title)-system.\(ext)"
            if panel.runModal() == .OK, let url = panel.url {
                try? fm.removeItem(at: url)
                try? fm.copyItem(at: systemURL, to: url)
            }
        case .mic:
            guard let micURL else {
                lastError = settings.l10n.t("playback.noAudio"); return
            }
            let ext = micURL.pathExtension
            panel.allowedContentTypes = [ext.lowercased() == "m4a" ? .mpeg4Audio : .wav]
            panel.nameFieldStringValue = "\(recording.title)-mic.\(ext)"
            if panel.runModal() == .OK, let url = panel.url {
                try? fm.removeItem(at: url)
                try? fm.copyItem(at: micURL, to: url)
            }
        case .mixed:
            panel.allowedContentTypes = [.mpeg4Audio, .wav]
            panel.nameFieldStringValue = "\(recording.title)-mixed.m4a"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try Self.mixAudio(system: systemURL, mic: micURL, to: url)
            } catch {
                lastError = "\(error)"
            }
        }
    }

    private static func mixAudio(system: URL?, mic: URL?, to output: URL) throws {
        let fm = FileManager.default
        let systemFile = try system.map { try AVAudioFile(forReading: $0) }
        let micFile = try mic.map { try AVAudioFile(forReading: $0) }
        guard systemFile != nil || micFile != nil else {
            throw CaptureError.message("no audio to export")
        }

        let isWAV = output.pathExtension.lowercased() == "wav"
        let rate = max(
            systemFile?.processingFormat.sampleRate ?? 0,
            micFile?.processingFormat.sampleRate ?? 0
        )
        let targetRate: Double = isWAV
            ? (rate > 0 ? rate : 48000)
            : (rate == 44100 ? 44100 : 48000)
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 1,
            interleaved: false
        ) else {
            throw CaptureError.message("cannot create export format")
        }

        let chunkFrames: AVAudioFrameCount = 65536
        let systemReader = systemFile.map { MonoAudioChunkReader(file: $0, targetFormat: targetFormat) }
        let micReader = micFile.map { MonoAudioChunkReader(file: $0, targetFormat: targetFormat) }

        try? fm.removeItem(at: output)
        let settings: [String: Any] = isWAV
            ? [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: targetRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
            ]
            : [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: targetRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000,
            ]
        let outFile = try AVAudioFile(
            forWriting: output, settings: settings,
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        guard let outBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat, frameCapacity: chunkFrames
        ) else {
            throw CaptureError.message("cannot create export buffer")
        }

        while true {
            let sysSamples = try systemReader?.read(maxFrames: chunkFrames) ?? []
            let micSamples = try micReader?.read(maxFrames: chunkFrames) ?? []
            let count = max(sysSamples.count, micSamples.count)
            if count == 0 { break }
            outBuffer.frameLength = AVAudioFrameCount(count)
            if let dst = outBuffer.floatChannelData?[0] {
                for frame in 0..<count {
                    let a = frame < sysSamples.count ? sysSamples[frame] : 0
                    let b = frame < micSamples.count ? micSamples[frame] : 0
                    dst[frame] = max(-1, min(1, a + b))
                }
            }
            try outFile.write(from: outBuffer)
        }
    }

    func openDataFolder() {
        NSWorkspace.shared.open(store.rootURL.deletingLastPathComponent())
    }

    /// Segment under the playback clock, for highlight + auto-scroll.

    // MARK: - Q&A and digests

    func askQuestion() {
        guard let recording = selectedRecording, !qaRunning else { return }
        let question = qaQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        guard llm.isConfigured else {
            qaError = settings.l10n.t("qa.notConfigured")
            return
        }
        qaRunning = true
        qaError = nil
        let segments = selectedSegments
        let directory = store.directory(for: recording)
        let model = llm.modelName
        Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await self.insightService.ask(
                    question: question, recording: recording, segments: segments
                )
                let entry = QAEntry(
                    question: question,
                    answer: answer,
                    createdAt: Date(),
                    model: model
                )
                var updated = self.store.loadQAs(in: directory)
                updated.insert(entry, at: 0)
                try? self.store.saveQAs(updated, in: directory)
                if self.selectedRecordingID == recording.id {
                    self.selectedQAs = updated
                    self.qaQuestion = ""
                }
            } catch {
                self.qaError = "\(error)"
            }
            self.qaRunning = false
        }
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Generate a daily (today) or weekly (last 7 days) digest file
    /// under Application Support/Resona/digests and reveal it.
    func generateDigest(weekly: Bool) {
        guard !digestRunning else { return }
        guard llm.isConfigured else {
            digestStatus = settings.l10n.t("error.aiNotConfigured")
            return
        }
        let calendar = Calendar.current
        let start = weekly
            ? calendar.date(byAdding: .day, value: -7, to: Date())!
            : calendar.startOfDay(for: Date())
        let entries = recordings
            .filter { $0.startedAt >= start }
            .sorted { $0.startedAt < $1.startedAt }
            .map { recording in
                let directory = store.directory(for: recording)
                return (recording: recording,
                        segments: store.loadSegments(in: directory),
                        insight: store.loadInsight(in: directory))
            }
        guard !entries.isEmpty else {
            digestStatus = settings.l10n.t("digest.empty")
            return
        }
        digestRunning = true
        digestStatus = nil
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let label = weekly
            ? "\(formatter.string(from: start)) ~ \(formatter.string(from: Date()))"
            : formatter.string(from: Date())
        Task { [weak self] in
            guard let self else { return }
            do {
                let body = try await self.insightService.digest(
                    periodLabel: label, entries: entries
                )
                let support = FileManager.default.urls(
                    for: .applicationSupportDirectory, in: .userDomainMask
                ).first!
                let dir = support.appendingPathComponent("Resona/digests", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let name = "\(weekly ? "weekly" : "daily")-\(formatter.string(from: Date())).md"
                let url = dir.appendingPathComponent(name)
                try "# Resona \(label)\n\n\(body)".write(
                    to: url, atomically: true, encoding: .utf8
                )
                self.digestStatus = self.settings.l10n.tf("digest.saved", url.path)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                self.digestStatus = "\(error)"
            }
            self.digestRunning = false
        }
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
