import AppKit
import SwiftUI

/// Dedicated Data & Storage settings page: shows current storage location,
/// disk usage, safe directory switching (migrate vs switch-only confirmation),
/// and Finder access.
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
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsPageHeader(
                        icon: "externaldrive.fill",
                        tint: Theme.accent,
                        title: l.t("settings.storage"),
                        subtitle: l.t("storage.pageSubtitle"),
                        statusText: RecordingStore.formatBytes(library.storageBytes),
                        statusColor: Theme.accent
                    )
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(l.t("storage.currentLocation"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(isUsingDefaultPath
                                 ? l.t("storage.defaultTag")
                                 : l.t("storage.customTag"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(isUsingDefaultPath ? .secondary : Theme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    isUsingDefaultPath ? Theme.subtleFill : Theme.accentTint,
                                    in: Capsule()
                                )
                        }
                        Text(currentPathString)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color(nsColor: .textBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                    }
                    .settingsAnchor("storage.dataPath", highlightID: highlightID)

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
                    }

                    if isBusyCapturing {
                        Label(l.t("storage.busyError"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Text(l.t("storage.scopeNote"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.data"),
                        badge: .local,
                        l: l
                    )
                }

                Section {
                    HStack {
                        Text(l.t("storage.recordingsCountLabel"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(library.recordings.count)")
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }
                    HStack {
                        Text(l.t("settings.storageUsedLabel"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(RecordingStore.formatBytes(library.storageBytes))
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }
                    .settingsAnchor("storage.storageUsed", highlightID: highlightID)

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyVoiceprint"),
                        status: l.tf("settings.voiceprintCount", voiceprints.profiles.count),
                        badge: .local,
                        l: l
                    ) {
                        navigate("recording", "recording.voiceprintEnabled")
                    }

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
            .formStyle(.grouped)
            .modifier(SettingsScrollModifier(
                proxy: proxy,
                request: scrollRequest,
                page: "storage",
                onConsumed: onScrollConsumed
            ))
        }
        .onAppear { library.refresh() }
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
