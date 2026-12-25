import SwiftUI

/// General page: interface, reading, maintenance, and the old
/// About page folded in at the bottom (version, updates, open
/// source links) — it was ~6 items and did not earn a sidebar
/// slot (design v2, question 8). The memo hot key and pet
/// controls that used to live here moved to Recording and
/// Desktop Pet; library data moved to Privacy & Data.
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
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsPageHeader(
                        icon: "gearshape.fill",
                        tint: Theme.accent,
                        title: l.t("settings.general"),
                        subtitle: l.t("general.pageSubtitle"),
                        statusText: "v\(UpdateService.currentVersion)",
                        statusColor: Theme.accent
                    )
                }
                Section {
                    Picker(l.t("settings.language"),
                           selection: $settings.languageMode) {
                        Text(l.t("settings.languageSystem")).tag("system")
                        Text("中文").tag("zh")
                        Text("English").tag("en")
                    }
                    .settingsAnchor("general.language",
                                    highlightID: highlightID)
                    Picker(l.t("settings.appearance"),
                           selection: $settings.appearanceMode) {
                        Text(l.t("settings.appearanceSystem")).tag("system")
                        Text(l.t("settings.appearanceLight")).tag("light")
                        Text(l.t("settings.appearanceDark")).tag("dark")
                    }
                    .pickerStyle(.segmented)
                    .settingsAnchor("general.appearance",
                                    highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.interfaceSection"),
                        badge: .local, l: l)
                }
                Section {
                    Toggle(l.t("settings.autoScroll"),
                           isOn: $settings.autoScroll)
                        .settingsAnchor("general.autoScroll",
                                        highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.reading"),
                        badge: .local, l: l)
                }
                Section {
                    SettingsStatusJumpRow(
                        title: l.t("settings.storage"),
                        status: appState.currentDataDirectoryURL.lastPathComponent,
                        badge: .local,
                        l: l
                    ) {
                        navigate("storage", "storage.dataPath")
                    }
                    Button(l.t("settings.rerunOnboarding")) {
                        setup.rerunOnboarding()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .settingsAnchor("general.rerunOnboarding",
                                    highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.maintenance"),
                        badge: .local, l: l)
                }
                Section {
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 20,
                                             style: .continuous)
                                .fill(Theme.accentGradient)
                                .frame(width: 76, height: 76)
                                .shadow(color: Theme.accent.opacity(0.32),
                                        radius: 12, y: 4)
                            ResonanceWave(level: 0.6, active: false,
                                          color: .white)
                                .frame(width: 52, height: 28)
                        }
                        Text("Resona").font(.title2.bold())
                        Text(l.tf("settings.version",
                                  UpdateService.currentVersion))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(l.t("settings.aboutBody"))
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .settingsAnchor("general.version",
                                    highlightID: highlightID)
                    HStack {
                        Label(l.t("update.section"),
                              systemImage: "arrow.triangle.2.circlepath.circle")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        updateStatusBadge
                    }
                    Toggle(l.t("update.autoCheck"),
                           isOn: $settings.autoCheckUpdates)
                        .toggleStyle(.switch)
                        .settingsAnchor("general.autoCheckUpdates",
                                        highlightID: highlightID)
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
                            if case .checking = updater.state {
                                return true
                            }
                            return false
                        }())
                        .settingsAnchor("general.checkNow",
                                        highlightID: highlightID)
                        if updater.availableRelease != nil {
                            Button(l.t("update.downloadAndUpdate")) {
                                appState.showUpdateSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .settingsAnchor("general.downloadUpdate",
                                            highlightID: highlightID)
                        }
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.versionSection"),
                        badge: .network, l: l,
                        anchorID: "section.general.version",
                        highlightID: highlightID,
                        fallbackHighlightIDs: ["general.downloadUpdate"])
                }
                Section {
                    aboutLinkRow(title: l.t("about.repository"),
                                 value: UpdateService.repoSlug,
                                 url: UpdateService.repoURL,
                                 anchorID: "general.repoLink")
                    aboutLinkRow(title: l.t("about.releases"),
                                 value: "GitHub Releases",
                                 url: UpdateService.releasesPageURL,
                                 anchorID: "general.releasesLink")
                    aboutLinkRow(title: l.t("about.issues"),
                                 value: "GitHub Issues",
                                 url: UpdateService.issuesURL,
                                 anchorID: "general.issuesLink")
                    HStack {
                        Text(l.t("about.license"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("MIT License")
                            .font(.callout.monospaced())
                            .foregroundStyle(.primary)
                    }
                    .settingsAnchor("general.license",
                                    highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("about.openSource"),
                        badge: .network, l: l)
                }
            }
            .formStyle(.grouped)
            .modifier(SettingsScrollModifier(
                proxy: proxy, request: scrollRequest, page: "general",
                onConsumed: onScrollConsumed))
        }
    }

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            Text(l.t("update.checking"))
                .font(.caption).foregroundStyle(.secondary)
        case .upToDate:
            Label(l.t("update.upToDate"),
                  systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .available(let info):
            Text(l.tf("update.badge", info.tagName))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
        case .downloading(_, let progress, _, _):
            Text("\(Int(progress * 100))%")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.accent)
        case .downloaded:
            Text(l.t("update.downloaded"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .preparing:
            Text(l.t("update.preparing"))
                .font(.caption).foregroundStyle(.secondary)
        case .readyToRestart:
            Text(l.t("update.restartNow"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
        case .installing:
            Text(l.t("update.installing"))
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let failure):
            Text(updateFailureText(failure, l))
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private func aboutLinkRow(title: String, value: String,
                              url: URL,
                              anchorID: String) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                        .font(.callout.weight(.medium))
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption)
                }
                .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
        .settingsAnchor(anchorID, highlightID: highlightID)
    }
}
