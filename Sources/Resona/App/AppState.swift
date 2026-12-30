import AVFoundation
import Combine
import AppKit
import Foundation

/// Composition root (blueprint §2.8, §5.3 slice 6).
///
/// AppState no longer owns any domain state: session/capture/import
/// live in SessionStore, the library in LibraryStore, intelligence
/// in IntelligenceStore, setup in SetupStore, updates in
/// UpdateService, presentation in the overlay/pet controllers.
/// What remains here is exactly the composition root's job:
/// create the stores, inject dependencies, wire cross-domain hooks
/// (session finished -> library + automation; committed segments
/// -> live minutes/translation), own the shared error banner and
/// leftover presentation state, and orchestrate the few flows
/// that span domains (minutes target resolution, speaker tagging,
/// hot-key registration, update checks). Views observe each store
/// directly — there is no objectWillChange forwarding.
@MainActor
final class AppState: ObservableObject {
    // MARK: - Stores & services (created and wired here)
    let settings = AppSettings()
    let store = RecordingStore()
    let eventBus = ResonaEventBus()
    let voiceprints = VoiceprintStore()
    let setup: SetupStore
    let library: LibraryStore
    let intelligence: IntelligenceStore
    let session: SessionStore
    /// Perception (blueprint §2.9): attach binding + manual OCR.
    let perception: PerceptionStore
    /// Automated browser video watching + audio-visual fusion analysis.
    let videoWatch: VideoWatchCoordinator
    let updater = UpdateService()
    /// Presentation controllers, injected into their surfaces
    /// (blueprint §2.6 slice 5 — no singletons).
    let overlay = SubtitleOverlayController()
    let pet = OctopusPetController()
    let notifications = NotificationService()
    /// Pet voice domain (name / wake word / commands / TTS);
    /// wired in PetVoiceWiring.swift, state owned by the store.
    let voice: PetVoiceStore
    let desktopAutomation: DesktopAutomationEngine
    var voiceCancellables: Set<AnyCancellable> = []
    /// SwiftUI openWindow(id:"main") captured by the scene, so
    /// the pet/Dock can recreate the main window after it was
    /// closed (NSApp.windows alone finds nothing then — the
    /// "打开主窗口不生效" bug).
    var openMainWindowAction: (() -> Void)?
    var openSettingsAction: (() -> Void)?

    func openSettingsWindow(tab: String? = nil) {
        if let tab {
            settingsTab = tab
        }
        openSettingsAction?()
    }

    // MARK: - Shared / presentation state
    /// Shared error banner: session, library and intelligence
    /// failures all surface here via their onError hooks.
    @Published var lastError: String?
    @Published var showUpdateSheet: Bool = false
    // Detail-page collapsible sections (history review stays uncluttered).
    @Published var insightExpanded: Bool = false
    @Published var qaExpanded: Bool = false
    /// Floating panel collapsed/expanded + detail tab (presentation state).
    @Published var overlayCollapsed: Bool = false
    @Published var overlayExpanded: Bool = false
    @Published var detailTab: String = "transcript" // "minutes" | "transcript" | "split"
    /// Highlighted target segment when locating a minutes timestamp inside transcript.
    @Published var jumpedSegmentID: UUID?
    @Published var jumpScrollToken: Int = 0
    /// True while inspecting an earlier timestamp during live recording so auto-scroll
    /// does not snap back to the bottom on subsequent partial speech chunks.
    @Published var liveAutoScrollPausedByJump: Bool = false
    /// Selected settings section (custom static sidebar navigation).
    @Published var settingsTab: String = "general"
    enum HotKeyRecordingTarget: Equatable {
        case memo
        case petSummon
    }

    @Published var taggingSegment: Segment?
    @Published var recordingHotKeyTarget: HotKeyRecordingTarget? = nil
    var isRecordingHotKey: Bool { recordingHotKeyTarget == .memo }
    var isRecordingPetSummonHotKey: Bool { recordingHotKeyTarget == .petSummon }
    @Published var lastExternalAppPID: Int32? = nil
    @Published var isScanningVoiceprintLibrary: Bool = false
    @Published var voiceprintScanResult: VoiceprintLibraryScanResult?
    @Published var detectedMeetingApp: String?
    @Published var liveCopilotOpen: Bool = false
    @Published var copilotDismissedSproutCount: Int = 0
    @Published var speakerActionNotice: String?
    @Published var staleMinutesRecordingIDs: Set<String> = []
    @Published var recoveredSessionsNotice: (count: Int, latestTitle: String, latestID: String?)?
    @Published var retranscribeTargetRecording: Recording?
    @Published var complianceNoticeDismissedThisSession: Bool = false

    var isLiveCopilotVisible: Bool {
        liveCopilotOpen
            || intelligence.state(for: .copilot).isRunning
            || intelligence.liveSprouts.count > copilotDismissedSproutCount
            || intelligence.scoutFailureNotice != nil
    }

    func toggleLiveCopilotPanel() {
        if isLiveCopilotVisible {
            closeLiveCopilotPanel()
        } else {
            liveCopilotOpen = true
        }
    }

    func closeLiveCopilotPanel() {
        liveCopilotOpen = false
        copilotDismissedSproutCount = intelligence.liveSprouts.count
        intelligence.scoutFailureNotice = nil
    }

    struct VoiceprintLibraryScanResult: Equatable {
        let matchedRecordingCount: Int
        let matchedSegmentCount: Int
        let updatesByRecordingID: [String: [UUID: SpeakerProfile]]
    }

    private var hotKeyMonitor: Any?
    private var petSummonGlobalMonitor: Any?
    private var petSummonLocalMonitor: Any?
    private let hotKey = HotKeyManager()
    let meetingMonitor = MeetingAlertMonitor()
    private var updateCheckTask: Task<Void, Never>?
    private var lastUpdateCheckAt: Date = .distantPast
    private var cancellables: Set<AnyCancellable> = []

    /// Minutes for the live session or the selected recording.
    var displayedMinutesMarkdown: String {
        ((session.isActive || session.isFinalizing) && session.viewingLiveSession)
            ? intelligence.liveMinutesMarkdown
            : library.selectedMinutesMarkdown
    }

    /// Segments shown in the detail pane: live session while capturing,
    /// otherwise the selected library recording.
    var displayedSegments: [Segment] {
        guard (session.isActive || session.isFinalizing) && session.viewingLiveSession
        else { return library.selectedSegments }
        return session.liveSegments
    }

    init() {
        setup = SetupStore(settings: settings)
        library = LibraryStore(store: store, settings: settings)
        intelligence = IntelligenceStore(
            settings: settings, library: library, store: store, eventBus: eventBus)
        session = SessionStore(
            settings: settings, setup: setup, store: store,
            eventBus: eventBus, voiceprints: voiceprints)
        perception = PerceptionStore(settings: settings)
        videoWatch = VideoWatchCoordinator(
            settings: settings,
            session: session,
            perception: perception,
            intelligence: intelligence,
            library: library,
            store: store
        )
        voice = PetVoiceStore(settings: settings)
        desktopAutomation = DesktopAutomationEngine(
            settings: settings,
            perception: perception,
            intelligence: intelligence,
            videoWatch: videoWatch
        )
        wireCrossDomainHooks()
        bindDesktopAgentBridge()
        bindVoice()
        settings.applyAppearance()
        notifications.configure(isChinese: settings.l10n.isChinese)
        notifications.onActivateMainWindow = { [weak self] in
            guard let self else { return }
            self.pet.openMainWindow()
        }
        notifications.onOpenRecording = { [weak self] recordingID in
            guard let self else { return }
            self.pet.openMainWindow()
            self.library.select(id: recordingID)
        }
        notifications.onStartMeetingFromAlert = { [weak self] _ in
            guard let self else { return }
            self.pet.openMainWindow()
            self.snoozeMeetingAlert()
            if self.session.state == .idle && !self.session.isImportingMedia {
                self.session.start(kind: .meeting)
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let store = self.store
            await Task.detached(priority: .utility) {
                store.pruneEmptyInterruptedRecordings()
            }.value
            let recoveredTitles = await self.session.recoverInterruptedRecordingsIfNeeded()
            if !recoveredTitles.isEmpty {
                let latestTitle = recoveredTitles[0]
                let latestID = await Task.detached(priority: .utility) {
                    store.list().first(where: { $0.title == latestTitle })?.id
                }.value
                self.library.refresh()
                self.recoveredSessionsNotice = (recoveredTitles.count, latestTitle, latestID)
                if self.settings.osNotificationsEnabled {
                    self.notifications.notifyRecovery(
                        count: recoveredTitles.count,
                        latestTitle: latestTitle,
                        latestID: latestID,
                        isChinese: self.settings.l10n.isChinese
                    )
                }
            }
        }
        setup.onMicPermissionGranted = { [weak self] in
            guard let self else { return }
            if self.lastError == self.settings.l10n.t("error.micDenied") {
                self.lastError = nil
            }
        }
        setup.refreshPermissions()
        setup.refreshEngineReady()
        library.refresh()
        if let currentFront = NSWorkspace.shared.frontmostApplication,
           currentFront.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           currentFront.activationPolicy == .regular {
            lastExternalAppPID = currentFront.processIdentifier
        }
        NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.didActivateApplicationNotification
        )
        .sink { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  app.activationPolicy == .regular
            else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.lastExternalAppPID = pid
            }
        }
        .store(in: &cancellables)

