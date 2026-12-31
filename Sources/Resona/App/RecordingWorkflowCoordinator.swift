import AppKit
import Foundation

@MainActor
final class RecordingWorkflowCoordinator {
    private let settings: AppSettings
    private let library: LibraryStore
    private let intelligence: IntelligenceStore
    private let session: SessionStore
    private let eventBus: ResonaEventBus
    private let notifications: NotificationService

    init(
        settings: AppSettings,
        library: LibraryStore,
        intelligence: IntelligenceStore,
        session: SessionStore,
        eventBus: ResonaEventBus,
        notifications: NotificationService
    ) {
        self.settings = settings
        self.library = library
        self.intelligence = intelligence
        self.session = session
        self.eventBus = eventBus
        self.notifications = notifications
    }

    func installSessionHooks(
        onTranscriptMutated: @escaping (String, URL?) -> Void,
        onCopilotQuestion: @escaping (String, [Segment], String?) -> Void,
        setOverlayExpanded: @escaping (Bool) -> Void
    ) {
        session.onSegmentsCommitted = { [weak self] resolved, recording, directory, allSegments in
            guard let self else { return }
            if self.session.isActive {
                self.intelligence.maybeUpdateLiveMinutes(
                    recording: recording, segments: allSegments, directory: directory)
            }
            guard self.session.currentKind == .meeting,
                  self.session.sessionTranslateEnabled,
                  self.intelligence.translationConfigured else { return }
            let context = Array(allSegments.suffix(4))
            let targetLanguage = self.settings.translationTargetLanguage
            for segment in resolved {
                self.intelligence.enqueueLiveTranslation(
                    segment: segment,
                    context: context,
                    targetLanguage: targetLanguage
                ) { [weak self] translated, failure in
                    self?.session.applyTranslation(
                        segmentID: segment.id,
                        translation: translated,
                        error: failure
                    )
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

        session.onSessionFinished = { [weak self] recording, segments, directory,
                                       whisperQuestion, selectedIDAtStop in
            guard let self else { return }
            setOverlayExpanded(false)
            if self.library.filter != .all && !self.library.filter.matches(recording.kind) {
                self.library.filter = .all
            }
            self.library.upsertRecord(recording, segments: segments)
            if RecordingWorkflowPolicy.shouldSelectFinishedRecording(
                selectedRecordingIDAtStop: selectedIDAtStop,
                finishedRecordingID: recording.id,
                currentSelectedRecordingID: self.library.selectedRecordingID
            ) {
                self.library.select(id: recording.id)
                self.library.updateSelectedSegments(for: recording.id) { $0 = segments }
                self.library.reloadSelectedPlayback()
            }
            self.eventBus.publish(.sessionFinished(
                recording: recording, segments: segments, directory: directory))
            if !self.session.suppressAutoPostProcessingOnStop {
                self.intelligence.autoTitleAndSummarizeIfNeeded(
                    recording: recording, segments: segments, directory: directory, live: false)
            }
            self.handleMemoAutoPasteIfNeeded(
                recording: recording, segments: segments, directory: directory)
            if let whisperQuestion {
                onCopilotQuestion(whisperQuestion, segments, recording.id)
            }
        }

        session.onWhisperQuestion = { question, segments, recordingID in
            onCopilotQuestion(question, segments, recordingID)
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
                recording: recording, segments: segments, directory: directory, live: false)
            if self.settings.osNotificationsEnabled {
                let isChinese = self.settings.l10n.isChinese
                self.notifications.notifyTaskCompleted(
                    title: isChinese ? "媒体导入完成" : "Media Import Finished",
                    body: recording.title,
                    recordingID: recording.id
                )
            }
        }
        session.onImportAborted = { [weak self] recordingID in
            guard let self, let recordingID else { return }
            self.library.removeRecord(id: recordingID)
        }
        session.onReTranscribeFinished = { [weak self] recording, segments, directory in
            guard let self else { return }
            onTranscriptMutated(recording.id, directory)
            self.library.upsertRecord(recording, segments: segments)
            self.library.updateSelectedSegments(for: recording.id) { $0 = segments }
            if self.library.selectedRecordingID == recording.id {
                self.library.reloadSelectedPlayback()
            }
        }
    }

    private func handleMemoAutoPasteIfNeeded(
        recording: Recording,
        segments: [Segment],
        directory: URL
    ) {
        guard recording.kind == .memo, settings.memoAutoPasteEnabled else { return }
        let rawText = segments
            .sorted { $0.start < $1.start }
            .map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else { return }

        let shouldPolish = settings.memoAutoPolishEnabled && intelligence.isConfigured
        Task { @MainActor [weak self] in
            guard let self else { return }
            var output = rawText
            if shouldPolish,
               let polished = try? await self.intelligence.polishMemoText(rawText),
               !polished.isEmpty {
                output = polished
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(output, forType: .string)

            let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let isOwnApp = frontBundle == Bundle.main.bundleIdentifier
            if !isOwnApp && AXIsProcessTrusted() {
                try? await Task.sleep(for: .milliseconds(80))
                Self.postPasteKeystroke()
            }
        }
    }

    private static func postPasteKeystroke() {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        else { return }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
