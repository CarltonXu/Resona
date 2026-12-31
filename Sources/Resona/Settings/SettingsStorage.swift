import AppKit
import SwiftUI

/// Dedicated Data & Storage settings page.
struct SettingsStoragePage: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    @State private var pendingTargetURL: URL?
    @State private var showSwitchDialog = false
    @State private var pendingStats: (count: Int, bytes: Int64) = (0, 0)
    @State private var retentionStats: (recordingCount: Int, reclaimableBytes: Int64) = (0, 0)

    private var l: L10n { settings.l10n }

    private var currentPathString: String {
        appState.currentDataDirectoryURL.path
    }

    private var isUsingDefaultPath: Bool {
        appState.currentDataDirectoryURL.standardizedFileURL
            == DataStoragePaths.defaultRootURL.standardizedFileURL
    }

    private var isBusyCapturing: Bool {
        session.isActive || session.isFinalizing || session.isImportingMedia
    }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "storage",
            onScrollConsumed: onScrollConsumed
        ) {
                SettingsPageHeader(
                    icon: "externaldrive.fill",
                    tint: Theme.accent,
                    title: l.t("settings.storage"),
                    subtitle: l.t("storage.pageSubtitle"),
                    statusText: RecordingStore.formatBytes(library.storageBytes),
                    statusColor: Theme.accent
                )

                SettingsCard {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l.t("storage.currentLocation"))
                                .font(Theme.TypeScale.listRowRegular)
                            Text(isUsingDefaultPath
                                 ? l.t("storage.defaultTag")
                                 : l.t("storage.customTag"))
                                .font(Theme.TypeScale.metaCaptionSemibold)
                                .foregroundStyle(isUsingDefaultPath ? .secondary : Theme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    isUsingDefaultPath ? Theme.subtleFill : Theme.accentTint,
                                    in: Capsule()
                                )
                        }
                        .frame(width: 152, alignment: .leading)

                        Text(currentPathString)
                            .font(Theme.TypeScale.toolbarCode)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .leading)
                            .background(
                                Theme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                    }
                    .settingsAnchor("storage.dataPath", highlightID: highlightID)

                    SettingsRowDivider()

                    HStack(spacing: 10) {
                        Button {
                            chooseNewDirectory()
                        } label: {
                            Label(l.t("storage.changeLocation"), systemImage: "folder.badge.gearshape")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isBusyCapturing)
                        .settingsAnchor("storage.changePath", highlightID: highlightID)

                        if !isUsingDefaultPath {
                            Button(l.t("storage.resetDefault")) {
                                requestDirectorySwitch(to: DataStoragePaths.defaultRootURL)
                            }
                            .buttonStyle(SoftButtonStyle())
                            .disabled(isBusyCapturing)
                        }

                        Button {
                            appState.openDataFolder()
                        } label: {
                            Label(l.t("settings.openDataFolder"), systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .settingsAnchor("storage.openDataFolder", highlightID: highlightID)

                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Button {
                            appState.exportBackupArchive()
                        } label: {
                            Label(l.t("storage.backupExport"), systemImage: "archivebox")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isBusyCapturing || appState.isMigratingStorage || appState.isBackupBusy)
                        .settingsAnchor("storage.backupExport", highlightID: highlightID)

                        Button {
                            appState.importBackupArchive()
                        } label: {
                            Label(l.t("storage.backupImport"), systemImage: "tray.and.arrow.down")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isBusyCapturing || appState.isMigratingStorage || appState.isBackupBusy)
                        .settingsAnchor("storage.backupImport", highlightID: highlightID)

                        Spacer()
                    }

                    if appState.isBackupBusy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            if let msg = appState.backupStatusMessage {
                                Text(msg)
                                    .font(Theme.TypeScale.toolbarActionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if let msg = appState.backupStatusMessage {
                        HStack(spacing: 10) {
                            Text(msg)
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(l.t("storage.openMainLibrary")) {
                                appState.pet.openMainWindow()
                            }
                            .buttonStyle(SoftButtonStyle())
                            .controlSize(.small)
                        }
                    }

                    if appState.isMigratingStorage {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(l.t("storage.migrating"))
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(.secondary)
                        }
                    } else if isBusyCapturing {
                        Label(l.t("storage.busyError"), systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.orange)
                    }

                    Text(l.t("storage.scopeNote"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.data"),
                        badge: .local,
                        l: l
                    )
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("storage.audioRetention")) {
                        Picker("", selection: $settings.audioRetentionDays) {
                            Text(l.t("storage.retentionForever")).tag(0)
                            Text(l.t("storage.retention7d")).tag(7)
                            Text(l.t("storage.retention30d")).tag(30)
                            Text(l.t("storage.retention90d")).tag(90)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 170)
                    }
                    .settingsAnchor("storage.audioRetention", highlightID: highlightID)

                    if settings.audioRetentionDays > 0 {
                        let stats = retentionStats
                        SettingsRowDivider()
                        HStack(spacing: 10) {
                            Text(stats.recordingCount > 0
                                 ? l.tf("storage.reclaimableSummary",
                                        stats.recordingCount,
                                        RecordingStore.formatBytes(stats.reclaimableBytes))
                                 : l.t("storage.nothingToClean"))
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if stats.recordingCount > 0 {
                                Button(l.t("storage.cleanAudioNow")) {
                                    _ = appState.cleanExpiredAudioNow()
                                    Task {
                                        retentionStats = await appState.audioRetentionStatsAsync()
                                    }
                                }
                                .buttonStyle(SoftButtonStyle())
                                .controlSize(.small)
                            }
                        }
                    }

                    Text(l.t("storage.retentionHint"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("storage.retentionSection"),
                        badge: .local,
                        l: l
                    )
                }

                SettingsCard {
                    HStack {
                        Text(l.t("storage.recordingsCountLabel"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(library.recordings.count)")
                            .font(Theme.TypeScale.uiControlMono)
                    }

                    SettingsRowDivider()

                    HStack {
                        Text(l.t("settings.storageUsedLabel"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(RecordingStore.formatBytes(library.storageBytes))
                            .font(Theme.TypeScale.uiControlMono)
                    }
                    .settingsAnchor("storage.storageUsed", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyVoiceprint"),
                        status: l.tf("settings.voiceprintCount", voiceprints.profiles.count),
                        badge: .local,
                        l: l
                    ) {
                        navigate("recording", "recording.voiceprintEnabled")
                    }

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacy"),
                        status: l.t("storage.viewPrivacyAudit"),
                        badge: .local,
                        l: l
                    ) {
                        navigate("privacy", nil)
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("storage.summarySection"),
                        badge: .local,
                        l: l
                    )
                }
            }
            .onAppear { library.refresh() }
            .task(id: "\(settings.audioRetentionDays)-\(library.recordings.count)-\(appState.currentDataDirectoryURL.path)") {
                retentionStats = await appState.audioRetentionStatsAsync()
            }
        .confirmationDialog(
            l.t("storage.switchConfirmTitle"),
            isPresented: $showSwitchDialog,
            titleVisibility: .visible
        ) {
            if let target = pendingTargetURL {
                Button(l.t("storage.migrateAndSwitch")) {
                    appState.applyDataDirectoryChange(to: target.path, mode: .migrateAndSwitch)
                    pendingTargetURL = nil
                }
                Button(l.t("storage.switchOnly")) {
                    appState.applyDataDirectoryChange(to: target.path, mode: .switchOnly)
                    pendingTargetURL = nil
                }
            }
            Button(l.t("action.cancel"), role: .cancel) {
                pendingTargetURL = nil
            }
        } message: {
            Text(l.tf(
                "storage.switchConfirmBody",
                pendingStats.count,
                RecordingStore.formatBytes(pendingStats.bytes)
            ))
        }
    }

    private func chooseNewDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = appState.currentDataDirectoryURL
        panel.prompt = l.t("storage.choosePrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        requestDirectorySwitch(to: url)
    }

    private func requestDirectorySwitch(to targetURL: URL) {
        let currentStd = appState.currentDataDirectoryURL.standardizedFileURL
        let targetStd = targetURL.standardizedFileURL
        guard currentStd != targetStd else { return }

        let stats = appState.inspectCurrentDataDirectory()
        if stats.recordingCount == 0 {
            appState.applyDataDirectoryChange(to: targetStd.path, mode: .switchOnly)
        } else {
            pendingStats = (stats.recordingCount, stats.totalBytes)
            pendingTargetURL = targetStd
            showSwitchDialog = true
        }
    }
}
