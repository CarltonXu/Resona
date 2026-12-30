import AppKit
import AVFoundation
import Foundation
import UniformTypeIdentifiers

@MainActor
final class MaintenanceCoordinator {
    private let settings: AppSettings
    private let setup: SetupStore
    private let store: RecordingStore
    private let voiceprints: VoiceprintStore
    private let library: LibraryStore
    private let intelligence: IntelligenceStore
    private let session: SessionStore
    private let updater: UpdateService
    private let meetingMonitor: MeetingAlertMonitor
    private let notifications: NotificationService

    private var updateCheckTask: Task<Void, Never>?
    private var lastUpdateCheckAt: Date = .distantPast
    private(set) var isRecovering = false

    private var setLastError: ((String?) -> Void)?
    private var setShowUpdateSheet: ((Bool) -> Void)?
    private var setRetranscribeTarget: ((Recording?) -> Void)?
    private var setSpeakerActionNotice: ((String?) -> Void)?
    private var currentSpeakerActionNotice: (() -> String?)?
    private var setRecoveredSessionsNotice: (((count: Int, latestTitle: String, latestID: String?)?) -> Void)?
    private var isMigratingStorage: (() -> Bool)?
    private var setIsMigratingStorage: ((Bool) -> Void)?
    private var isBackupBusy: (() -> Bool)?
    private var setIsBackupBusy: ((Bool) -> Void)?
    private var setBackupStatusMessage: ((String?) -> Void)?
    private var setDiagnosticsExportNotice: ((String?) -> Void)?
    private var currentPetChatContextKey: (() -> String)?
    private var onTranscriptMutated: ((String, URL?) -> Void)?
    private var onStorageWillChange: (() -> Void)?

    init(
        settings: AppSettings,
        setup: SetupStore,
        store: RecordingStore,
        voiceprints: VoiceprintStore,
        library: LibraryStore,
        intelligence: IntelligenceStore,
        session: SessionStore,
        updater: UpdateService,
        meetingMonitor: MeetingAlertMonitor,
        notifications: NotificationService
    ) {
        self.settings = settings
        self.setup = setup
        self.store = store
        self.voiceprints = voiceprints
        self.library = library
        self.intelligence = intelligence
        self.session = session
        self.updater = updater
        self.meetingMonitor = meetingMonitor
        self.notifications = notifications
    }

    func installStateBindings(
        setLastError: @escaping (String?) -> Void,
        setShowUpdateSheet: @escaping (Bool) -> Void,
        setRetranscribeTarget: @escaping (Recording?) -> Void,
        setSpeakerActionNotice: @escaping (String?) -> Void,
        currentSpeakerActionNotice: @escaping () -> String?,
        setRecoveredSessionsNotice: @escaping ((count: Int, latestTitle: String, latestID: String?)?) -> Void,
        isMigratingStorage: @escaping () -> Bool,
        setIsMigratingStorage: @escaping (Bool) -> Void,
        isBackupBusy: @escaping () -> Bool,
        setIsBackupBusy: @escaping (Bool) -> Void,
        setBackupStatusMessage: @escaping (String?) -> Void,
        setDiagnosticsExportNotice: @escaping (String?) -> Void,
        currentPetChatContextKey: @escaping () -> String,
        onTranscriptMutated: @escaping (String, URL?) -> Void,
        onStorageWillChange: @escaping () -> Void
    ) {
        self.setLastError = setLastError
        self.setShowUpdateSheet = setShowUpdateSheet
        self.setRetranscribeTarget = setRetranscribeTarget
        self.setSpeakerActionNotice = setSpeakerActionNotice
        self.currentSpeakerActionNotice = currentSpeakerActionNotice
        self.setRecoveredSessionsNotice = setRecoveredSessionsNotice
        self.isMigratingStorage = isMigratingStorage
        self.setIsMigratingStorage = setIsMigratingStorage
        self.isBackupBusy = isBackupBusy
        self.setIsBackupBusy = setIsBackupBusy
        self.setBackupStatusMessage = setBackupStatusMessage
        self.setDiagnosticsExportNotice = setDiagnosticsExportNotice
        self.currentPetChatContextKey = currentPetChatContextKey
        self.onTranscriptMutated = onTranscriptMutated
        self.onStorageWillChange = onStorageWillChange
    }

    func startRecoveryCheck() {
        guard !isRecovering else { return }
        isRecovering = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRecovering = false }
            let store = self.store
            await Task.detached(priority: .utility) {
                store.pruneEmptyInterruptedRecordings()
            }.value
            let recoveredTitles = await self.session.recoverInterruptedRecordingsIfNeeded()
            guard !recoveredTitles.isEmpty else { return }

