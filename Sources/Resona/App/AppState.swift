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
    let recordingWorkflowCoordinator: RecordingWorkflowCoordinator
    let maintenanceCoordinator: MaintenanceCoordinator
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
    @Published private var voiceprintMergeUndo: VoiceprintTransaction.Undo?
    @Published private(set) var voiceprintLibraryNotice: String?
    @Published var detectedMeetingApp: String?
    @Published var liveCopilotOpen: Bool = false
    @Published var copilotDismissedSproutCount: Int = 0
    @Published var speakerActionNotice: String?
    @Published private var speakerEditHistory: [SpeakerEditHistory] = []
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

    private struct SpeakerEditHistory {
        let recordingID: String
        let directoryPath: String
        let edits: [SpeakerIdentityEdit]
    }

    var canUndoSpeakerEdit: Bool {
        guard let context = speakerEditContext else { return false }
        return speakerEditHistory.lastIndex(where: {
            $0.recordingID == context.recordingID
                && $0.directoryPath == context.directory.standardizedFileURL.path
        }) != nil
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
    private var cancellables: Set<AnyCancellable> = []
    private var voiceprintScanID: UUID?
    private var voiceprintScanTask: Task<[String: [UUID: SpeakerProfile]], Never>?

    var canUndoVoiceprintMerge: Bool { voiceprintMergeUndo != nil }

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
        recordingWorkflowCoordinator = RecordingWorkflowCoordinator(
            settings: settings,
            library: library,
            intelligence: intelligence,
            session: session,
            eventBus: eventBus,
            notifications: notifications
        )
        maintenanceCoordinator = MaintenanceCoordinator(
            settings: settings,
            setup: setup,
            store: store,
            voiceprints: voiceprints,
            library: library,
            intelligence: intelligence,
            session: session,
            updater: updater,
            meetingMonitor: meetingMonitor,
            notifications: notifications
        )
        maintenanceCoordinator.installStateBindings(
            setLastError: { [weak self] value in self?.lastError = value },
            setShowUpdateSheet: { [weak self] value in self?.showUpdateSheet = value },
            setRetranscribeTarget: { [weak self] value in self?.retranscribeTargetRecording = value },
            setSpeakerActionNotice: { [weak self] value in self?.speakerActionNotice = value },
            currentSpeakerActionNotice: { [weak self] in self?.speakerActionNotice },
            setRecoveredSessionsNotice: { [weak self] value in self?.recoveredSessionsNotice = value },
            isMigratingStorage: { [weak self] in self?.isMigratingStorage ?? false },
            setIsMigratingStorage: { [weak self] value in self?.isMigratingStorage = value },
            isBackupBusy: { [weak self] in self?.isBackupBusy ?? false },
            setIsBackupBusy: { [weak self] value in self?.isBackupBusy = value },
            setBackupStatusMessage: { [weak self] value in self?.backupStatusMessage = value },
            setDiagnosticsExportNotice: { [weak self] value in self?.diagnosticsExportNotice = value },
            currentPetChatContextKey: { [weak self] in self?.currentPetChatContextKey ?? "" },
            onTranscriptMutated: { [weak self] recordingID, directory in
                self?.markTranscriptMutated(recordingID: recordingID, directory: directory)
            },
            onStorageWillChange: { [weak self] in
                guard let self else { return }
                self.invalidateVoiceprintStorageState()
                for recordingID in self.intelligence.generatingRecordingIDs {
                    self.intelligence.cancelTasks(forRecordingID: recordingID)
                }
                for task in AITaskRegistry.all where task != .digest {
                    self.intelligence.cancelTask(task)
                }
            }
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
        maintenanceCoordinator.startRecoveryCheck()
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
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.setup.refreshPermissions()
                    self?.maybeAutoCheckUpdates()
                }
            }
            .store(in: &cancellables)

        maintenanceCoordinator.startAutomaticUpdateChecks()
        maintenanceCoordinator.scheduleStartupRetentionCleanup()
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
            self.speakerEditHistory.removeAll { $0.recordingID == deletedID }
            self.invalidateVoiceprintScan()
        }
        library.canDeleteRecording = { [weak self] recording in
            self?.canDeleteRecording(recording) ?? true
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
            guard let self else { return nil }
            if self.isMigratingStorage || self.isBackupBusy || self.maintenanceCoordinator.isRecovering {
                return self.settings.l10n.t("storage.busyError")
            }
            return self.videoWatch.isActive ? self.settings.l10n.t("videoWatch.sessionBusy") : nil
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
        recordingWorkflowCoordinator.installSessionHooks(
            onTranscriptMutated: { [weak self] recordingID, directory in
                guard let self else { return }
                self.speakerEditHistory.removeAll { $0.recordingID == recordingID }
                self.invalidateVoiceprintScan()
                self.invalidateVoiceprintAI()
                self.intelligence.cancelTasks(forRecordingID: recordingID)
                self.markTranscriptMutated(recordingID: recordingID, directory: directory)
                self.library.refresh()
            },
            onCopilotQuestion: { [weak self] question, segments, recordingID in
                self?.askCopilot(
                    question,
                    contextSegments: segments,
                    recordingID: recordingID
                )
            },
            setOverlayExpanded: { [weak self] expanded in
                self?.overlayExpanded = expanded
            }
        )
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
        maintenanceCoordinator.maybeAutoCheckUpdates(forceIntervalBypass: forceIntervalBypass)
    }

    func checkForUpdates(manual: Bool = true) {
        maintenanceCoordinator.checkForUpdates(manual: manual)
    }

    func skipAvailableUpdate() {
        maintenanceCoordinator.skipAvailableUpdate()
    }

    var hasWorkBlockingTermination: Bool {
        SessionPolicy.isSessionBusy(state: session.state, isImportingMedia: session.isImportingMedia)
            || session.isFinalizing || maintenanceCoordinator.isRecovering || isBackupBusy || isMigratingStorage
    }

    func canDeleteRecording(_ recording: Recording) -> Bool {
        if session.ownsRecording(id: recording.id) {
            return false
        }
        if videoWatch.isActive && session.currentRecording?.id == recording.id {
            return false
        }
        return true
    }

    func confirmUpdateRestart() -> Bool {
        let canRestart = !hasWorkBlockingTermination
        updater.confirmRestartAndApply(canRestart: canRestart)
        return canRestart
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
        directory: URL? = nil,
        recordHistory: Bool = true
    ) {
        let isEditingLive = (session.isActive && session.viewingLiveSession && directory == nil)
            || (session.isActive && directory != nil && session.currentDirectory?.path == directory?.path)
        if isEditingLive, let dir = session.currentDirectory {
            let previous = store.loadMinutesMarkdown(in: dir)
            if recordHistory && previous != markdown {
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
        if recordHistory && previous != markdown {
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
        let targetRec = isLive ? session.currentRecording : library.selectedRecording
        let targetID = targetRec?.id ?? library.selectedRecordingID
        let targetDir = isLive ? session.currentDirectory : targetRec.map { store.directory(for: $0) }
        guard let dir = targetDir else { return }

        let current = isLive
            ? (intelligence.liveMinutesMarkdown.isEmpty ? store.loadMinutesMarkdown(in: dir) : intelligence.liveMinutesMarkdown)
            : store.loadMinutesMarkdown(in: dir)
        let currentTrimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        let history = store.loadMinutesHistory(in: dir)
        let alreadyArchived = history.contains {
            $0.markdown.trimmingCharacters(in: .whitespacesAndNewlines) == currentTrimmed
        }
        if !currentTrimmed.isEmpty && !alreadyArchived
            && currentTrimmed != revision.markdown.trimmingCharacters(in: .whitespacesAndNewlines) {
            store.appendMinutesRevision(
                current,
                templateID: targetRec?.minutesTemplate ?? settings.minutesTemplate,
                language: targetRec?.summaryLanguage ?? settings.summaryLanguage,
                note: "snapshot",
                in: dir
            )
        }
        saveEditedMinutes(revision.markdown, recordingID: targetID, directory: dir, recordHistory: false)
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
                let handoffKey = self.currentPetChatContextKey
                return self.intelligence.askPetChat(
                    question: question,
                    contextSegments: targetSegments,
                    recordingID: targetRecordingID,
                    attachedScreenEntry: entry,
                    contextKey: handoffKey,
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

    private typealias SpeakerEditContext = (recordingID: String, directory: URL, live: Bool, segments: [Segment])

    private var isVoiceprintLibraryBusy: Bool {
        library.isLoadingSelection || isMigratingStorage || isBackupBusy || maintenanceCoordinator.isRecovering
            || SessionPolicy.isSessionBusy(state: session.state, isImportingMedia: session.isImportingMedia)
            || intelligence.state(for: .digest).isRunning || videoWatch.isActive
    }

    private var speakerEditContext: SpeakerEditContext? {
        guard !isMigratingStorage, !isBackupBusy, !maintenanceCoordinator.isRecovering,
              !session.isImportingMedia, !session.isFinalizing,
              session.state != .starting else { return nil }
        let live = session.isActive && session.viewingLiveSession
        if live {
            guard let recording = session.currentRecording,
                  let directory = session.currentDirectory else { return nil }
            return (recording.id, directory, true, session.segments)
        }
        guard !library.isLoadingSelection,
              let recording = library.selectedRecording,
              !session.isActive else { return nil }
        return (recording.id, store.directory(for: recording), false, library.selectedSegments)
    }

    private func rememberSpeakerEdit(
        recordingID: String,
        directory: URL,
        edits: [SpeakerIdentityEdit]
    ) {
        guard !edits.isEmpty else { return }
        speakerEditHistory.append(SpeakerEditHistory(
            recordingID: recordingID,
            directoryPath: directory.standardizedFileURL.path,
            edits: edits
        ))
        if speakerEditHistory.count > 32 {
            speakerEditHistory.removeFirst(speakerEditHistory.count - 32)
        }
    }

    private func applySpeakerEdits(
        _ edits: [SpeakerIdentityEdit],
        context: SpeakerEditContext,
        rememberHistory: Bool = true
    ) -> Bool {
        guard !edits.isEmpty else { return false }
        let updated: [Segment]
        do {
            updated = try VoiceprintTransaction.perform(store: voiceprints, directories: [context.directory]) {
                let latest = try speakerSegmentsForWrite(context)
                guard Set(edits.map(\.segmentID)).count == edits.count,
                      let updated = VoiceprintEditPolicy.applying(edits, to: latest) else {
                    throw speakerEditConflict()
                }
                try store.saveSegmentsOnly(updated, in: context.directory)
                return updated
            }
        } catch {
            lastError = settings.l10n.tf("voiceprint.transactionFailed", error.localizedDescription)
            return false
        }
        publishSpeakerEdits(updated, context: context)
        if rememberHistory {
            rememberSpeakerEdit(
                recordingID: context.recordingID, directory: context.directory, edits: edits)
        }
        return true
    }

    private func speakerSegmentsForWrite(_ context: SpeakerEditContext) throws -> [Segment] {
        if context.live { return context.segments }
        let data = try Data(contentsOf: context.directory.appendingPathComponent("segments.json"))
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw speakerEditConflict()
        }
        var ids: Set<UUID> = []
        for row in rows {
            guard let rawID = row["id"] as? String, let id = UUID(uuidString: rawID),
                  ids.insert(id).inserted else { throw speakerEditConflict() }
        }
        return try RecordingStore.decoder().decode([Segment].self, from: data)
    }

    private func speakerEditConflict() -> NSError {
        NSError(domain: "Resona.Voiceprint", code: 2, userInfo: [
            NSLocalizedDescriptionKey: settings.l10n.isChinese
                ? "录音片段缺失、标识重复或说话人标注已更改。请重新打开录音后再试。"
                : "Segments are missing, have duplicate IDs, or have changed speaker labels. Reopen the recording and try again."
        ])
    }

    private func publishSpeakerEdits(_ segments: [Segment], context: SpeakerEditContext) {
        if context.live {
            session.publishPersistedSpeakerSegments(segments)
            intelligence.cancelTask(.copilot)
        } else if let recording = library.selectedRecording, recording.id == context.recordingID {
            library.updateSelectedSegments(for: recording.id) { $0 = segments }
            library.upsertRecord(recording, segments: segments)
            library.refresh()
        }
        invalidateVoiceprintScan()
        invalidateSpeakerDerivedData(recordingID: context.recordingID, directory: context.directory)
    }

    private func invalidateSpeakerDerivedData(recordingID: String, directory: URL) {
        intelligence.cancelTasks(forRecordingID: recordingID)
        markTranscriptMutated(recordingID: recordingID, directory: directory)
    }

    @discardableResult
    func undoSpeakerEdit() -> Bool {
        guard let context = speakerEditContext,
              let index = speakerEditHistory.lastIndex(where: {
                  $0.recordingID == context.recordingID
                      && $0.directoryPath == context.directory.standardizedFileURL.path
              }) else { return false }
        let last = speakerEditHistory[index]
        let edits = context.live
            ? VoiceprintEditPolicy.undoEdits(for: context.segments, history: last.edits)
            : last.edits.map { $0.reversed() }
        guard !edits.isEmpty else {
            speakerEditHistory.remove(at: index)
            return false
        }
        guard applySpeakerEdits(edits, context: context, rememberHistory: false) else { return false }
        speakerEditHistory.remove(at: index)
        return true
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
        enrollSingleSegment: Bool = false,
        appendExistingVoiceprint: Bool = false
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty || existingProfileID != nil else { return }

        guard let context = speakerEditContext else {
            lastError = settings.l10n.t("voiceprint.libraryBusy")
            return
        }
        guard let currentSegment = context.segments.first(where: { $0.id == segment.id }) else {
            lastError = settings.l10n.isChinese
                ? "标注目标不属于当前录音"
                : "Speaker tag target is not in the current recording"
            return
        }
        let selectedExisting = voiceprints.profiles.first { $0.id == existingProfileID }
        if existingProfileID != nil, selectedExisting == nil {
            lastError = settings.l10n.isChinese
                ? "所选声纹档案不存在"
                : "Selected voiceprint profile no longer exists"
            return
        }
        let rawRoleInput = role.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = speakerTagPreview(
            for: currentSegment,
            applyToCluster: applyToCluster,
            propagateSimilar: applyToCluster && propagateSimilar
        )
        guard !enrollSingleSegment || !plan.collectedEmbeddings.isEmpty else {
            lastError = settings.l10n.isChinese
                ? "所选片段已没有可用声纹样本，无法创建声纹档案。未保存标注。"
                : "The selected excerpt no longer has voiceprint samples. The profile and speaker tag were not saved."
            return
        }
        guard !(replaceExistingVoiceprint && appendExistingVoiceprint),
              (!(replaceExistingVoiceprint || appendExistingVoiceprint)
                  || (selectedExisting != nil && !plan.collectedEmbeddings.isEmpty)) else {
            lastError = settings.l10n.t("voiceprint.samplesUnavailable")
            return
        }

        let shouldEnroll = selectedExisting == nil && enrollSingleSegment
        let changesProfile = replaceExistingVoiceprint || appendExistingVoiceprint || shouldEnroll
        let resolvedName = trimmedName.isEmpty
            ? (selectedExisting?.name ?? currentSegment.speakerName ?? "")
            : trimmedName
        let rawRole = rawRoleInput.isEmpty
            ? (selectedExisting?.role ?? currentSegment.speakerRole ?? "")
            : rawRoleInput
        let targetIDs = applyToCluster ? plan.matchedSegmentIDs : [currentSegment.id]
        guard targetIDs.contains(currentSegment.id) else { return }
        do {
            let (id, edits, updated) = try VoiceprintTransaction.perform(store: voiceprints, directories: [context.directory]) {
                let latest = try speakerSegmentsForWrite(context)
                if !context.live {
                    let expected = context.segments.filter { targetIDs.contains($0.id) }
                    let current = Dictionary(uniqueKeysWithValues: latest.lazy.filter { targetIDs.contains($0.id) }
                        .map { ($0.id, SpeakerIdentityFields($0)) })
                    guard expected.count == targetIDs.count, Set(expected.map(\.id)) == targetIDs,
                          expected.allSatisfy({ current[$0.id] == SpeakerIdentityFields($0) }) else {
                        throw speakerEditConflict()
                    }
                }
                var profile = selectedExisting
                if changesProfile {
                    profile = voiceprints.upsertProfile(
                        existingID: selectedExisting?.id,
                        name: appendExistingVoiceprint ? (selectedExisting?.name ?? resolvedName) : resolvedName,
                        role: appendExistingVoiceprint ? (selectedExisting?.role ?? "") : rawRole,
                        relationship: appendExistingVoiceprint || (replaceExistingVoiceprint && relationship.isEmpty)
                            ? (selectedExisting?.relationship ?? "") : relationship,
                        notes: appendExistingVoiceprint ? "" : notes,
                        embeddings: plan.collectedEmbeddings,
                        replaceCentroid: replaceExistingVoiceprint
                    )
                    guard profile != nil else {
                        throw NSError(domain: "Resona.Voiceprint", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: voiceprints.lastPersistenceError ?? settings.l10n.t("voiceprint.samplesUnavailable")
                        ])
                    }
                }
                let id = profile?.id ?? "local-\(currentSegment.track.rawValue)-\(UUID().uuidString.prefix(6))"
                let edits = VoiceprintEditPolicy.edits(
                    for: targetIDs, in: context.segments, id: id, name: resolvedName,
                    role: rawRole.isEmpty ? nil : rawRole, locked: true
                )
                guard !edits.isEmpty else { return (id, edits, Optional<[Segment]>.none) }
                guard let updated = VoiceprintEditPolicy.applying(edits, to: latest) else {
                    throw speakerEditConflict()
                }
                try store.saveSegmentsOnly(updated, in: context.directory)
                return (id, edits, Optional(updated))
            }
            if changesProfile {
                invalidateVoiceprintStorageState()
                invalidateVoiceprintAI()
            }
            if let updated {
                publishSpeakerEdits(updated, context: context)
                rememberSpeakerEdit(recordingID: context.recordingID, directory: context.directory, edits: edits)
            }
            if updated != nil || changesProfile {
                eventBus.publish(.speakerTagged(speakerID: id, name: resolvedName))
            }
            if replaceExistingVoiceprint || appendExistingVoiceprint {
                let noticeKey = replaceExistingVoiceprint ? "voiceprint.rebuiltNotice" : "voiceprint.appendedNotice"
                showTranscriptNotice(settings.l10n.tf(noticeKey, selectedExisting?.name ?? resolvedName))
            }
            taggingSegment = nil
        } catch {
            lastError = settings.l10n.tf("voiceprint.transactionFailed", error.localizedDescription)
        }
    }

    /// Merge one or more speakers into `target` from the transcript participants UI.
    func mergeRecordingSpeaker(from source: SpeakerSummary, to target: SpeakerSummary) {
        _ = mergeRecordingSpeakers(from: [source], to: target)
    }

    @discardableResult
    func mergeRecordingSpeakers(from sources: [SpeakerSummary], to target: SpeakerSummary) -> Bool {
        let inLive = session.isActive && session.viewingLiveSession
        guard let context = speakerEditContext, context.live == inLive else { return false }
        let validSources = sources.filter { $0.id != target.id }
        guard !validSources.isEmpty else { return false }
        guard !VoiceprintEditPolicy.explicitGroupIDs(for: target, in: context.segments).isEmpty else {
            return false
        }
        var matchedIDs = VoiceprintEditPolicy.explicitGroupIDs(for: target, in: context.segments)
        for source in validSources {
            let ids = VoiceprintEditPolicy.explicitGroupIDs(for: source, in: context.segments)
            guard !ids.isEmpty else { return false }
            matchedIDs.formUnion(ids)
        }

        let resolvedID = target.speakerID ?? "local-\(target.track.rawValue)-\(UUID().uuidString.prefix(6))"
        let roleVal = target.role?.isEmpty == false ? target.role : nil
        let edits = VoiceprintEditPolicy.edits(
            for: matchedIDs,
            in: context.segments,
            id: resolvedID,
            name: target.displayName,
            role: roleVal,
            locked: true
        )
        return applySpeakerEdits(edits, context: context)
    }

    @discardableResult
    func moveSpeakerSegments(
        _ ids: Set<UUID>,
        to target: SpeakerSummary?,
        newName: String?
    ) -> Bool {
        guard let context = speakerEditContext, !ids.isEmpty else { return false }
        let selectedIDs = Set(context.segments.filter { ids.contains($0.id) }.map(\.id))
        guard selectedIDs.count == ids.count else { return false }
        if let target,
           VoiceprintEditPolicy.explicitGroupIDs(for: target, in: context.segments).isEmpty {
            return false
        }
        let trimmedName = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID: String?
        let resolvedName: String?
        let resolvedRole: String?
        let lock: Bool?
        if let target {
            resolvedID = target.speakerID
                ?? "local-\(target.track.rawValue)-\(UUID().uuidString.prefix(6))"
            resolvedName = target.displayName
            resolvedRole = target.role?.isEmpty == false ? target.role : nil
            lock = true
        } else if let trimmedName, !trimmedName.isEmpty {
            resolvedID = "local-\(UUID().uuidString.prefix(8))"
            resolvedName = trimmedName
            resolvedRole = nil
            lock = true
        } else {
            resolvedID = "local-unknown-\(UUID().uuidString)"
            resolvedName = settings.l10n.isChinese ? "待识别" : "Unidentified"
            resolvedRole = nil
            lock = true
        }
        let edits = VoiceprintEditPolicy.edits(
            for: selectedIDs,
            in: context.segments,
            id: resolvedID,
            name: resolvedName,
            role: resolvedRole,
            locked: lock
        )
        return applySpeakerEdits(edits, context: context)
    }

    func updateVoiceprintProfile(
        id: String,
        name: String,
        role: String,
        relationship: String,
        notes: String
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        applyVoiceprintLibraryChange(.update(
            id: id, name: trimmed,
            role: role.trimmingCharacters(in: .whitespacesAndNewlines),
            relationship: relationship.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
    }

    func mergeVoiceprintProfiles(sourceID: String, targetID: String) {
        applyVoiceprintLibraryChange(.merge(sourceID: sourceID, targetID: targetID))
    }

    func deleteVoiceprintProfile(id: String, clearCurrentSelection _: Bool) {
        applyVoiceprintLibraryChange(.delete(id: id))
    }

    func undoLastVoiceprintMerge() {
        guard let undo = voiceprintMergeUndo else { return }
        if applyVoiceprintLibraryChange(.undo(undo)) {
            voiceprintLibraryNotice = settings.l10n.t("voiceprint.mergeUndone")
        }
    }

    @discardableResult
    private func applyVoiceprintLibraryChange(_ change: VoiceprintTransaction.Change) -> Bool {
        guard !isVoiceprintLibraryBusy else {
            reportVoiceprintLibraryError(settings.l10n.t("voiceprint.libraryBusy"))
            return false
        }
        do {
            let result = try VoiceprintTransaction.applyLibraryChange(store: voiceprints, recordings: store, change: change)
            invalidateVoiceprintStorageState()
            if case .merge = change {
                voiceprintMergeUndo = result.undo
            }
            invalidateVoiceprintAI()
            publishVoiceprintLibraryChanges(result.changed)
            return true
        } catch {
            reportVoiceprintLibraryError(settings.l10n.tf("voiceprint.transactionFailed", error.localizedDescription))
            return false
        }
    }

    private func reportVoiceprintLibraryError(_ message: String) {
        voiceprintLibraryNotice = message
        lastError = message
    }

    private func invalidateVoiceprintStorageState() {
        voiceprintMergeUndo = nil
        voiceprintLibraryNotice = nil
        speakerEditHistory.removeAll()
        invalidateVoiceprintScan()
    }

    private func invalidateVoiceprintAI() {
        intelligence.cancelTask(.questionAnswer)
    }

    private func publishVoiceprintLibraryChanges(_ changed: [(recording: Recording, segments: [Segment])]) {
        guard !changed.isEmpty else { return }
        let selectedID = library.selectedRecordingID
        for (recording, persistedSegments) in changed {
            let segments = persistedSegments.sorted { $0.start < $1.start }
            if recording.id == selectedID {
                library.updateSelectedSegments(for: recording.id) { $0 = segments }
            }
            library.upsertRecord(recording, segments: segments)
            invalidateSpeakerDerivedData(recordingID: recording.id, directory: store.directory(for: recording))
        }
        library.refreshAfterSpeakerChanges(recordingIDs: Set(changed.map { $0.recording.id }))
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
        guard !isVoiceprintLibraryBusy else {
            reportVoiceprintLibraryError(settings.l10n.t("voiceprint.libraryBusy"))
            return
        }
        voiceprintLibraryNotice = nil
        let profiles = voiceprints.profiles.filter { !$0.centroid.isEmpty }
        guard !profiles.isEmpty else {
            voiceprintScanResult = VoiceprintLibraryScanResult(
                matchedRecordingCount: 0, matchedSegmentCount: 0, updatesByRecordingID: [:]
            )
            return
        }
        isScanningVoiceprintLibrary = true
        voiceprintScanResult = nil
        let scanID = UUID()
        voiceprintScanID = scanID
        let store = self.store
        let root = store.rootURL
        let targets = library.recordings
            .filter { $0.kind == .meeting || $0.kind == .memo || $0.kind == .imported }
            .map { (id: $0.id, directory: store.directory(for: $0)) }
        let vpStore = self.voiceprints

        let task = Task.detached(priority: .utility) {
            var results: [String: [UUID: SpeakerProfile]] = [:]
            for (recordingID, dir) in targets {
                guard !Task.isCancelled else { break }
                let embs = vpStore.loadRecordingEmbeddings(in: dir)
                guard !embs.isEmpty else { continue }
                let segs = store.loadSegments(in: dir)
                let matched = VoiceprintLibraryScanner.scanRecording(
                    segments: segs,
                    embeddingsBySegmentID: embs,
                    profiles: profiles
                )
                if !matched.isEmpty {
                    results[recordingID] = matched
                }
            }
            return results
        }
        voiceprintScanTask = task

        Task { @MainActor [weak self] in
            let scanData = await task.value
            guard let self, self.voiceprintScanID == scanID else { return }
            self.voiceprintScanID = nil
            self.voiceprintScanTask = nil
            self.isScanningVoiceprintLibrary = false
            guard self.store.rootURL == root, !self.isVoiceprintLibraryBusy else { return }
            let segCount = scanData.values.reduce(0) { $0 + $1.count }
            self.voiceprintScanResult = VoiceprintLibraryScanResult(
                matchedRecordingCount: scanData.count,
                matchedSegmentCount: segCount,
                updatesByRecordingID: scanData
            )
        }
    }

    func applyVoiceprintLibraryScan() {
        guard !isVoiceprintLibraryBusy else {
            reportVoiceprintLibraryError(settings.l10n.t("voiceprint.libraryBusy"))
            return
        }
        guard let result = voiceprintScanResult, !result.updatesByRecordingID.isEmpty else {
            voiceprintScanResult = nil
            return
        }
        let profiles = voiceprints.profiles.filter { !$0.centroid.isEmpty }
        var changed: [(recording: Recording, segments: [Segment])] = []
        for rec in library.recordings {
            guard let preview = result.updatesByRecordingID[rec.id] else { continue }
            let dir = store.directory(for: rec)
            var segments = store.loadSegments(in: dir)
            let assignments = VoiceprintLibraryScanner.scanRecording(
                segments: segments,
                embeddingsBySegmentID: voiceprints.loadRecordingEmbeddings(in: dir),
                profiles: profiles
            )
            var touched = false
            for idx in segments.indices {
                let id = segments[idx].id
                guard let profile = assignments[id], preview[id] == profile else { continue }
                segments[idx].speakerID = profile.id
                segments[idx].speakerName = profile.name
                segments[idx].speakerRole = profile.role.isEmpty ? nil : profile.role
                touched = true
            }
            if touched { changed.append((rec, segments)) }
        }
        guard !changed.isEmpty else {
            invalidateVoiceprintScan()
            return
        }
        do {
            let directories = changed.map { store.directory(for: $0.recording) }
            try VoiceprintTransaction.perform(store: voiceprints, directories: directories) {
                for (update, directory) in zip(changed, directories) {
                    try store.saveSegmentsOnly(update.segments, in: directory)
                }
            }
            let recordingIDs = Set(changed.map { $0.recording.id })
            speakerEditHistory.removeAll { recordingIDs.contains($0.recordingID) }
            invalidateVoiceprintScan()
            voiceprintLibraryNotice = nil
            invalidateVoiceprintAI()
            publishVoiceprintLibraryChanges(changed)
        } catch {
            reportVoiceprintLibraryError(settings.l10n.tf("voiceprint.transactionFailed", error.localizedDescription))
        }
    }

    func dismissVoiceprintScanResult() {
        invalidateVoiceprintScan()
    }

    private func invalidateVoiceprintScan() {
        voiceprintScanTask?.cancel()
        voiceprintScanTask = nil
        voiceprintScanID = nil
        isScanningVoiceprintLibrary = false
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
        maintenanceCoordinator.currentDataDirectoryURL
    }

    func inspectCurrentDataDirectory() -> (recordingCount: Int, totalBytes: Int64) {
        maintenanceCoordinator.inspectCurrentDataDirectory()
    }

    @Published var isMigratingStorage: Bool = false
    @Published var isBackupBusy: Bool = false
    @Published var backupStatusMessage: String?
    @Published var diagnosticsExportNotice: String?

    func applyDataDirectoryChange(to rawPath: String, mode: DataDirectoryChangeMode) {
        maintenanceCoordinator.applyDataDirectoryChange(to: rawPath, mode: mode)
    }

    func openDataFolder() {
        maintenanceCoordinator.openDataFolder()
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
