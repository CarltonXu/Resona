import AppKit
import Foundation
import UniformTypeIdentifiers

/// Cross-domain maintenance, re-transcription, offline speaker cleanup,
/// and audio retention operations separated from `AppState.swift`.
extension AppState {
    func requestRetranscribe(_ recording: Recording) {
        guard !session.isActive, !session.isImportingMedia else {
            lastError = settings.l10n.t("retranscribe.busy")
            return
        }
        let dir = store.directory(for: recording)
        let hasAudio = Track.allCases.contains {
            RecordingStore.audioFileURL(for: $0, in: dir) != nil
        }
        guard hasAudio else {
            lastError = settings.l10n.t("playback.noAudio")
            return
        }
        retranscribeTargetRecording = recording
    }

    func confirmRetranscribe(_ recording: Recording, overrides: ASRRunOverrides) {
        retranscribeTargetRecording = nil
        session.retranscribeRecording(recording, overrides: overrides)
    }

    /// Re-run voiceprint matching & same-track cluster merging on the selected recording.
    @discardableResult
    func reclusterSelectedRecording() -> Int {
        guard let rec = library.selectedRecording else { return 0 }
        let dir = store.directory(for: rec)
        let embeddings = voiceprints.loadRecordingEmbeddings(in: dir)

        var updatedSegments = library.selectedSegments
        guard !updatedSegments.isEmpty else {
            showSpeakerNotice(settings.l10n.t("speaker.reclusterNone"))
            return 0
        }
        let changed = VoiceprintTagPlanner.reclusterRecording(
            segments: &updatedSegments,
            embeddingsBySegmentID: embeddings,
            profiles: voiceprints.profiles,
            isChinese: settings.l10n.isChinese
        )
        guard changed > 0 else {
            showSpeakerNotice(settings.l10n.t("speaker.reclusterNone"))
            return 0
        }
        library.updateSelectedSegments(for: rec.id) { $0 = updatedSegments }
        library.reloadSelectedEmbeddings()
        try? store.saveSegmentsOnly(updatedSegments, in: dir)
        library.upsertRecord(rec, segments: updatedSegments)
        showSpeakerNotice(settings.l10n.tf("speaker.reclusterDone", changed))
        return changed
    }

    func restoreSegmentOriginalText(segmentID: UUID) {
        if session.isActive && session.viewingLiveSession {
            guard let seg = session.segments.first(where: { $0.id == segmentID }),
                  !seg.rawText.isEmpty, seg.rawText != seg.text else { return }
            session.updateSegmentText(id: segmentID, text: seg.rawText)
            if let recID = session.currentRecording?.id {
                markTranscriptMutated(recordingID: recID, directory: session.currentDirectory)
            }
        } else if let rec = library.selectedRecording {
            var changed = false
            library.updateSelectedSegments(for: rec.id) { selected in
                guard let idx = selected.firstIndex(where: { $0.id == segmentID }),
                      !selected[idx].rawText.isEmpty,
                      selected[idx].rawText != selected[idx].text else { return }
                selected[idx].text = selected[idx].rawText
                changed = true
            }
            if changed {
                let dir = store.directory(for: rec)
                try? store.save(recording: rec, segments: library.selectedSegments, in: dir)
                library.upsertRecord(rec, segments: library.selectedSegments)
                markTranscriptMutated(recordingID: rec.id, directory: dir)
            }
        }
    }

    func restoreAllOriginalSegmentText() {
        guard let rec = library.selectedRecording else { return }
        var restored = 0
        library.updateSelectedSegments(for: rec.id) { selected in
            for idx in selected.indices {
                let raw = selected[idx].rawText
                if !raw.isEmpty && raw != selected[idx].text {
                    selected[idx].text = raw
                    restored += 1
                }
            }
        }
        guard restored > 0 else { return }
        let dir = store.directory(for: rec)
        try? store.save(recording: rec, segments: library.selectedSegments, in: dir)
        library.upsertRecord(rec, segments: library.selectedSegments)
        markTranscriptMutated(recordingID: rec.id, directory: dir)
        showTranscriptNotice(settings.l10n.tf("transcript.restoredOriginal", restored))
    }

    func showTranscriptNotice(_ message: String) {
        showSpeakerNotice(message)
    }