            let latestTitle = recoveredTitles[0]
            let latestID = await Task.detached(priority: .utility) {
                store.list().first(where: { $0.title == latestTitle })?.id
            }.value
            self.library.refresh()
            self.setRecoveredSessionsNotice?((recoveredTitles.count, latestTitle, latestID))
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

    func startAutomaticUpdateChecks() {
        guard settings.hasCompletedOnboarding, settings.autoCheckUpdates else { return }
        updateCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            while !Task.isCancelled {
                guard let self else { break }
                self.maybeAutoCheckUpdates(forceIntervalBypass: self.lastUpdateCheckAt == .distantPast)
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    func maybeAutoCheckUpdates(forceIntervalBypass: Bool = false) {
        guard settings.hasCompletedOnboarding,
              settings.autoCheckUpdates,
              !setup.showOnboarding
        else { return }
        if !forceIntervalBypass && Date().timeIntervalSince(lastUpdateCheckAt) < 900 { return }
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let release = await self.updater.checkForUpdates(
                manual: manual,
                skippedVersion: manual ? "" : self.settings.skippedUpdateVersion
            ) {
                if manual || !self.session.isActive {
                    self.setShowUpdateSheet?(true)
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
        setShowUpdateSheet?(false)
    }

    func requestRetranscribe(_ recording: Recording) {
        guard !session.isActive, !session.isImportingMedia else {
            setLastError?(settings.l10n.t("retranscribe.busy"))
            return
        }
        let directory = store.directory(for: recording)
        let hasAudio = Track.allCases.contains {
            RecordingStore.audioFileURL(for: $0, in: directory) != nil
        }
        guard hasAudio else {
            setLastError?(settings.l10n.t("playback.noAudio"))
            return
        }
        setRetranscribeTarget?(recording)
    }

    func confirmRetranscribe(_ recording: Recording, overrides: ASRRunOverrides) {
        setRetranscribeTarget?(nil)
        session.retranscribeRecording(recording, overrides: overrides)
    }

    @discardableResult
    func reclusterSelectedRecording() -> Int {
        guard !library.isLoadingSelection else { return 0 }
        guard let recording = library.selectedRecording else { return 0 }
        let directory = store.directory(for: recording)
        let embeddings = voiceprints.loadRecordingEmbeddings(in: directory)
        var updatedSegments = library.selectedSegments
        let lockedSegments = Dictionary(
            uniqueKeysWithValues: updatedSegments.filter(\.speakerLocked).map { ($0.id, $0) }
        )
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
        for index in updatedSegments.indices {
            if let locked = lockedSegments[updatedSegments[index].id] {
                updatedSegments[index] = locked
            }
        }
        guard changed > 0 else {
            showSpeakerNotice(settings.l10n.t("speaker.reclusterNone"))
            return 0
        }
        do {
            try store.saveSegmentsOnly(updatedSegments, in: directory)
        } catch {
            setLastError?(settings.l10n.isChinese
                ? "历史标注保存失败：\(error.localizedDescription)"
                : "Failed to save historical speaker labels: \(error.localizedDescription)")
            return 0
        }
        library.updateSelectedSegments(for: recording.id) { $0 = updatedSegments }
        library.reloadSelectedEmbeddings()
        library.upsertRecord(recording, segments: updatedSegments)
        showSpeakerNotice(settings.l10n.tf("speaker.reclusterDone", changed))
        return changed
    }

    func restoreSegmentOriginalText(segmentID: UUID) {
        if session.isActive && session.viewingLiveSession {
            guard let segment = session.segments.first(where: { $0.id == segmentID }),
                  !segment.rawText.isEmpty, segment.rawText != segment.text else { return }
            session.updateSegmentText(id: segmentID, text: segment.rawText)
            if let recordingID = session.currentRecording?.id {
                onTranscriptMutated?(recordingID, session.currentDirectory)
            }
        } else if let recording = library.selectedRecording {
            var changed = false
            library.updateSelectedSegments(for: recording.id) { selected in
                guard let index = selected.firstIndex(where: { $0.id == segmentID }),
                      !selected[index].rawText.isEmpty,
                      selected[index].rawText != selected[index].text else { return }
                selected[index].text = selected[index].rawText
                changed = true
            }
            if changed {
                let directory = store.directory(for: recording)
                try? store.save(recording: recording, segments: library.selectedSegments, in: directory)
                library.upsertRecord(recording, segments: library.selectedSegments)
                onTranscriptMutated?(recording.id, directory)
            }
        }
    }

    func restoreAllOriginalSegmentText() {
        guard let recording = library.selectedRecording else { return }
        var restored = 0
        library.updateSelectedSegments(for: recording.id) { selected in
            for index in selected.indices {
                let raw = selected[index].rawText
                if !raw.isEmpty && raw != selected[index].text {
                    selected[index].text = raw
                    restored += 1
                }
            }
        }
        guard restored > 0 else { return }
        let directory = store.directory(for: recording)
        try? store.save(recording: recording, segments: library.selectedSegments, in: directory)
        library.upsertRecord(recording, segments: library.selectedSegments)
        onTranscriptMutated?(recording.id, directory)
        showTranscriptNotice(settings.l10n.tf("transcript.restoredOriginal", restored))
    }

    func showTranscriptNotice(_ message: String) {
        showSpeakerNotice(message)
    }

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
        if result.cleanedRecordings > 0 { library.invalidateAfterAudioCleanup() }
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
        meetingMonitor.snooze()
    }

    func exportBackupArchive() {
        guard !session.isActive, !session.isFinalizing, !session.isImportingMedia,
              !(isMigratingStorage?() ?? false), !(isBackupBusy?() ?? false) else {
            setLastError?(settings.l10n.t("storage.busyError"))
            return
        }
        let entries = DataStoragePaths.presentBackupEntries(in: currentDataDirectoryURL)
        guard !entries.isEmpty else {
            setBackupStatusMessage?(settings.l10n.t("storage.backupEmpty"))
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Resona-Backup-\(formatter.string(from: Date())).resona"
        panel.allowedContentTypes = [UTType(filenameExtension: "resona") ?? .zip, .zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        let rootURL = currentDataDirectoryURL
        setIsBackupBusy?(true)
        setBackupStatusMessage?(settings.l10n.t("storage.backupExporting"))
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let fileManager = FileManager.default
                    let temporaryZip = fileManager.temporaryDirectory
                        .appendingPathComponent("resona-backup-\(UUID().uuidString).zip")
                    defer { try? fileManager.removeItem(at: temporaryZip) }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                    process.currentDirectoryURL = rootURL
                    process.arguments = ["-r", "-y", "-q", temporaryZip.path] + entries
                    let errorPipe = Pipe()
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = errorPipe
                    try process.run()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        let message = String(
                            data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8
                        ) ?? ""
                        throw NSError(domain: "ResonaBackup", code: Int(process.terminationStatus), userInfo: [
                            NSLocalizedDescriptionKey: message.isEmpty
                                ? "zip exit \(process.terminationStatus)" : message
                        ])
                    }
                    if fileManager.fileExists(atPath: destinationURL.path) {
                        try fileManager.removeItem(at: destinationURL)
                    }
                    try fileManager.copyItem(at: temporaryZip, to: destinationURL)
                }.value
                self.setBackupStatusMessage?(
                    self.settings.l10n.tf("storage.backupExportDone", destinationURL.lastPathComponent))
            } catch {
                self.setBackupStatusMessage?(
                    self.settings.l10n.tf("storage.backupFailed", error.localizedDescription))
            }
            self.setIsBackupBusy?(false)
        }
    }

    func importBackupArchive() {
        guard !isRecovering, !SessionPolicy.isSessionBusy(state: session.state, isImportingMedia: session.isImportingMedia),
              !intelligence.state(for: .digest).isRunning,
              !(isMigratingStorage?() ?? false), !(isBackupBusy?() ?? false) else {
            setLastError?(settings.l10n.t("storage.busyError"))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "resona") ?? .zip, .zip]
        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let targetRoot = currentDataDirectoryURL
        setIsBackupBusy?(true)
        onStorageWillChange?()
        setBackupStatusMessage?(settings.l10n.t("storage.backupImporting"))
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let importedCount = try await Task.detached(priority: .userInitiated) {
                    let fileManager = FileManager.default
                    let stagingDirectory = fileManager.temporaryDirectory
                        .appendingPathComponent("resona-restore-\(UUID().uuidString)", isDirectory: true)
                    try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                    defer { try? fileManager.removeItem(at: stagingDirectory) }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                    process.arguments = ["-q", "-o", archiveURL.path, "-d", stagingDirectory.path]
                    let errorPipe = Pipe()
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = errorPipe
                    try process.run()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        let message = String(
                            data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8
                        ) ?? ""
                        throw NSError(domain: "ResonaBackup", code: Int(process.terminationStatus), userInfo: [
                            NSLocalizedDescriptionKey: message.isEmpty
                                ? "unzip exit \(process.terminationStatus)" : message
                        ])
                    }
                    guard let backupRoot = DataStoragePaths.resolveUnpackedBackupRoot(in: stagingDirectory) else {
                        throw NSError(domain: "ResonaBackup", code: -1, userInfo: [
                            NSLocalizedDescriptionKey: "Invalid backup archive structure"
                        ])
                    }
                    return try DataStoragePaths.mergeBackupData(from: backupRoot, to: targetRoot)
                }.value

