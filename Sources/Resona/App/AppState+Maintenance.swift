import Foundation

/// Compatibility forwarding for maintenance commands plus memo hotkeys and
/// deep-link presentation state. Maintenance orchestration lives in
/// `MaintenanceCoordinator`; AppState remains the composition root and keeps
/// the existing View-facing API stable.
extension AppState {
    func requestRetranscribe(_ recording: Recording) {
        maintenanceCoordinator.requestRetranscribe(recording)
    }

    func confirmRetranscribe(_ recording: Recording, overrides: ASRRunOverrides) {
        maintenanceCoordinator.confirmRetranscribe(recording, overrides: overrides)
    }

    @discardableResult
    func reclusterSelectedRecording() -> Int {
        maintenanceCoordinator.reclusterSelectedRecording()
    }

    func restoreSegmentOriginalText(segmentID: UUID) {
        maintenanceCoordinator.restoreSegmentOriginalText(segmentID: segmentID)
    }

    func restoreAllOriginalSegmentText() {
        maintenanceCoordinator.restoreAllOriginalSegmentText()
    }

    func showTranscriptNotice(_ message: String) {
        maintenanceCoordinator.showTranscriptNotice(message)
    }

    private static var holdHotKeyActive = false

    func handleMemoHotKeyPressed() {
        if settings.memoHotKeyMode == "hold" {
            guard session.state == .idle, !session.isImportingMedia else { return }
            Self.holdHotKeyActive = true
            session.toggleMemo()
        } else {
            Self.holdHotKeyActive = false
            session.toggleMemo()
        }
    }

    func handleMemoHotKeyReleased() {
        guard settings.memoHotKeyMode == "hold", Self.holdHotKeyActive else { return }
        Self.holdHotKeyActive = false
        if session.currentKind == .memo && (session.isRecording || session.isPaused) {
            session.stop()
        }
    }

    func locateTranscriptTimestamp(_ seconds: Double) {
        let targetID = TimestampCitationPolicy.findNearestSegmentID(at: seconds, in: displayedSegments)
        jumpedSegmentID = targetID
        jumpScrollToken += 1
        if session.isActive && session.viewingLiveSession {
            liveAutoScrollPausedByJump = true
        } else if !session.isActive && library.playback.hasAudio {
            library.playback.seek(to: seconds)
        }
    }

    func resumeLiveAutoScroll() {
        liveAutoScrollPausedByJump = false
        jumpedSegmentID = nil
    }

    func clearJumpedSegmentHighlight() {
        jumpedSegmentID = nil
    }

    func handleResonaDeepLink(_ link: ResonaDeepLink) {
        switch link {
        case .seek(let seconds):
            if detailTab != "split" { detailTab = "transcript" }
            locateTranscriptTimestamp(seconds)
        case .recording(let id, let seconds):
            guard library.recordings.contains(where: { $0.id == id }) else { return }
            if session.isActive && session.viewingLiveSession {
                session.viewingLiveSession = false
            }
            library.select(id: id)
            if detailTab != "split" { detailTab = "transcript" }
            if let seconds {
                Task { @MainActor [weak self] in
                    for _ in 0..<25 {
                        guard let self, self.library.selectedRecordingID == id else { return }
                        if !self.library.isLoadingSelection {
                            self.locateTranscriptTimestamp(seconds)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                }
            }
        }
    }

    func audioRetentionStats() -> (recordingCount: Int, reclaimableBytes: Int64) {
        maintenanceCoordinator.audioRetentionStats()
    }

    func audioRetentionStatsAsync() async -> (recordingCount: Int, reclaimableBytes: Int64) {
        await maintenanceCoordinator.audioRetentionStatsAsync()
    }

    @discardableResult
    func cleanExpiredAudioNow() -> (cleanedRecordings: Int, freedBytes: Int64) {
        maintenanceCoordinator.cleanExpiredAudioNow()
    }

    func scheduleStartupRetentionCleanup() {
        maintenanceCoordinator.scheduleStartupRetentionCleanup()
    }

    func snoozeMeetingAlert() {
        detectedMeetingApp = nil
        maintenanceCoordinator.snoozeMeetingAlert()
    }

    func exportBackupArchive() {
        maintenanceCoordinator.exportBackupArchive()
    }

    func importBackupArchive() {
        maintenanceCoordinator.importBackupArchive()
    }

    func exportSanitizedDiagnostics() {
        maintenanceCoordinator.exportSanitizedDiagnostics()
    }
}