    private func showSpeakerNotice(_ message: String) {
        speakerActionNotice = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard self?.speakerActionNotice == message else { return }
            self?.speakerActionNotice = nil
        }
    }

    // MARK: - Memo Hotkey (Toggle vs Push-to-Talk) & Auto-Paste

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

    func handleMemoAutoPasteIfNeeded(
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
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(output, forType: .string)

            let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let isOwnApp = frontBundle == Bundle.main.bundleIdentifier
            if !isOwnApp && AXIsProcessTrusted() {
                try? await Task.sleep(for: .milliseconds(80))
                Self.postPasteKeystroke()
            }
        }
    }

    private static func postPasteKeystroke() {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        else { return }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    // MARK: - Timestamp & Cross-Recording Deep Links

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
            // Preserve Split view ("split") so right-hand minutes stay open while
            // the left transcript column scrolls to and highlights the cited line.
            if detailTab != "split" {
                detailTab = "transcript"
            }
            locateTranscriptTimestamp(seconds)
        case .recording(let id, let seconds):
            guard library.recordings.contains(where: { $0.id == id }) else { return }
            if session.isActive && session.viewingLiveSession {
                session.viewingLiveSession = false
            }
            library.select(id: id)
            if detailTab != "split" {
                detailTab = "transcript"
            }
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

    // MARK: - Audio Retention Cleanup

    func audioRetentionStats() -> (recordingCount: Int, reclaimableBytes: Int64) {
        store.audioCleanupStats(retentionDays: settings.audioRetentionDays)
    }

    func audioRetentionStatsAsync() async -> (recordingCount: Int, reclaimableBytes: Int64) {
        let days = settings.audioRetentionDays
        guard days > 0 else { return (0, 0) }
        let store = self.store
        return await Task.detached(priority: .utility) {
            store.audioCleanupStats(retentionDays: days)
        }.value
    }

    @discardableResult
    func cleanExpiredAudioNow() -> (cleanedRecordings: Int, freedBytes: Int64) {
        let result = store.cleanExpiredAudio(retentionDays: settings.audioRetentionDays)
        if result.cleanedRecordings > 0 {
            library.invalidateAfterAudioCleanup()
        }
        return result
    }

    func scheduleStartupRetentionCleanup() {
        guard settings.audioRetentionDays > 0 else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.settings.audioRetentionDays > 0,
                  !self.session.isActive, !self.session.isImportingMedia else { return }
            _ = self.cleanExpiredAudioNow()
        }
    }

    func snoozeMeetingAlert() {
        detectedMeetingApp = nil
        meetingMonitor.snooze()
    }

    // MARK: - Portable .resona Backup & Sanitized Diagnostics

    func exportBackupArchive() {
        guard !session.isActive, !session.isFinalizing, !session.isImportingMedia,
              !isMigratingStorage, !isBackupBusy else {
            lastError = settings.l10n.t("storage.busyError")
            return
        }
        let entries = DataStoragePaths.presentBackupEntries(in: currentDataDirectoryURL)
        guard !entries.isEmpty else {
            backupStatusMessage = settings.l10n.t("storage.backupEmpty")
            return
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Resona-Backup-\(fmt.string(from: Date())).resona"
        panel.allowedContentTypes = [UTType(filenameExtension: "resona") ?? .zip, .zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        let rootURL = currentDataDirectoryURL
        isBackupBusy = true
        backupStatusMessage = settings.l10n.t("storage.backupExporting")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    let tempZip = fm.temporaryDirectory
                        .appendingPathComponent("resona-backup-\(UUID().uuidString).zip")
                    defer { try? fm.removeItem(at: tempZip) }

                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                    proc.currentDirectoryURL = rootURL
                    proc.arguments = ["-r", "-y", "-q", tempZip.path] + entries
                    let errPipe = Pipe()
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = errPipe
                    try proc.run()
                    proc.waitUntilExit()
                    guard proc.terminationStatus == 0 else {
                        let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        throw NSError(domain: "ResonaBackup", code: Int(proc.terminationStatus), userInfo: [
                            NSLocalizedDescriptionKey: msg.isEmpty ? "zip exit \(proc.terminationStatus)" : msg
                        ])
                    }
                    if fm.fileExists(atPath: destURL.path) {
                        try fm.removeItem(at: destURL)
                    }
                    try fm.copyItem(at: tempZip, to: destURL)
                }.value
                self.backupStatusMessage = self.settings.l10n.tf("storage.backupExportDone", destURL.lastPathComponent)
            } catch {
                self.backupStatusMessage = self.settings.l10n.tf("storage.backupFailed", error.localizedDescription)
            }
            self.isBackupBusy = false
        }
    }

    func importBackupArchive() {
        guard !session.isActive, !session.isFinalizing, !session.isImportingMedia,
              !isMigratingStorage, !isBackupBusy else {
            lastError = settings.l10n.t("storage.busyError")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "resona") ?? .zip, .zip]
        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let targetRoot = currentDataDirectoryURL
        isBackupBusy = true
        backupStatusMessage = settings.l10n.t("storage.backupImporting")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let importedCount = try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    let stagingDir = fm.temporaryDirectory
                        .appendingPathComponent("resona-restore-\(UUID().uuidString)", isDirectory: true)
                    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                    defer { try? fm.removeItem(at: stagingDir) }

                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                    proc.arguments = ["-q", "-o", archiveURL.path, "-d", stagingDir.path]
                    let errPipe = Pipe()
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = errPipe
                    try proc.run()
                    proc.waitUntilExit()
                    guard proc.terminationStatus == 0 else {
                        let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        throw NSError(domain: "ResonaBackup", code: Int(proc.terminationStatus), userInfo: [
                            NSLocalizedDescriptionKey: msg.isEmpty ? "unzip exit \(proc.terminationStatus)" : msg
                        ])
                    }
                    guard let backupRoot = DataStoragePaths.resolveUnpackedBackupRoot(in: stagingDir) else {
                        throw NSError(domain: "ResonaBackup", code: -1, userInfo: [
                            NSLocalizedDescriptionKey: "Invalid backup archive structure"
                        ])
                    }
                    return try DataStoragePaths.mergeBackupData(from: backupRoot, to: targetRoot)
                }.value

                self.voiceprints.reload(fromBaseDirectory: targetRoot)
                self.library.refresh()
                self.intelligence.reloadForStorageSwitch(
                    currentPetChatContextKey: OctopusPetController.chatContextKey(appState: self))
                NotificationCenter.default.post(name: .resonaGlossaryDidChange, object: nil)
                self.backupStatusMessage = self.settings.l10n.tf("storage.backupImportDone", importedCount)
            } catch {
                self.backupStatusMessage = self.settings.l10n.tf("storage.backupFailed", error.localizedDescription)
            }
            self.isBackupBusy = false
        }
    }

    func exportSanitizedDiagnostics() {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Resona-Diagnostics-\(fmt.string(from: Date())).txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        #if arch(arm64)
        let archName = "arm64"
        #elseif arch(x86_64)
        let archName = "x86_64"
        #else
        let archName = "unknown"
        #endif
        let inputDevices = AudioDeviceCatalog.inputDevices().map {
            "\($0.name) [\($0.transport)]\( $0.isDefault ? " *" : "" )"
        }
        let logLines = setup.setupLog
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let snapshot = DiagnosticsReportBuilder.Snapshot(
            appVersion: UpdateService.currentVersion,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: archName,
            dataDirectoryPath: currentDataDirectoryURL.path,
            asrEngineMode: settings.asrEngineMode,
            asrModelFamily: settings.asrModelFamily,
            engineReady: setup.engineReady,
            whisperReady: setup.isWhisperInstalled,
            pythonFallbackAvailable: !settings.pythonPath.isEmpty && FileManager.default.fileExists(atPath: settings.pythonPath),
            hasMicrophone: setup.hasMicrophoneDevice,
            micDevices: inputDevices,
            recordingCount: library.recordings.count,
            storageFormatted: RecordingStore.formatBytes(library.storageBytes),
            saveAudioFiles: settings.saveAudioFiles,
            autoStopWhenMeetingEnds: settings.autoStopWhenMeetingEnds,
            proactiveScoutEnabled: settings.proactiveScoutEnabled,
            screenTextToLLMEnabled: settings.screenTextToLLMEnabled,
            ttsProvider: settings.ttsProvider,
            skillCount: intelligence.agentHub.skillService.skills.count,
            mcpCount: intelligence.agentHub.mcpService.servers.count,
            recentSetupLogs: logLines
        )
        let report = DiagnosticsReportBuilder.format(
            snapshot,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path
        )
        do {
            try report.write(to: destURL, atomically: true, encoding: .utf8)
            diagnosticsExportNotice = settings.l10n.tf("general.diagnosticsSaved", destURL.lastPathComponent)
        } catch {
            diagnosticsExportNotice = settings.l10n.tf("storage.backupFailed", error.localizedDescription)
        }
    }
}