                self.onStorageWillChange?()
                self.voiceprints.reload(fromBaseDirectory: targetRoot)
                self.library.refresh()
                self.intelligence.reloadForStorageSwitch(
                    currentPetChatContextKey: self.currentPetChatContextKey?() ?? "")
                NotificationCenter.default.post(name: .resonaGlossaryDidChange, object: nil)
                self.setBackupStatusMessage?(
                    self.settings.l10n.tf("storage.backupImportDone", importedCount))
            } catch {
                self.setBackupStatusMessage?(
                    self.settings.l10n.tf("storage.backupFailed", error.localizedDescription))
            }
            self.setIsBackupBusy?(false)
        }
    }

    func exportSanitizedDiagnostics() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Resona-Diagnostics-\(formatter.string(from: Date())).txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "unknown"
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
            architecture: architecture,
            dataDirectoryPath: currentDataDirectoryURL.path,
            asrEngineMode: settings.asrEngineMode,
            asrModelFamily: settings.asrModelFamily,
            engineReady: setup.engineReady,
            whisperReady: setup.isWhisperInstalled,
            pythonFallbackAvailable: !settings.pythonPath.isEmpty
                && FileManager.default.fileExists(atPath: settings.pythonPath),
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
            try report.write(to: destinationURL, atomically: true, encoding: .utf8)
            setDiagnosticsExportNotice?(settings.l10n.tf(
                "general.diagnosticsSaved", destinationURL.lastPathComponent))
        } catch {
            setDiagnosticsExportNotice?(settings.l10n.tf(
                "storage.backupFailed", error.localizedDescription))
        }
    }

    var currentDataDirectoryURL: URL {
        DataStoragePaths.resolveRootURL(customPath: settings.dataDirectoryPath)
    }

    func inspectCurrentDataDirectory() -> (recordingCount: Int, totalBytes: Int64) {
        DataStoragePaths.inspectUserContent(at: currentDataDirectoryURL)
    }

    func applyDataDirectoryChange(to rawPath: String, mode: AppState.DataDirectoryChangeMode) {
        guard !isRecovering, !SessionPolicy.isSessionBusy(state: session.state, isImportingMedia: session.isImportingMedia),
              !intelligence.state(for: .digest).isRunning,
              !(isMigratingStorage?() ?? false), !(isBackupBusy?() ?? false) else {
            setLastError?(settings.l10n.t("storage.busyError"))
            return
        }
        let sourceRoot = currentDataDirectoryURL
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetRoot = DataStoragePaths.resolveRootURL(customPath: trimmed)
        guard sourceRoot.standardizedFileURL != targetRoot.standardizedFileURL else {
            settings.dataDirectoryPath = trimmed
            return
        }

        setIsMigratingStorage?(true)
        onStorageWillChange?()
        setLastError?(nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    if mode == .migrateAndSwitch {
                        _ = try DataStoragePaths.migrateUserData(from: sourceRoot, to: targetRoot)
                    } else {
                        try FileManager.default.createDirectory(
                            at: targetRoot, withIntermediateDirectories: true)
                    }
                }.value
                self.onStorageWillChange?()
                let defaultRoot = DataStoragePaths.defaultRootURL.standardizedFileURL
                self.settings.dataDirectoryPath = targetRoot.standardizedFileURL == defaultRoot
                    ? "" : targetRoot.path
                self.store.updateBaseDirectory(targetRoot)
                self.voiceprints.reload(fromBaseDirectory: targetRoot)
                self.library.resetForDirectorySwitch()
                self.intelligence.reloadForStorageSwitch(
                    currentPetChatContextKey: self.currentPetChatContextKey?() ?? "")
            } catch {
                self.setLastError?("\(error)")
            }
            self.setIsMigratingStorage?(false)
        }
    }

    func openDataFolder() {
        NSWorkspace.shared.open(currentDataDirectoryURL)
    }

    private func showSpeakerNotice(_ message: String) {
        setSpeakerActionNotice?(message)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard self?.currentSpeakerNotice() == message else { return }
            self?.setSpeakerActionNotice?(nil)
        }
    }

    private func currentSpeakerNotice() -> String? {
        currentSpeakerActionNotice?()
    }
}
