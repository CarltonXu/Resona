import SwiftUI

/// General page: interface, reading, maintenance, updates, and About.
struct SettingsGeneralPage: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "general",
            onScrollConsumed: onScrollConsumed
        ) {
                SettingsPageHeader(
                    icon: "gearshape.fill",
                    tint: Theme.accent,
                    title: l.t("settings.general"),
                    subtitle: l.t("general.pageSubtitle"),
                    statusText: "v\(UpdateService.currentVersion)",
                    statusColor: Theme.accent
                )

                SettingsCard {
                    SettingsControlRow(title: l.t("settings.language")) {
                        Picker("", selection: $settings.languageMode) {
                            Text(l.t("settings.languageSystem")).tag("system")
                            Text("中文").tag("zh")
                            Text("English").tag("en")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 180, alignment: .trailing)
                    }
                    .settingsAnchor("general.language", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.appearance")) {
                        Picker("", selection: $settings.appearanceMode) {
                            Text(l.t("settings.appearanceSystem")).tag("system")
                            Text(l.t("settings.appearanceLight")).tag("light")
                            Text(l.t("settings.appearanceDark")).tag("dark")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }
                    .settingsAnchor("general.appearance", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.interfaceSection"),
                        badge: .local, l: l)
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("settings.autoScroll")) {
                        Toggle("", isOn: $settings.autoScroll)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("general.autoScroll", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.reading"),
                        badge: .local, l: l)
                }

                SettingsCard {
                    SettingsStatusJumpRow(
                        title: l.t("settings.storage"),
                        status: appState.currentDataDirectoryURL.lastPathComponent,
                        badge: .local,
                        l: l
                    ) {
                        navigate("storage", "storage.dataPath")
                    }

                    SettingsRowDivider()

                    HStack {
                        Button(l.t("settings.rerunOnboarding")) {
                            setup.rerunOnboarding()
                        }
                        .buttonStyle(SoftButtonStyle())
                        Spacer()
                    }
                    .settingsAnchor("general.rerunOnboarding", highlightID: highlightID)

                    SettingsRowDivider()

                    HStack(spacing: 10) {
                        Button {
                            appState.exportSanitizedDiagnostics()
                        } label: {
                            Label(l.t("general.exportDiagnostics"), systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .settingsAnchor("general.exportDiagnostics", highlightID: highlightID)

                        if let msg = appState.diagnosticsExportNotice {
                            Text(msg)
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.maintenance"),
                        badge: .local, l: l)
                }

                SettingsCard {
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Theme.accentGradient)
                                .frame(width: 76, height: 76)
                                .shadow(color: Theme.accent.opacity(0.32), radius: 12, y: 4)
                            ResonanceWave(level: 0.6, active: false, color: .white)
                                .frame(width: 52, height: 28)
                        }
                        Text("Resona").font(Theme.TypeScale.heroTitle)
                        Text(l.tf("settings.version", UpdateService.currentVersion))
                            .font(Theme.TypeScale.uiControlMono)
                            .foregroundStyle(.secondary)
                        Text(l.t("settings.aboutBody"))
                            .font(Theme.TypeScale.uiControl)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 460)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .settingsAnchor("general.version", highlightID: highlightID)

                    SettingsRowDivider()

                    HStack {
                        Label(l.t("update.section"),
                              systemImage: "arrow.triangle.2.circlepath.circle")
                            .font(Theme.TypeScale.sectionTitle)
                        Spacer()
                        updateStatusBadge
                    }

                    SettingsControlRow(title: l.t("update.autoCheck")) {
                        Toggle("", isOn: $settings.autoCheckUpdates)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("general.autoCheckUpdates", highlightID: highlightID)

                    HStack(spacing: 10) {
                        Button {
                            appState.checkForUpdates(manual: true)
                        } label: {
                            HStack(spacing: 6) {
                                if case .checking = updater.state {
                                    ProgressView().controlSize(.small)
                                }
                                Text(l.t("update.checkNow"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled({
                            if case .checking = updater.state { return true }
                            return false
                        }())
                        .settingsAnchor("general.checkNow", highlightID: highlightID)

                        if updater.availableRelease != nil {
                            Button(l.t("update.downloadAndUpdate")) {
                                appState.showUpdateSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .settingsAnchor("general.downloadUpdate", highlightID: highlightID)
                        }
                        Spacer()
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.versionSection"),
                        badge: .network, l: l,
                        anchorID: "section.general.version",
                        highlightID: highlightID,
                        fallbackHighlightIDs: ["general.downloadUpdate"])
                }

                SettingsCard {
                    aboutLinkRow(title: l.t("about.repository"),
                                 value: UpdateService.repoSlug,
                                 url: UpdateService.repoURL,
                                 anchorID: "general.repoLink")
                    SettingsRowDivider()
                    aboutLinkRow(title: l.t("about.releases"),
                                 value: "GitHub Releases",
                                 url: UpdateService.releasesPageURL,
                                 anchorID: "general.releasesLink")
                    SettingsRowDivider()
                    aboutLinkRow(title: l.t("about.issues"),
                                 value: "GitHub Issues",
                                 url: UpdateService.issuesURL,
                                 anchorID: "general.issuesLink")
                    SettingsRowDivider()
                    HStack {
                        Text(l.t("about.license"))
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("MIT License")
                            .font(Theme.TypeScale.uiControlMono)
                            .foregroundStyle(.primary)
                    }
                    .settingsAnchor("general.license", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("about.openSource"),
                        badge: .network, l: l)
                }
            }
        }

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            Text(l.t("update.checking"))
                .font(Theme.TypeScale.toolbarActionRegular).foregroundStyle(.secondary)
        case .upToDate:
            Label(l.t("update.upToDate"), systemImage: "checkmark.circle.fill")
                .font(Theme.TypeScale.toolbarAction)
                .foregroundStyle(.green)
        case .available(let info):
            Text(l.tf("update.badge", info.tagName))
                .font(Theme.TypeScale.toolbarActionSemibold)
                .foregroundStyle(Theme.accent)
        case .downloading(_, let progress, _, _):
            Text("\(Int(progress * 100))%")
                .font(Theme.TypeScale.toolbarActionMono)
                .foregroundStyle(Theme.accent)
        case .downloaded:
            Text(l.t("update.downloaded"))
                .font(Theme.TypeScale.toolbarAction)
                .foregroundStyle(.green)
        case .preparing:
            Text(l.t("update.preparing"))
                .font(Theme.TypeScale.toolbarActionRegular).foregroundStyle(.secondary)
        case .readyToRestart:
            Text(l.t("update.restartNow"))
                .font(Theme.TypeScale.toolbarActionSemibold)
                .foregroundStyle(.green)
        case .installing:
            Text(l.t("update.installing"))
                .font(Theme.TypeScale.toolbarActionRegular).foregroundStyle(.secondary)
        case .failed(let failure):
            Text(updateFailureText(failure, l))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private func aboutLinkRow(title: String, value: String,
                              url: URL, anchorID: String) -> some View {
        HStack {
            Text(title)
                .font(Theme.TypeScale.uiControl)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                        .font(Theme.TypeScale.uiControlMedium)
                    Image(systemName: "arrow.up.right.square")
                        .font(Theme.TypeScale.toolbarActionRegular)
                }
                .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
        .settingsAnchor(anchorID, highlightID: highlightID)
    }
}
