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
    let updater = UpdateService()
    /// Presentation controllers, injected into their surfaces
    /// (blueprint §2.6 slice 5 — no singletons).
    let overlay = SubtitleOverlayController()
    let pet = OctopusPetController()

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
    @Published var detailTab: String = "transcript" // "minutes" | "transcript"
    /// Selected settings section (custom static sidebar navigation).
    @Published var settingsTab: String = "general"
    @Published var taggingSegment: Segment?
    @Published var isRecordingHotKey: Bool = false

    private var hotKeyMonitor: Any?
    private let hotKey = HotKeyManager()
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
        wireCrossDomainHooks()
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
            Task { @MainActor in self?.session.toggleMemo() }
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

    /// All cross-domain wiring in one place (blueprint §2.8):
    /// stores never hold each other; the root sequences them.
    private func wireCrossDomainHooks() {
        library.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.session.viewingLiveSession = false
            self.intelligence.selectionChanged()
        }
        library.onError = { [weak self] message in
            self?.lastError = message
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

        session.onError = { [weak self] message in
            self?.lastError = message
        }
        session.onSessionBegan = { [weak self] in
            guard let self else { return }
            self.intelligence.beginSession()
            // OCR taken just before starting (attached, then record)
            // joins this session instead of being dropped.
            for entry in self.perception.takePendingScreenTexts() {
                self.intelligence.appendScreenText(entry, directory: nil)
            }
        }
        // Perception seams (blueprint §2.9): binding flows into
        // Session (record source stamp) and Intelligence (minutes
        // context); OCR flows into Intelligence, or queues in
        // Perception when no session is live. No store reaches
        // into another — the root sequences them.
        session.attachedSourceProvider = { [weak self] in
            self?.perception.attached
        }
        perception.onBindingChanged = { [weak self] source in
            guard let self else { return }
            self.intelligence.setAttachedSource(source)
            self.session.updateAttachedSource(source)
        }
        perception.onScreenText = { [weak self] entry in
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
                return isNew
            }
            return self.perception.queuePendingScreenText(entry)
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
        session.onSessionFinished = { [weak self] recording, segments, directory, whisperQuestion, selectedIDAtStop in
            guard let self else { return }
            self.overlayExpanded = false
            self.library.refresh()
            // Land on the just-finished recording so insight
            // generation is one click away — unless the user
            // deliberately selected another one while finalization
            // was draining.
            if self.library.selectedRecordingID == selectedIDAtStop {
                self.library.select(id: recording.id)
            }
            self.eventBus.publish(.sessionFinished(
                recording: recording, segments: segments, directory: directory))
            self.intelligence.autoTitleAndSummarizeIfNeeded(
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
            self.library.refresh()
            self.library.select(id: recording.id)
        }
        session.onImportSegments = { [weak self] recordingID, segments in
            self?.library.updateSelectedSegments(for: recordingID) { $0 = segments }
        }
        session.onImportFinished = { [weak self] recording, segments, directory in
            guard let self else { return }
            self.library.refresh()
            self.library.select(id: recording.id)
            self.intelligence.autoTitleAndSummarizeIfNeeded(
                recording: recording, segments: segments, directory: directory,
                live: false)
        }
        session.onImportAborted = { [weak self] recordingID in
            guard let self else { return }
            if let recordingID, self.library.selectedRecordingID == recordingID {
                self.library.select(id: nil)
            }
            self.library.refresh()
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
        intelligence.copyMinutes(displayedMinutesMarkdown)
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
        let inLive = session.isActive && session.viewingLiveSession
        let targetSegments = inLive ? session.segments : library.selectedSegments

        var collectedEmbeddings: [[Float]] = []
        if inLive {
            let ids = targetSegments
                .filter { (targetSpeakerID != nil && $0.speakerID == targetSpeakerID) || $0.id == segment.id }
                .map(\.id)
            collectedEmbeddings = session.embeddings(forSegmentIDs: ids)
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
            session.applySpeakerTag(segmentID: segment.id, speakerID: targetSpeakerID,
                                    profileID: profile.id, name: profile.name, role: roleVal)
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


    func openDataFolder() {
        NSWorkspace.shared.open(store.rootURL.deletingLastPathComponent())
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
