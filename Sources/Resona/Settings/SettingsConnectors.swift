import SwiftUI

/// Connectors page: credential-bearing external sources Scout
/// and AI can search.
struct SettingsConnectorsPage: View {
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    private var customBadge: SettingsPrivacyKind {
        let url = settings.customConnectorURL
            .trimmingCharacters(in: .whitespaces)
        if url.isEmpty { return .conditional }
        return SettingsEndpoint.isLocal(url) ? .local : .network
    }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "connectors",
            onScrollConsumed: onScrollConsumed
        ) {
                SettingsPageHeader(
                    icon: "puzzlepiece.extension.fill",
                    tint: Theme.accent,
                    title: l.t("settings.connectors"),
                    subtitle: l.t("settings.connectorsSubtitle"),
                    statusText: l.tf("settings.externalConnectorSummary",
                                     settings.activeExternalConnectorCount),
                    statusColor: settings.activeExternalConnectorCount > 0 ? .green : .secondary
                )

                SettingsCard {
                    SettingsStatusJumpRow(
                        title: l.t("settings.scoutTitle"),
                        status: settings.proactiveScoutEnabled
                            ? l.t("settings.statusOn")
                            : l.t("settings.statusOff"),
                        badge: .conditional, l: l
                    ) {
                        navigate("ai", "ai.scout")
                    }
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("connectors.historySource")) {
                        Toggle("", isOn: $settings.historySourceEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("connectors.historySource", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.localSourceSection"),
                        badge: .local, l: l)
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("connectors.notionEnable")) {
                        Toggle("", isOn: $settings.notionEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("connectors.notionEnabled", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsSecretField(
                        title: l.t("connectors.notionToken"),
                        text: $settings.notionToken,
                        prompt: "secret_..."
                    )
                    .settingsAnchor("connectors.notionToken", highlightID: highlightID)

                    SettingsRowDivider()

                    HStack(spacing: 10) {
                        Button(l.t("connectors.test")) {
                            intelligence.testConnector(id: "notion")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(settings.notionToken.isEmpty)
                        if let ok = intelligence.connectorTestSuccess,
                           intelligence.connectorTestMessage.contains("Notion") || !ok {
                            Text(intelligence.connectorTestMessage)
                                .font(.caption)
                                .foregroundStyle(ok ? .green : Theme.recordRed)
                        }
                        Spacer()
                    }
                    .settingsAnchor("connectors.notionTest", highlightID: highlightID)

                    Text(l.t("connectors.notionHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("connectors.notionSection"),
                        badge: .network, l: l)
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("connectors.feishuEnable")) {
                        Toggle("", isOn: $settings.feishuEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("connectors.feishuEnabled", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsInputField(
                        title: l.t("connectors.feishuAppID"),
                        text: $settings.feishuAppID,
                        prompt: "cli_...",
                        monospaced: true
                    )
                    .settingsAnchor("connectors.feishuAppID", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsSecretField(
                        title: l.t("connectors.feishuAppSecret"),
                        text: $settings.feishuAppSecret,
                        prompt: "••••••••"
                    )
                    .settingsAnchor("connectors.feishuAppSecret", highlightID: highlightID)

                    SettingsRowDivider()

                    HStack(spacing: 10) {
                        Button(l.t("connectors.test")) {
                            intelligence.testConnector(id: "feishu")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(settings.feishuAppID.isEmpty || settings.feishuAppSecret.isEmpty)
                        if let ok = intelligence.connectorTestSuccess,
                           intelligence.connectorTestMessage.contains("Feishu") || !ok {
                            Text(intelligence.connectorTestMessage)
                                .font(.caption)
                                .foregroundStyle(ok ? .green : Theme.recordRed)
                        }
                        Spacer()
                    }
                    .settingsAnchor("connectors.feishuTest", highlightID: highlightID)

                    Text(l.t("connectors.feishuHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("connectors.feishuSection"),
                        badge: .network, l: l)
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("connectors.customEnable")) {
                        Toggle("", isOn: $settings.customConnectorEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("connectors.customEnabled", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsInputField(
                        title: l.t("connectors.customName"),
                        text: $settings.customConnectorName,
                        prompt: "Wiki Search"
                    )
                    .settingsAnchor("connectors.customName", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsInputField(
                        title: l.t("connectors.customURL"),
                        text: $settings.customConnectorURL,
                        prompt: "http://127.0.0.1:8787/search",
                        monospaced: true
                    )
                    .settingsAnchor("connectors.customURL", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsSecretField(
                        title: l.t("connectors.customToken"),
                        text: $settings.customConnectorToken,
                        prompt: "Bearer token (optional)"
                    )
                    .settingsAnchor("connectors.customToken", highlightID: highlightID)

                    Text(l.t("connectors.customHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    SettingsRowDivider()

                    HStack(spacing: 10) {
                        Button(l.t("connectors.test")) {
                            intelligence.testConnector(id: "custom-http")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(settings.customConnectorURL.isEmpty)
                        if let ok = intelligence.connectorTestSuccess,
                           intelligence.connectorTestMessage.contains("Custom") || !ok {
                            Text(intelligence.connectorTestMessage)
                                .font(.caption)
                                .foregroundStyle(ok ? .green : Theme.recordRed)
                        }
                        Spacer()
                    }
                    .settingsAnchor("connectors.customTest", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("connectors.customSection"),
                        badge: customBadge, l: l)
                }
            }
        }
    }