        hotKey.setCallbacks(
            for: .memo,
            onPressed: { [weak self] in
                Task { @MainActor in self?.handleMemoHotKeyPressed() }
            },
            onReleased: { [weak self] in
                Task { @MainActor in self?.handleMemoHotKeyReleased() }
            }
        )
        hotKey.setCallbacks(
            for: .petSummon,
            onPressed: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.recordingHotKeyTarget == nil else { return }
                    self.pet.summonFromShortcut(appState: self)
                }
            }
        )
        applyHotKeySetting()
        Publishers.MergeMany(
            settings.$memoHotKeyEnabled.map { _ in () }.eraseToAnyPublisher(),
            settings.$memoHotKeyCode.map { _ in () }.eraseToAnyPublisher(),
            settings.$memoHotKeyModifiers.map { _ in () }.eraseToAnyPublisher(),
            settings.$petSummonHotKeyEnabled.map { _ in () }.eraseToAnyPublisher(),
            settings.$petSummonHotKeyCode.map { _ in () }.eraseToAnyPublisher(),
            settings.$petSummonHotKeyModifiers.map { _ in () }.eraseToAnyPublisher()
        )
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
        scheduleStartupRetentionCleanup()
        meetingMonitor.onDetected = { [weak self] appName in
            guard let self else { return }
            self.detectedMeetingApp = appName
            if self.settings.osNotificationsEnabled {
                self.notifications.notifyMeetingDetected(
                    appName: appName,
                    isChinese: self.settings.l10n.isChinese
                )
            }
        }
        session.$silenceNotice
            .compactMap { $0 }
            .sink { [weak self] _ in
                guard let self, self.settings.osNotificationsEnabled else { return }
                self.notifications.notifySilenceAlert(isChinese: self.settings.l10n.isChinese)
            }
            .store(in: &cancellables)
        session.onAutoStopped = { [weak self] in
            guard let self else { return }
            self.showTranscriptNotice(self.settings.l10n.t("session.autoStoppedNotice"))
        }
        meetingMonitor.onCleared = { [weak self] in
            self?.detectedMeetingApp = nil
        }
        meetingMonitor.start(
            isEnabled: { [weak self] in self?.settings.meetingAlertEnabled ?? false },
            isIdle: { [weak self] in
                guard let self else { return false }
                return self.session.state == .idle && !self.session.isImportingMedia
            },
            isChinese: { [weak self] in self?.settings.l10n.isChinese ?? true },
            ownWakeMicActive: { [weak self] in self?.voice.isWakeMicRunning ?? false }
        )
    }

    /// All cross-domain wiring in one place (blueprint §2.8):
    /// stores never hold each other; the root sequences them.
    private func wireCrossDomainHooks() {
        library.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.session.viewingLiveSession = false
            self.jumpedSegmentID = nil
            self.liveAutoScrollPausedByJump = false
            self.intelligence.selectionChanged()
        }
        library.onError = { [weak self] message in
            self?.lastError = message
        }
        library.onRecordingDeleted = { [weak self] deletedID in
            guard let self else { return }
            self.intelligence.cancelTasks(forRecordingID: deletedID)
            self.staleMinutesRecordingIDs.remove(deletedID)
        }
        intelligence.onError = { [weak self] message in
            self?.lastError = message
        }
        intelligence.liveDirectoryProvider = { [weak self] recordingID in
            guard let self, self.session.currentRecording?.id == recordingID else { return nil }
            return self.session.currentDirectory
        }
        intelligence.sessionIsMeeting = { [weak self] in
            self?.session.currentKind == .meeting
        }
        intelligence.liveSegmentsProvider = { [weak self] in
            self?.session.segments ?? []
        }
        intelligence.liveRecordingIDProvider = { [weak self] in
            guard let self, self.session.isActive || self.session.isFinalizing else { return nil }
            return self.session.currentRecording?.id
        }
        intelligence.speakerNamesProvider = { [weak self] in
            self?.voiceprints.profiles.map(\.name) ?? []
        }
        intelligence.glossaryRightTermsProvider = {
            ASRGlossary.load().map(\.1)
        }
        intelligence.onProofreadFinished = { [weak self] changedCount, failedCount in
            guard let self else { return }
            let msg: String
            if failedCount > 0 {
                msg = self.settings.l10n.tf("transcript.proofreadPartial", changedCount, failedCount)
            } else if changedCount > 0 {
                msg = self.settings.l10n.tf("transcript.proofreadDone", changedCount)
            } else {
                msg = self.settings.l10n.t("transcript.proofreadNone")
            }
            self.showTranscriptNotice(msg)
        }
        intelligence.onTranscriptMutated = { [weak self] recID in
            self?.markTranscriptMutated(recordingID: recID)
        }
        intelligence.onMinutesSaved = { [weak self] recID in
            self?.staleMinutesRecordingIDs.remove(recID)
            self?.library.refreshActionItemsSnapshot()
        }

        session.onError = { [weak self] message in
            self?.lastError = message
        }
        session.onSessionBegan = { [weak self] in
            guard let self else { return }
            self.jumpedSegmentID = nil
            self.liveAutoScrollPausedByJump = false
            self.liveCopilotOpen = false
            self.copilotDismissedSproutCount = 0
            self.complianceNoticeDismissedThisSession = false
            self.intelligence.beginSession()
            // Pre-recording 所见 entries already persist to today's standalone
            // 所见记录 (dailyScreenRecord); drop the idle dedup buffer cleanly so
            // earlier screen watching never gets bundled into a new meeting summary.
            _ = self.perception.takePendingScreenTexts()
        }
        // Perception seams (blueprint §2.9): binding flows into
        // Session (record source stamp) and Intelligence (minutes
        // context); OCR flows into Intelligence, or queues in
        // Perception when no session is live. No store reaches
        // into another — the root sequences them.
        session.attachedSourceProvider = { [weak self] in
            self?.perception.attached
        }
        session.canStartBlockReason = { [weak self] in
            guard let self, self.videoWatch.isActive else { return nil }
            return self.settings.l10n.t("videoWatch.sessionBusy")
        }
        perception.onBindingChanged = { [weak self] source in
            guard let self else { return }
            self.intelligence.setAttachedSource(source)
            self.session.updateAttachedSource(source)
        }
        perception.onScreenText = { [weak self] entry, isContinuous in
            guard let self else { return false }
            if (self.session.isActive || self.session.isFinalizing),
               let recording = self.session.currentRecording,
               let directory = self.session.currentDirectory {
                let isNew = self.intelligence.appendScreenText(
                    entry, directory: directory)
                if isNew, self.session.isActive {
                    self.intelligence.noteScreenTextForMinutes(
                        recording: recording,
                        segments: self.session.segments,
                        directory: directory)
                }
                if isNew, isContinuous {
                    self.intelligence.noteScreenTextForReplySprout(
                        entry, recordingID: recording.id)
                }
                return isNew
            }
            // Not recording: the entry's durable home is today's
            // standalone 所见记录 in the library (never carried into
            // later meetings). `pendingScreenTexts` only deduplicates
            // repeated idle frames before writing to the daily log.
            let isNew = self.perception.queuePendingScreenText(entry)
            if isNew {
                let dailyID = self.appendToDailyScreenRecord(entry)
                if isContinuous {
                    self.intelligence.noteScreenTextForReplySprout(
                        entry, recordingID: dailyID)
                }
            }
            return isNew
        }
        perception.onReplyCandidateFrame = { [weak self] entry in
            guard let self else { return }
            let recordingID = (self.session.isActive
                || self.session.isFinalizing)
                ? self.session.currentRecording?.id
                : self.dailyScreenRecord?.id
            self.intelligence.noteScreenTextForReplySprout(
                entry, recordingID: recordingID)
        }
        perception.onWatchingInterrupted = { [weak self] in
            self?.intelligence.replyWatchingInterrupted()
        }
        perception.onUserTypingDetected = { [weak self] in
            self?.intelligence.noteUserTypingInAttachedWindow()
        }
        intelligence.replyWatchingAllowed = { [weak self] in
            guard let self else { return false }
            return self.perception.isAttached
                && !self.perception.watchingPaused
                && self.perception.continuousWatchingEnabled
        }
        session.selectedRecordingIDProvider = { [weak self] in
            self?.library.selectedRecordingID
        }
        session.onSegmentsCommitted = { [weak self] resolved, recording, directory, allSegments in
            guard let self else { return }
            if self.session.isActive {
                self.intelligence.maybeUpdateLiveMinutes(
                    recording: recording, segments: allSegments, directory: directory)
            }
            // Live translation is a meeting feature; memos go through
            // the insight layer after capture instead. Bounded queue
            // in the intelligence store (P1-8); backfill is
            // segment-id addressed into the session store.
            guard self.session.currentKind == .meeting,
                  self.session.sessionTranslateEnabled,
                  self.intelligence.translationConfigured else { return }
            let context = Array(allSegments.suffix(4))
            let targetLang = self.settings.translationTargetLanguage
            for seg in resolved {
                self.intelligence.enqueueLiveTranslation(
                    segment: seg, context: context, targetLanguage: targetLang
                ) { [weak self] translated, failure in
                    self?.session.applyTranslation(
                        segmentID: seg.id, translation: translated, error: failure)
                }
            }
        }
        session.onSessionStopping = { [weak self] recording, segments, _ in
            guard let self else { return }
            if self.library.filter != .all && !self.library.filter.matches(recording.kind) {
                self.library.filter = .all
            }
            self.library.upsertRecord(recording, segments: segments)
            if self.library.selectedRecordingID == recording.id {
                self.library.updateSelectedSegments(for: recording.id) { $0 = segments }
            }
        }
        session.onSessionFinished = { [weak self] recording, segments, directory, whisperQuestion, selectedIDAtStop in
            guard let self else { return }
            self.overlayExpanded = false
            if self.library.filter != .all && !self.library.filter.matches(recording.kind) {
                self.library.filter = .all
            }
            self.library.upsertRecord(recording, segments: segments)
            // Land on the just-finished recording so insight
            // generation is one click away — unless the user
            // deliberately selected another one while finalization
            // was draining. Also refresh playback if user clicked
            // the newly appeared sidebar row mid-finalization.
            if self.library.selectedRecordingID == selectedIDAtStop
                || self.library.selectedRecordingID == recording.id {
                self.library.select(id: recording.id)
                self.library.updateSelectedSegments(for: recording.id) { $0 = segments }
                self.library.reloadSelectedPlayback()
            }
            self.eventBus.publish(.sessionFinished(
                recording: recording, segments: segments, directory: directory))
            if !self.session.suppressAutoPostProcessingOnStop {
                self.intelligence.autoTitleAndSummarizeIfNeeded(
                    recording: recording, segments: segments, directory: directory)
            }
            self.handleMemoAutoPasteIfNeeded(
                recording: recording, segments: segments, directory: directory)
            if let whisperQuestion {
                self.askCopilot(whisperQuestion, contextSegments: segments,
                                recordingID: recording.id)
            }
        }
        session.onWhisperQuestion = { [weak self] question, segments, recordingID in
            self?.askCopilot(question, contextSegments: segments, recordingID: recordingID)
        }
        session.onImportRecordingCreated = { [weak self] recording in
            guard let self else { return }
            self.library.upsertRecord(recording, segments: [])
            self.library.select(id: recording.id)
        }
        session.onImportSegments = { [weak self] recordingID, segments in
            self?.library.updateSelectedSegments(for: recordingID) { $0 = segments }
        }
        session.onImportFinished = { [weak self] recording, segments, directory in
            guard let self else { return }
            self.library.upsertRecord(recording, segments: segments)
            self.library.select(id: recording.id)
            if self.library.selectedRecordingID == recording.id {
                self.library.updateSelectedSegments(for: recording.id) { $0 = segments }
                self.library.reloadSelectedPlayback()
            }
            self.intelligence.autoTitleAndSummarizeIfNeeded(
                recording: recording, segments: segments, directory: directory,
                live: false)
            if self.settings.osNotificationsEnabled {
                let isZh = self.settings.l10n.isChinese
                self.notifications.notifyTaskCompleted(
                    title: isZh ? "媒体导入完成" : "Media Import Finished",
                    body: recording.title,
                    recordingID: recording.id
                )
            }
        }
        session.onImportAborted = { [weak self] recordingID in
            guard let self else { return }
            if let recordingID {
                self.library.removeRecord(id: recordingID)
            }
        }
        session.onReTranscribeFinished = { [weak self] recording, segments, dir in
            guard let self else { return }
            self.markTranscriptMutated(recordingID: recording.id, directory: dir)
            self.library.upsertRecord(recording, segments: segments)
            self.library.updateSelectedSegments(for: recording.id) { $0 = segments }
            if self.library.selectedRecordingID == recording.id {
                self.library.reloadSelectedPlayback()
            }
        }
    }

    // MARK: - Daily screen-watch record (所见记录)
    //
    // Screen text collected while attached but not recording
    // lands here: one Recording(kind: .screenWatch) per local
    // day in the library, payload screen-text.json plus the
    // deterministic 画面文字 section in minutes.md. Local only;
    // kept until the user deletes it in the library; sent to an
    // LLM only if the user explicitly generates minutes/insight/
    // QA on it and the screen-text-to-LLM setting is on (the
    // intelligence layer's llmScreenTexts gate). No big new
    // system — the library's list/detail/delete/search already
    // cover it.

    /// Today's (or the latest) daily screen-watch recording.
    var dailyScreenRecord: Recording? {
        let candidates = library.recordings
            .filter { $0.kind == .screenWatch }
        return candidates.first {
            ScreenWatchDailyPolicy.isSameDay(
                $0.startedAt, Date(), calendar: .current)
        } ?? candidates.first
    }

    /// Whether 查看所见记录 has somewhere to go.
    var hasScreenRecordToView: Bool {
        (session.isActive || session.isFinalizing)
            ? !intelligence.screenTexts.isEmpty
                || perception.entriesThisAttach > 0
            : dailyScreenRecord != nil
    }

    private static let dailyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let dailyTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// Returns the daily record's id (reply-sprout records
    /// persist there), nil when creation failed.
    @discardableResult
    private func appendToDailyScreenRecord(
        _ entry: ScreenTextEntry) -> String? {
        let calendar = Calendar.current
        var recording = library.recordings.first {
            $0.kind == .screenWatch
                && ScreenWatchDailyPolicy.isSameDay(
                    $0.startedAt, entry.capturedAt,
                    calendar: calendar)
        }
        let directory: URL
        if let existing = recording {
            directory = store.directory(for: existing)
        } else {
            let title = settings.l10n.tf(
                "attach.dailyTitle",
                Self.dailyDateFormatter.string(from: entry.capturedAt))
            guard let created = try? store.create(
                kind: .screenWatch, title: title) else { return nil }
            recording = created.recording
            directory = created.directory
            library.upsertRecord(created.recording, segments: [])
        }
        guard var record = recording else { return nil }
        let attachedSource = perception.attached
        let isChinese = settings.l10n.isChinese
        let dailySummaryFormat = settings.l10n.t("attach.dailySummary")
        let entryTimeLabel = Self.dailyTimeFormatter.string(from: entry.capturedAt)
        let store = self.store
        let recordID = record.id
        Task.detached(priority: .utility) { [weak self] in
            let merged = OCRTextCleaner.merging(
                entry, into: store.loadScreenTexts(in: directory))
            guard merged.changed else { return }
            let all = ScreenWatchDailyPolicy.cappedDaily(merged.entries)
            try? store.saveScreenTexts(all, in: directory)
            let existingMinutes = store.loadMinutesMarkdown(in: directory)
            let composed = MinutesSourceComposer.applying(
                source: nil, screenTexts: all, to: existingMinutes,
                isChinese: isChinese)
            try? store.saveMinutesMarkdown(composed, in: directory)
            record.endedAt = entry.capturedAt
            record.summary = String(
                format: dailySummaryFormat,
                all.count,
                entryTimeLabel)
            if record.sourceContext == nil {
                record.sourceContext = attachedSource
            }
            try? store.saveMetadataOnly(recording: record, in: directory)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.library.upsertRecord(record, segments: [], minutes: composed)
                if self.library.selectedRecordingID == recordID {
                    self.library.applyMinutes(composed, for: recordID)
                }
            }
        }
        return recordID
    }

    /// 查看所见记录: recording -> live minutes (its 画面文字
    /// section); otherwise today's daily 所见 record detail.
    func openScreenRecord() {
        if session.isActive || session.isFinalizing {
            detailTab = "minutes"
            session.returnToLiveSession()
            return
        }
        // The caller orders the main window front first; the
        // selection must not share that beat. Selecting the
        // daily 所见 record (and switching to its minutes tab)
        // in the same runloop turn as the window summon made
        // the window's first frame wait on the record load +
        // minutes render — "主窗口调出慢根源在所见页加载"
        // (Carlton, 2026-12-25). Two hops: the first lets a
        // recreated window exist and order front, the second
        // runs after a runloop cycle in which it can present
        // its previous content; only then do tab + selection
        // swap in, progressively (the record itself loads
        // off-main, timeline pre-parsed). No synchronous
        // library.refresh() either: a full folder scan before
        // the window orders front read as "调不出主窗口" —
        // select from the in-memory list, refresh after.
        DispatchQueue.main.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.detailTab = "minutes"
                if let record = self.dailyScreenRecord {
                    self.library.select(id: record.id)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.library.refresh()
                    if self.library.selectedRecording?.kind
                        != .screenWatch,
                       let record = self.dailyScreenRecord {
                        self.library.select(id: record.id)
                    }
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
                } else if !session.isActive {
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


    func generateMinutes() {
        // Detail still shows the previous recording while a
        // large one loads: never generate against stale segments.
        guard session.isActive || !library.isLoadingSelection
        else { return }
        let targetRecording = session.isActive ? session.currentRecording : library.selectedRecording
        let targetSegments = session.isActive ? session.segments : library.selectedSegments
        let targetDir = session.isActive ? session.currentDirectory
            : targetRecording.map { store.directory(for: $0) }
        guard let recording = targetRecording, let directory = targetDir else { return }
        intelligence.generateMinutes(
            recording: recording, segments: targetSegments,
            directory: directory, isFinal: !session.isActive, live: session.isActive)
    }

    func copyMinutes() {
        guard session.isActive || !library.isLoadingSelection
        else { return }
        intelligence.copyMinutes(displayedMinutesMarkdown)
    }

    func markTranscriptMutated(recordingID: String, directory: URL? = nil) {
        let dir: URL?
        if let directory {
            dir = directory
        } else if session.isActive, session.currentRecording?.id == recordingID {
            dir = session.currentDirectory
        } else if let rec = library.recording(id: recordingID) {
            dir = store.directory(for: rec)
        } else {
            dir = nil
        }
        guard let dir else { return }
        store.removeMinutesCache(in: dir)
        let existing = MinutesSourceComposer.strippingManaged(
            from: store.loadMinutesMarkdown(in: dir)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if !existing.isEmpty {
            staleMinutesRecordingIDs.insert(recordingID)
        }
    }

    func saveEditedMinutes(
        _ markdown: String,
        recordingID: String? = nil,
        directory: URL? = nil
    ) {
        let isEditingLive = (session.isActive && session.viewingLiveSession && directory == nil)
            || (session.isActive && directory != nil && session.currentDirectory?.path == directory?.path)
        if isEditingLive, let dir = session.currentDirectory {
            let previous = store.loadMinutesMarkdown(in: dir)
            if previous != markdown {
                let rec = session.currentRecording
                store.appendMinutesRevision(
                    previous,
                    templateID: rec?.minutesTemplate ?? settings.minutesTemplate,
                    language: rec?.summaryLanguage ?? settings.summaryLanguage,
                    note: "manual-edit",
                    in: dir
                )
            }
            store.removeMinutesCache(in: dir)
            try? store.saveMinutesMarkdown(markdown, in: dir)
            intelligence.liveMinutesMarkdown = markdown
            if let rec = session.currentRecording {
                staleMinutesRecordingIDs.remove(rec.id)
                library.upsertRecord(rec, segments: session.segments, minutes: markdown)
                library.refreshActionItemsSnapshot()
            }
            return
        }

        let targetRec: Recording? = recordingID.flatMap { library.recording(id: $0) }
            ?? directory.flatMap { store.loadRecording(in: $0) }
            ?? library.selectedRecording
        guard let dir = directory ?? targetRec.map({ store.directory(for: $0) }) else { return }

        let previous = store.loadMinutesMarkdown(in: dir)
        if previous != markdown {
            store.appendMinutesRevision(
                previous,
                templateID: targetRec?.minutesTemplate ?? settings.minutesTemplate,
                language: targetRec?.summaryLanguage ?? settings.summaryLanguage,
                note: "manual-edit",
                in: dir
            )
        }
        store.removeMinutesCache(in: dir)
        try? store.saveMinutesMarkdown(markdown, in: dir)
        if let rec = targetRec {
            staleMinutesRecordingIDs.remove(rec.id)
            library.applyMinutes(markdown, for: rec.id)
            let segs = library.selectedRecordingID == rec.id
                ? library.selectedSegments
                : store.loadSegments(in: dir)
            library.upsertRecord(rec, segments: segs, minutes: markdown)
            library.refreshActionItemsSnapshot()
        }
    }

    func toggleTodoInMinutes(
        recordingID: String? = nil,
        lineIndex: Int?,
        itemText: String
    ) {
        let isLiveTarget = session.isActive
            && ((recordingID == nil && session.viewingLiveSession)
                || (recordingID != nil && session.currentRecording?.id == recordingID))
        let targetRec = isLiveTarget
            ? session.currentRecording
            : (recordingID.flatMap { library.recording(id: $0) } ?? library.selectedRecording)
        guard let rec = targetRec else { return }
        let dir = isLiveTarget ? session.currentDirectory : store.directory(for: rec)
        guard let dir else { return }
        let currentMD = isLiveTarget
            ? (intelligence.liveMinutesMarkdown.isEmpty ? store.loadMinutesMarkdown(in: dir) : intelligence.liveMinutesMarkdown)
            : store.loadMinutesMarkdown(in: dir)
        guard let updated = MinutesTodoToggler.toggleTodo(
            in: currentMD,
            lineIndex: lineIndex,
            expectedText: itemText
        ) else {
            openRecordingAtMinutes(rec.id)
            return
        }
        saveEditedMinutes(updated, recordingID: rec.id, directory: dir)
    }

    func openRecordingAtMinutes(_ recordingID: String) {
        session.viewingLiveSession = false
        library.select(id: recordingID)
        if detailTab != "split" {
            detailTab = "minutes"
        }
    }

    func appendQAAnswerToMinutes(_ answer: String, question: String? = nil) {
        let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let rec = library.selectedRecording else { return }
        let dir = store.directory(for: rec)
        let current = store.loadMinutesMarkdown(in: dir)
        let heading = (question?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let block = heading.map { "**Q: \($0)**\n\n\(clean)" } ?? clean
        let body = MinutesSourceComposer.strippingManaged(from: current).trimmingCharacters(in: .whitespacesAndNewlines)
        let nextBody = body.isEmpty ? "## 问答补充\n\n\(block)" : "\(body)\n\n---\n\n### 问答补充\n\n\(block)"
        let recomposed = MinutesSourceComposer.applying(
            source: rec.sourceContext,
            screenTexts: store.loadScreenTexts(in: dir),
            to: nextBody,
            isChinese: settings.l10n.isChinese
        )
        saveEditedMinutes(recomposed, recordingID: rec.id, directory: dir)
        showTranscriptNotice(settings.l10n.t("qa.appendedMinutes"))
    }

    func refreshRuntimeStatesOnActivate() {
        setup.refreshPermissions()
        setup.refreshEngineReady()
        perception.refreshPermissions()
        voice.recheckWake()
    }

    func deleteSeenEntry(recordingID: String?, text: String) {
        let isLiveTarget = session.isActive
            && ((recordingID == nil && session.viewingLiveSession)
                || (recordingID != nil && session.currentRecording?.id == recordingID))
        let targetRec = isLiveTarget
            ? session.currentRecording
            : (recordingID.flatMap { library.recording(id: $0) } ?? library.selectedRecording)
        let dir = isLiveTarget ? session.currentDirectory : targetRec.map { store.directory(for: $0) }
        guard let dir else { return }

        let targetKey = OCRTextCleaner.comparisonKey(text)
        var screenTexts = store.loadScreenTexts(in: dir)
        let before = screenTexts.count
        screenTexts.removeAll { OCRTextCleaner.comparisonKey($0.text) == targetKey }
        if screenTexts.count == before { return }

        try? store.saveScreenTexts(screenTexts, in: dir)
        if isLiveTarget {
            intelligence.replaceLiveScreenTexts(screenTexts, directory: dir)
        }
        let currentMD = isLiveTarget
            ? (intelligence.liveMinutesMarkdown.isEmpty ? store.loadMinutesMarkdown(in: dir) : intelligence.liveMinutesMarkdown)
            : store.loadMinutesMarkdown(in: dir)
        let recomposed = MinutesSourceComposer.applying(
            source: targetRec?.sourceContext,
            screenTexts: screenTexts,
            to: currentMD,
            isChinese: settings.l10n.isChinese
        )
        saveEditedMinutes(recomposed, recordingID: targetRec?.id, directory: dir)
    }

    func askAboutSeenEntry(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        insightExpanded = false
        qaExpanded = true
        intelligence.qaScopeAll = false
        intelligence.qaQuestion = settings.l10n.tf("seen.askPromptTemplate", String(clean.prefix(320)))
    }

    func restoreMinutesRevision(_ revision: MinutesRevision) {
        let isLive = session.isActive && session.viewingLiveSession
        let targetID = isLive ? session.currentRecording?.id : library.selectedRecordingID
        let targetDir = isLive ? session.currentDirectory : library.selectedRecording.map { store.directory(for: $0) }
        guard let dir = targetDir else { return }
        saveEditedMinutes(revision.markdown, recordingID: targetID, directory: dir)
        showTranscriptNotice(settings.l10n.t("minutes.revisionRestored"))
    }

    func setSummaryLanguage(_ code: String) {
        settings.summaryLanguage = code
        if session.isActive && session.viewingLiveSession {
            session.updateCurrentRecordingMetadata { $0.summaryLanguage = code }
            if let rec = session.currentRecording {
                library.upsertRecord(rec)
            }
            return
        }
        if var rec = library.selectedRecording {
            rec.summaryLanguage = code
            let dir = store.directory(for: rec)
            try? store.saveMetadataOnly(recording: rec, in: dir)
            library.upsertRecord(rec)
        }
    }

    func setMinutesTemplate(_ templateID: String) {
        settings.minutesTemplate = templateID
        if session.isActive && session.viewingLiveSession {
            session.updateCurrentRecordingMetadata { $0.minutesTemplate = templateID }
            if let rec = session.currentRecording {
                library.upsertRecord(rec)
            }
            return
        }
        if var rec = library.selectedRecording {
            rec.minutesTemplate = templateID
            let dir = store.directory(for: rec)
            try? store.saveMetadataOnly(recording: rec, in: dir)
            library.upsertRecord(rec)
        }
    }

    func dismissRecoveredSessionsNotice() {
        recoveredSessionsNotice = nil
    }

    func askCopilot(_ question: String) {
        askCopilot(
            question,
            contextSegments: session.isActive ? session.segments : library.selectedSegments,
            recordingID: session.isActive ? session.currentRecording?.id : library.selectedRecordingID)
    }

    /// Explicit-context variant: stop-finalization asks against the
    /// just-finished recording even if the user reselected another one
    /// while the tail was draining.
    func askCopilot(_ question: String, contextSegments: [Segment], recordingID: String?) {
        intelligence.askCopilot(
            question: question, contextSegments: contextSegments, recordingID: recordingID)
    }

    /// "问问它": ask the pet about the attached window, in the
    /// chat panel beside it. Context is the latest OCR frame
    /// (through the screen-text-to-LLM gate in Intelligence)
    /// plus live transcript when recording; the answer lands
    /// in the chat stream + live/daily record. Suggestion
    /// only — never fills or sends anything.
    var currentPetChatContextKey: String {
        guard let att = perception.attached else { return "" }
        if let winID = perception.attachedWindowIDValue {
            return "\(att.appName)#\(winID)"
        }
        return att.sourceLabel
    }

    private func bindDesktopAgentBridge() {
        intelligence.agentHub.desktopBridge = DesktopAgentBridge(
            attachedWindowSummary: { [weak perception] in
                guard let perception, perception.isAttached, let att = perception.attached else {
                    return nil
                }
                let titlePart = att.windowTitle.isEmpty ? "" : " | \(att.windowTitle)"
                return "[Attached Window: \(att.appName)\(titlePart)]"
            },
            operate: { [weak desktopAutomation] goal, onStatus in
                guard let desktopAutomation else {
                    return "Desktop automation engine unavailable."
                }
                return try await desktopAutomation.runAsTool(goal: goal, onStatus: onStatus)
            },
            watchVideo: { [weak perception, weak videoWatch] in
                guard let perception, let videoWatch else {
                    return "Video Watch unavailable."
                }
                _ = DesktopControlService.attachToActiveBrowser(perception: perception, focusApp: false)
                guard videoWatch.startVideoWatch(autoPlayIfSilent: true) else {
                    return "Could not start Video Watch (check browser attachment or active recording)."
                }
                return "🎬 Started Video Watch (audio transcription + visual keyframes) on the attached browser."
            },
            freefallFallback: { [weak desktopAutomation] goal, extraContext, onPartial in
                guard let desktopAutomation else { return "" }
                return try await desktopAutomation.runUnifiedFreefallFallback(
                    goal: goal,
                    extraContext: extraContext,
                    onPartial: onPartial
                )
            }
        )
    }

    @discardableResult
    func askPetAboutAttachedWindow(_ question: String) -> Bool {
        let live = session.isActive || session.isFinalizing
        let contextKey = currentPetChatContextKey
        let trimmedGoal = question.trimmingCharacters(in: .whitespacesAndNewlines)
        // Tier 0 (Freefall instant.py parity): unambiguous 0-ms shortcuts execute immediately;
        // all natural-language requests go straight to the unified LLM brain (`askPetChat` -> `AgentRuntime`).
        if !trimmedGoal.isEmpty,
           InstantDesktopRouter.canHandleWithoutLLM(trimmedGoal) {
            desktopAutomation.execute(goal: trimmedGoal, contextKey: contextKey)
            return true
        }
        // Only a fresh frame of the currently attached window
        // counts as "current context" — never a stale frame
        // from a previous contact/window or before a pause, and
        // never when the user disabled screen text sharing with LLM.
        var entry: ScreenTextEntry?
        if settings.screenTextToLLMEnabled,
           !perception.watchingPaused,
           let attached = perception.attached,
           let latest = perception.latestScreenEntry,
           latest.appName == attached.appName,
           Date().timeIntervalSince(latest.capturedAt) < 120 {
            entry = latest
        }
        let todayDaily = dailyScreenRecord.flatMap { record in
            ScreenWatchDailyPolicy.isSameDay(
                record.startedAt, Date(), calendar: .current)
                ? record.id : nil
        }

        var targetSegments: [Segment] = live ? session.segments : []
        var targetRecordingID: String? = live ? session.currentRecording?.id : todayDaily
        if !live,
           let watchedID = videoWatch.lastCompletedRecordingID,
           videoWatch.lastCompletedContextKey == contextKey,
           let rec = library.recordings.first(where: { $0.id == watchedID }) {
            let dir = store.directory(for: rec)
            let loadedSegs = store.loadSegments(in: dir)
            if !loadedSegs.isEmpty {
                targetSegments = loadedSegs
                targetRecordingID = watchedID
            }
            if entry == nil {
                let keyframes = store.loadVideoKeyframes(in: dir)
                let timeline = VideoAnalysisComposer.formatKeyframeTimeline(
                    keyframes, isChinese: settings.l10n.isChinese)
                if !timeline.isEmpty {
                    entry = ScreenTextEntry(
                        capturedAt: Date(),
                        appName: rec.sourceContext?.appName ?? rec.title,
                        windowTitle: rec.title,
                        text: timeline
                    )
                }
            }
        }

        // Tier 1 (Freefall true single-stream priority): in builtIn mode, stream directly
        // to the fast Vision+AX executor so line 1 clicks/replies immediately on first newline,
        // avoiding 2 extra outer AgentRuntime hops. Only escalates to AgentRuntime if the LLM
        // emits `need_agent` for external Skills/ChatsHub/MCP/history retrieval.
        let useBuiltIn = (AgentExecutionMode(rawValue: settings.agentExecutionMode) ?? .builtIn) == .builtIn
        if useBuiltIn && settings.translationConfigured && !trimmedGoal.isEmpty {
            intelligence.syncPetChatContext(contextKey)
            let screenText = entry?.text ?? ""
            let history = PetChatPolicy.history(
                messages: intelligence.petChatMessages,
                screenContextAllowed: contextKey.isEmpty || (entry != nil && settings.screenTextToLLMEnabled)
            )
            var capList: [String] = []
            if !targetSegments.isEmpty { capList.append("live/watched recording transcript") }
            if settings.historySourceEnabled { capList.append("Resona past meetings") }
            let enabledSkills = intelligence.agentHub.skillService.skills.filter(\.enabled)
            if !enabledSkills.isEmpty {
                capList.append("Skills(\(enabledSkills.map(\.name).joined(separator: ",")))")
            }
            if settings.activeExternalConnectorCount > 0 { capList.append("external connectors") }
            let enabledMCP = intelligence.agentHub.mcpService.servers.filter(\.enabled)
            if !enabledMCP.isEmpty { capList.append("MCP tools") }
            let canHandoff = !capList.isEmpty

            return desktopAutomation.executeUnifiedStream(
                goal: trimmedGoal,
                contextKey: contextKey,
                canHandoffToAgent: canHandoff,
                externalCapabilitiesHint: capList.joined(separator: ", "),
                screenContextText: screenText,
                history: history
            ) { [weak self] in
                guard let self else { return false }
                return self.intelligence.askPetChat(
                    question: question,
                    contextSegments: targetSegments,
                    recordingID: targetRecordingID,
                    attachedScreenEntry: entry,
                    contextKey: contextKey,
                    skipAppendingUserMessage: true,
                    preserveSteps: true
                )
            }
        }

        return intelligence.askPetChat(
            question: question,
            contextSegments: targetSegments,
            recordingID: targetRecordingID,
            attachedScreenEntry: entry,
            contextKey: contextKey)
    }

    /// L2: Fill a drafted reply into the attached window's input box as an editable draft (never auto-sends).
    @MainActor
    func fillReplyIntoAttachedWindow(_ text: String) async -> DraftFillOutcome {
        let outcome = await perception.fillDraftIntoAttachedWindow(text)
        switch outcome {
        case .filledAXValue, .filledPasteboard:
            intelligence.markReplyFilled(text)
            perception.showNotice(settings.l10n.t("reply.fillNoticeSent"), duration: 4)
        case .needsAccessibilityPermission:
            perception.showNotice(settings.l10n.t("reply.fillNeedsPermission"), duration: 6)
            perception.openAccessibilitySettings()
        case .inputNotFound, .windowNotFound:
            perception.showNotice(settings.l10n.t("reply.fillInputNotFound"), duration: 5)
        }
        return outcome
    }


    func speakerTagPreview(
        for segment: Segment,
        applyToCluster: Bool = true,
        propagateSimilar: Bool
    ) -> VoiceprintTagPlan {
        let inLive = session.isActive && session.viewingLiveSession
        let targetSegments = inLive ? session.segments : library.selectedSegments
        let embeddings: [UUID: [Float]]
        if inLive {
            embeddings = session.currentSessionEmbeddings
        } else if let rec = library.selectedRecording {
            embeddings = voiceprints.loadRecordingEmbeddings(in: store.directory(for: rec))
        } else {
            embeddings = [:]
        }
        if !applyToCluster {
            var collected: [[Float]] = []
            if let raw = embeddings[segment.id] {
                let norm = VoiceprintVector.l2Normalize(raw)
                if !norm.isEmpty { collected.append(norm) }
            }
            return VoiceprintTagPlan(
                matchedSegmentIDs: [segment.id],
                collectedEmbeddings: collected,
                similarPropagatedCount: 0
            )
        }
        let enrolledIDs = Set(voiceprints.profiles.map(\.id))
        return VoiceprintTagPlanner.plan(
            for: segment,
            in: targetSegments,
            embeddingsBySegmentID: embeddings,
            enrolledProfileIDs: enrolledIDs,
            includeSimilarClusters: propagateSimilar
        )
    }

    func tagSpeaker(
        for segment: Segment,
        existingProfileID: String?,
        name: String,
        role: String,
        relationship: String,
        notes: String,
        applyToCluster: Bool = true,
        propagateSimilar: Bool = false,
        replaceExistingVoiceprint: Bool = false,
        enrollSingleSegment: Bool = false
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty || existingProfileID != nil else { return }

        let inLive = session.isActive && session.viewingLiveSession
        let rawRoleInput = role.trimmingCharacters(in: .whitespacesAndNewlines)

        if !applyToCluster {
            let plan = speakerTagPreview(for: segment, applyToCluster: false, propagateSimilar: false)
            var profile: SpeakerProfile?
            if let existingProfileID,
               let existing = voiceprints.profiles.first(where: { $0.id == existingProfileID }) {
                if replaceExistingVoiceprint {
                    profile = voiceprints.upsertProfile(
                        existingID: existing.id,
                        name: trimmedName.isEmpty ? existing.name : trimmedName,
                        role: rawRoleInput.isEmpty ? existing.role : rawRoleInput,
                        relationship: relationship.isEmpty ? existing.relationship : relationship,
                        notes: notes,
                        embeddings: plan.collectedEmbeddings,
                        replaceCentroid: true
                    )
                } else {
                    profile = existing
                }
            } else if enrollSingleSegment, !trimmedName.isEmpty {
                profile = voiceprints.upsertProfile(
                    name: trimmedName,
                    role: rawRoleInput,
                    relationship: relationship,
                    notes: notes,
                    embeddings: plan.collectedEmbeddings
                )
            }

            let resolvedID = profile?.id
                ?? "single-\(segment.id.uuidString.prefix(8))"
            let resolvedName = profile?.name ?? trimmedName
            let resolvedRoleRaw = profile?.role ?? rawRoleInput
            let roleVal = resolvedRoleRaw.isEmpty ? nil : resolvedRoleRaw
            let singleSet: Set<UUID> = [segment.id]

            if inLive {
                session.applySpeakerTag(
                    segmentIDs: singleSet,
                    profileID: resolvedID,
                    name: resolvedName,
                    role: roleVal
                )
            } else if let rec = library.selectedRecording {
                library.updateSelectedSegments(for: rec.id) { selected in
                    for i in selected.indices where selected[i].id == segment.id {
                        selected[i].speakerID = resolvedID
                        selected[i].speakerName = resolvedName
                        selected[i].speakerRole = roleVal
                    }
                }
                try? store.saveSegmentsOnly(library.selectedSegments, in: store.directory(for: rec))
                library.upsertRecord(rec, segments: library.selectedSegments)
            }
            eventBus.publish(.speakerTagged(speakerID: resolvedID, name: resolvedName))
            if replaceExistingVoiceprint, profile != nil {
                showTranscriptNotice(settings.l10n.tf("voiceprint.rebuiltNotice", resolvedName))
            }
            taggingSegment = nil
            return
        }

        let plan = speakerTagPreview(for: segment, applyToCluster: true, propagateSimilar: propagateSimilar)

        let profile: SpeakerProfile?
        if let existingProfileID,
           let existing = voiceprints.profiles.first(where: { $0.id == existingProfileID }) {
            profile = voiceprints.upsertProfile(
                existingID: existing.id,
                name: trimmedName.isEmpty ? existing.name : trimmedName,
                role: rawRoleInput.isEmpty ? existing.role : rawRoleInput,
                relationship: relationship.isEmpty ? existing.relationship : relationship,
                notes: notes,
                embeddings: plan.collectedEmbeddings,
                replaceCentroid: replaceExistingVoiceprint
            )
        } else {
            profile = voiceprints.upsertProfile(
                name: trimmedName,
                role: rawRoleInput,
                relationship: relationship,
                notes: notes,
                embeddings: plan.collectedEmbeddings
            )
        }

        let resolvedID: String
        if let profile {
            resolvedID = profile.id
        } else if existingProfileID == nil {
            resolvedID = "local-\(segment.track.rawValue)-\(UUID().uuidString.prefix(6))"
        } else {
            resolvedID = segment.speakerID ?? "local-\(segment.track.rawValue)-\(UUID().uuidString.prefix(6))"
        }
        let resolvedName = profile?.name ?? trimmedName
        let rawRole = profile?.role ?? rawRoleInput
        let roleVal = rawRole.isEmpty ? nil : rawRole

        if inLive {
            session.applySpeakerTag(
                segmentIDs: plan.matchedSegmentIDs,
                profileID: resolvedID,
                name: resolvedName,
                role: roleVal
            )
        } else if let rec = library.selectedRecording {
            library.updateSelectedSegments(for: rec.id) { selected in
                for i in selected.indices where plan.matchedSegmentIDs.contains(selected[i].id) {
                    selected[i].speakerID = resolvedID
                    selected[i].speakerName = resolvedName
                    selected[i].speakerRole = roleVal
                }
            }
            try? store.saveSegmentsOnly(library.selectedSegments, in: store.directory(for: rec))
            library.upsertRecord(rec, segments: library.selectedSegments)
        }

        eventBus.publish(.speakerTagged(speakerID: resolvedID, name: resolvedName))
        if replaceExistingVoiceprint, profile != nil {
            showTranscriptNotice(settings.l10n.tf("voiceprint.rebuiltNotice", resolvedName))
        }
        taggingSegment = nil

        if profile != nil {
            let sid = resolvedID
            let sname = resolvedName
            let srole = roleVal
            propagateSpeakerAttributionAcrossLibrary(excluding: library.selectedRecordingID) { seg in
                guard seg.speakerID == sid,
                      seg.speakerName != sname || seg.speakerRole != srole
                else { return nil }
                var copy = seg
                copy.speakerName = sname
                copy.speakerRole = srole
                return copy
            }
        }
    }

    private func propagateSpeakerAttributionAcrossLibrary(
        excluding excludedRecordingID: String?,
        transform: @Sendable @escaping (Segment) -> Segment?
    ) {
        let store = self.store
        let targets = library.recordings.filter {
            $0.id != excludedRecordingID && $0.kind != .screenWatch
        }
        guard !targets.isEmpty else { return }
        Task.detached(priority: .utility) {
            for rec in targets {
                let dir = store.directory(for: rec)
                var segs = store.loadSegments(in: dir)
                var touched = false
                for i in segs.indices {
                    if let updated = transform(segs[i]) {
                        segs[i] = updated
                        touched = true
                    }
                }
                if touched {
                    try? store.saveSegmentsOnly(segs, in: dir)
                }
            }
        }
    }

    /// Merge one or more speakers into `target` from the transcript participants UI.
    func mergeRecordingSpeaker(from source: SpeakerSummary, to target: SpeakerSummary) {
        mergeRecordingSpeakers(from: [source], to: target)
    }

    func mergeRecordingSpeakers(from sources: [SpeakerSummary], to target: SpeakerSummary) {
        let validSources = sources.filter { $0.id != target.id }
        guard !validSources.isEmpty else { return }

        var remainingNonEnrolled: [SpeakerSummary] = []
        for source in validSources {
            if source.isEnrolledProfile, target.isEnrolledProfile,
               let srcID = source.speakerID, let dstID = target.speakerID {
                mergeVoiceprintProfiles(sourceID: srcID, targetID: dstID)
            } else {
                remainingNonEnrolled.append(source)
            }
        }
        guard !remainingNonEnrolled.isEmpty else { return }

        let inLive = session.isActive && session.viewingLiveSession
        let targetSegments = inLive ? session.segments : library.selectedSegments
        let sourceIDs = Set(remainingNonEnrolled.map(\.id))
        let matchedIDs = Set(
            targetSegments
                .filter { sourceIDs.contains($0.speakerID ?? "__track_\($0.track.rawValue)") }
                .map(\.id)
        )
        guard !matchedIDs.isEmpty else { return }

        if target.isEnrolledProfile, let targetProfileID = target.speakerID {
            let embeddings = inLive
                ? session.currentSessionEmbeddings
                : (library.selectedRecording.map {
                    voiceprints.loadRecordingEmbeddings(in: store.directory(for: $0))
                } ?? [:])
            let collected = matchedIDs.compactMap { embeddings[$0] }
            if let existing = voiceprints.profiles.first(where: { $0.id == targetProfileID }) {
                _ = voiceprints.upsertProfile(
                    existingID: existing.id,
                    name: existing.name,
                    role: existing.role,
                    relationship: existing.relationship,
                    notes: existing.notes,
                    embeddings: collected
                )
            }
        }

        let resolvedID = target.speakerID ?? "local-\(target.track.rawValue)-\(UUID().uuidString.prefix(6))"
        let roleVal = target.role?.isEmpty == false ? target.role : nil
        if inLive {
            session.applySpeakerTag(
                segmentIDs: matchedIDs,
                profileID: resolvedID,
                name: target.displayName,
                role: roleVal
            )
        } else if let rec = library.selectedRecording {
            library.updateSelectedSegments(for: rec.id) { selected in
                for i in selected.indices where matchedIDs.contains(selected[i].id) {
                    selected[i].speakerID = resolvedID
                    selected[i].speakerName = target.displayName
                    selected[i].speakerRole = roleVal
                }
            }
            try? store.saveSegmentsOnly(library.selectedSegments, in: store.directory(for: rec))
        }
    }

    func updateVoiceprintProfile(
        id: String,
        name: String,
        role: String,
        relationship: String,
        notes: String
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let updated = voiceprints.updateMetadata(
                id: id,
                name: trimmed,
                role: role.trimmingCharacters(in: .whitespacesAndNewlines),
                relationship: relationship.trimmingCharacters(in: .whitespacesAndNewlines),
                notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
              )
        else { return }
        let roleVal = updated.role.isEmpty ? nil : updated.role
        session.syncSpeakerProfile(id: updated.id, name: updated.name, role: roleVal)
        let selectedID = library.selectedRecording?.id
        if let rec = library.selectedRecording {
            var changed = false
            library.updateSelectedSegments(for: rec.id) { selected in
                for i in selected.indices where selected[i].speakerID == updated.id {
                    selected[i].speakerName = updated.name
                    selected[i].speakerRole = roleVal
                    changed = true
                }
            }
            if changed {
                try? store.saveSegmentsOnly(library.selectedSegments, in: store.directory(for: rec))
                library.upsertRecord(rec, segments: library.selectedSegments)
            }
        }
        let pid = updated.id
        let pname = updated.name
        propagateSpeakerAttributionAcrossLibrary(excluding: selectedID) { seg in
            guard seg.speakerID == pid,
                  seg.speakerName != pname || seg.speakerRole != roleVal
            else { return nil }
            var copy = seg
            copy.speakerName = pname
            copy.speakerRole = roleVal
            return copy
        }
    }

    func mergeVoiceprintProfiles(sourceID: String, targetID: String) {
        guard let merged = voiceprints.mergeProfiles(sourceID: sourceID, targetID: targetID) else { return }
        let roleVal = merged.role.isEmpty ? nil : merged.role
        session.replaceSpeakerProfile(fromID: sourceID, toID: merged.id, name: merged.name, role: roleVal)
        let selectedID = library.selectedRecording?.id
        if let rec = library.selectedRecording {
            var changed = false
            library.updateSelectedSegments(for: rec.id) { selected in
                for i in selected.indices where selected[i].speakerID == sourceID || selected[i].speakerID == merged.id {
                    selected[i].speakerID = merged.id
                    selected[i].speakerName = merged.name
                    selected[i].speakerRole = roleVal
                    changed = true
                }
            }
            if changed {
                try? store.saveSegmentsOnly(library.selectedSegments, in: store.directory(for: rec))
                library.upsertRecord(rec, segments: library.selectedSegments)
            }
        }
        let mergedID = merged.id
        let mergedName = merged.name
        propagateSpeakerAttributionAcrossLibrary(excluding: selectedID) { seg in
            guard seg.speakerID == sourceID || seg.speakerID == mergedID,
                  seg.speakerID != mergedID || seg.speakerName != mergedName || seg.speakerRole != roleVal
            else { return nil }
            var copy = seg
            copy.speakerID = mergedID
            copy.speakerName = mergedName
            copy.speakerRole = roleVal
            return copy
        }
    }

    func deleteVoiceprintProfile(id: String, clearCurrentSelection: Bool) {
        voiceprints.deleteProfile(id: id)
        // Always unbind `speakerID` from live/archived segments while preserving
        // already-assigned human speaker names & roles (matches confirmation copy).
        session.clearSpeakerProfile(id: id)
        let selectedID = library.selectedRecording?.id
        if let rec = library.selectedRecording {
            var changed = false
            library.updateSelectedSegments(for: rec.id) { selected in
                for i in selected.indices where selected[i].speakerID == id {
                    selected[i].speakerID = nil
                    if !clearCurrentSelection {
                        continue
                    }
                    changed = true
                }
            }
            if changed {
                try? store.saveSegmentsOnly(library.selectedSegments, in: store.directory(for: rec))
            }
        }
        propagateSpeakerAttributionAcrossLibrary(excluding: selectedID) { seg in
            guard seg.speakerID == id else { return nil }
            var copy = seg
            copy.speakerID = nil
            return copy
        }
    }

    func updateSegmentText(
        segmentID: UUID,
        newText: String,
        addToGlossaryPair: (wrong: String, right: String)? = nil
    ) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let pair = addToGlossaryPair {
            ASRGlossary.addUserRule(wrong: pair.wrong, right: pair.right)
        }
        if session.isActive && session.viewingLiveSession {
            session.updateSegmentText(id: segmentID, text: trimmed)
            if let recID = session.currentRecording?.id {
                markTranscriptMutated(recordingID: recID, directory: session.currentDirectory)
            }
        } else if let rec = library.selectedRecording {
            var changed = false
            library.updateSelectedSegments(for: rec.id) { selected in
                if let idx = selected.firstIndex(where: { $0.id == segmentID }),
                   selected[idx].text != trimmed {
                    selected[idx].text = trimmed
                    changed = true
                }
            }
            if changed {
                let dir = store.directory(for: rec)
                try? store.saveSegmentsOnly(library.selectedSegments, in: dir)
                library.upsertRecord(rec, segments: library.selectedSegments)
                markTranscriptMutated(recordingID: rec.id, directory: dir)
            }
        }
    }

    func scanLibraryForVoiceprints() {
        guard !isScanningVoiceprintLibrary else { return }
        let profiles = voiceprints.profiles.filter { !$0.centroid.isEmpty }
        guard !profiles.isEmpty else {
            voiceprintScanResult = VoiceprintLibraryScanResult(
                matchedRecordingCount: 0, matchedSegmentCount: 0, updatesByRecordingID: [:]
            )
            return
        }
        isScanningVoiceprintLibrary = true
        voiceprintScanResult = nil
        let targets = library.recordings.filter { $0.kind == .meeting || $0.kind == .memo || $0.kind == .imported }
        let store = self.store
        let vpStore = self.voiceprints

        Task { @MainActor [weak self] in
            let scanData: [String: [UUID: SpeakerProfile]] = await Task.detached(priority: .utility) {
                var results: [String: [UUID: SpeakerProfile]] = [:]
                for rec in targets {
                    let dir = store.directory(for: rec)
                    let embs = vpStore.loadRecordingEmbeddings(in: dir)
                    guard !embs.isEmpty else { continue }
                    let segs = store.loadSegments(in: dir)
                    let matched = VoiceprintLibraryScanner.scanRecording(
                        segments: segs,
                        embeddingsBySegmentID: embs,
                        profiles: profiles
                    )
                    if !matched.isEmpty {
                        results[rec.id] = matched
                    }
                }
                return results
            }.value

            guard let self else { return }
            let segCount = scanData.values.reduce(0) { $0 + $1.count }
            self.voiceprintScanResult = VoiceprintLibraryScanResult(
                matchedRecordingCount: scanData.count,
                matchedSegmentCount: segCount,
                updatesByRecordingID: scanData
            )
            self.isScanningVoiceprintLibrary = false
        }
    }

    func applyVoiceprintLibraryScan() {
        guard let result = voiceprintScanResult, !result.updatesByRecordingID.isEmpty else {
            voiceprintScanResult = nil
            return
        }
        let updates = result.updatesByRecordingID
        let store = self.store
        let selectedID = library.selectedRecordingID

        for rec in library.recordings {
            guard let matched = updates[rec.id] else { continue }
            let dir = store.directory(for: rec)
            var segments = (rec.id == selectedID && !library.isLoadingSelection)
                ? library.selectedSegments
                : store.loadSegments(in: dir)
            var changed = false
            for idx in segments.indices {
                if let profile = matched[segments[idx].id] {
                    segments[idx].speakerID = profile.id
                    segments[idx].speakerName = profile.name
                    segments[idx].speakerRole = profile.role.isEmpty ? nil : profile.role
                    changed = true
                }
            }
            if changed {
                try? store.saveSegmentsOnly(segments, in: dir)
                if rec.id == selectedID {
                    library.updateSelectedSegments(for: rec.id) { $0 = segments }
                }
                library.upsertRecord(rec, segments: segments)
            }
        }
        voiceprintScanResult = nil
    }

    func dismissVoiceprintScanResult() {
        voiceprintScanResult = nil
    }


    private func applyHotKeySetting() {
        if settings.memoHotKeyEnabled {
            hotKey.register(
                slot: .memo,
                keyCode: settings.memoHotKeyCode,
                modifiers: settings.memoHotKeyModifiers
            )
        } else {
            hotKey.unregister(slot: .memo)
        }

        if settings.petSummonHotKeyEnabled {
            hotKey.register(
                slot: .petSummon,
                keyCode: settings.petSummonHotKeyCode,
                modifiers: settings.petSummonHotKeyModifiers
            )
            installPetSummonFallbackMonitors()
        } else {
            hotKey.unregister(slot: .petSummon)
            removePetSummonFallbackMonitors()
        }
    }

    private func installPetSummonFallbackMonitors() {
        removePetSummonFallbackMonitors()
        // Some apps (Chrome, WeChat, etc.) occasionally swallow Carbon hotkeys;
        // fallback keyDown monitors with 0.25s summon debounce cover them reliably.
        petSummonGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !event.isARepeat else { return }
            let code = UInt32(event.keyCode)
            let mods = AppSettings.carbonModifiers(from: event.modifierFlags)
            Task { @MainActor [weak self] in
                guard let self,
                      self.recordingHotKeyTarget == nil,
                      self.settings.petSummonHotKeyEnabled,
                      code == self.settings.petSummonHotKeyCode,
                      mods == self.settings.petSummonHotKeyModifiers
                else { return }
                self.pet.summonFromShortcut(appState: self)
            }
        }
        petSummonLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  !event.isARepeat,
                  self.recordingHotKeyTarget == nil,
                  self.settings.petSummonHotKeyEnabled,
                  UInt32(event.keyCode) == self.settings.petSummonHotKeyCode,
                  AppSettings.carbonModifiers(from: event.modifierFlags) == self.settings.petSummonHotKeyModifiers
            else { return event }
            self.pet.summonFromShortcut(appState: self)
            return nil
        }
    }

    private func removePetSummonFallbackMonitors() {
        if let petSummonGlobalMonitor {
            NSEvent.removeMonitor(petSummonGlobalMonitor)
            self.petSummonGlobalMonitor = nil
        }
        if let petSummonLocalMonitor {
            NSEvent.removeMonitor(petSummonLocalMonitor)
            self.petSummonLocalMonitor = nil
        }
    }

    func toggleHotKeyRecording() {
        toggleHotKeyRecording(for: .memo)
    }

    func togglePetSummonHotKeyRecording() {
        toggleHotKeyRecording(for: .petSummon)
    }

    private func toggleHotKeyRecording(for target: HotKeyRecordingTarget) {
        if recordingHotKeyTarget == target {
            stopHotKeyRecording()
            return
        }
        stopHotKeyRecording()
        recordingHotKeyTarget = target
        hotKey.unregisterAll()
        removePetSummonFallbackMonitors()
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape cancels
                Task { @MainActor in self.stopHotKeyRecording() }
                return nil
            }
            let mods = AppSettings.carbonModifiers(from: event.modifierFlags)
            guard mods != 0 else { return nil }
            let capturedCode = UInt32(event.keyCode)
            Task { @MainActor in
                switch target {
                case .memo:
                    self.settings.memoHotKeyCode = capturedCode
                    self.settings.memoHotKeyModifiers = mods
                case .petSummon:
                    self.settings.petSummonHotKeyCode = capturedCode
                    self.settings.petSummonHotKeyModifiers = mods
                }
                self.stopHotKeyRecording()
            }
            return nil
        }
    }

    func stopHotKeyRecording() {
        recordingHotKeyTarget = nil
        if let hotKeyMonitor {
            NSEvent.removeMonitor(hotKeyMonitor)
            self.hotKeyMonitor = nil
        }
        applyHotKeySetting()
    }


    enum DataDirectoryChangeMode {
        case switchOnly
        case migrateAndSwitch
    }

    var currentDataDirectoryURL: URL {
        DataStoragePaths.resolveRootURL(customPath: settings.dataDirectoryPath)
    }

    func inspectCurrentDataDirectory() -> (recordingCount: Int, totalBytes: Int64) {
        DataStoragePaths.inspectUserContent(at: currentDataDirectoryURL)
    }

    @Published var isMigratingStorage: Bool = false
    @Published var isBackupBusy: Bool = false
    @Published var backupStatusMessage: String?
    @Published var diagnosticsExportNotice: String?

    func applyDataDirectoryChange(to rawPath: String, mode: DataDirectoryChangeMode) {
        guard !session.isActive, !session.isFinalizing, !session.isImportingMedia, !isMigratingStorage else {
            lastError = settings.l10n.t("storage.busyError")
            return
        }
        let sourceRoot = currentDataDirectoryURL
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetRoot = DataStoragePaths.resolveRootURL(customPath: trimmed)
        guard sourceRoot.standardizedFileURL != targetRoot.standardizedFileURL else {
            settings.dataDirectoryPath = trimmed
            return
        }

        isMigratingStorage = true
        lastError = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    if mode == .migrateAndSwitch {
                        _ = try DataStoragePaths.migrateUserData(from: sourceRoot, to: targetRoot)
                    } else {
                        try FileManager.default.createDirectory(at: targetRoot, withIntermediateDirectories: true)
                    }
                }.value
                let defaultStd = DataStoragePaths.defaultRootURL.standardizedFileURL
                self.settings.dataDirectoryPath = targetRoot.standardizedFileURL == defaultStd
                    ? ""
                    : targetRoot.path
                self.store.updateBaseDirectory(targetRoot)
                self.voiceprints.reload(fromBaseDirectory: targetRoot)
                self.library.resetForDirectorySwitch()
                self.intelligence.reloadForStorageSwitch(
                    currentPetChatContextKey: OctopusPetController.chatContextKey(appState: self))
            } catch {
                self.lastError = "\(error)"
            }
            self.isMigratingStorage = false
        }
    }

    func openDataFolder() {
        NSWorkspace.shared.open(currentDataDirectoryURL)
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
