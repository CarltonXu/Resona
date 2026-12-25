import SwiftUI

/// Connectors page: credential-bearing external sources Scout
/// and AI can search. Split out of the old combined page
/// because credentials have a different lifecycle from daily
/// AI switches and the list will grow (design v2, question 1).
/// The Scout switch itself lives on the AI page; the status
/// row at the top is the signpost back.
struct SettingsConnectorsPage: View {
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    /// A custom endpoint on localhost never leaves this Mac;
    /// an empty URL sends nothing yet.
    private var customBadge: SettingsPrivacyKind {
        let url = settings.customConnectorURL
            .trimmingCharacters(in: .whitespaces)
        if url.isEmpty { return .conditional }
        return SettingsEndpoint.isLocal(url) ? .local : .network
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsPageHeader(
                        icon: "puzzlepiece.extension.fill",
                        tint: Theme.accent,
                        title: l.t("settings.connectors"),
                        subtitle: l.t("settings.connectorsSubtitle"),
                        statusText: l.tf("settings.externalConnectorSummary",
                                         settings.activeExternalConnectorCount),
                        statusColor: settings.activeExternalConnectorCount > 0 ? .green : .secondary
                    )
                    SettingsStatusJumpRow(
                        title: l.t("settings.scoutTitle"),
                        status: settings.proactiveScoutEnabled
                            ? l.t("settings.statusOn")
                            : l.t("settings.statusOff"),
                        badge: .conditional, l: l) {
                        navigate("ai", "ai.scout")
                    }
                }
                Section {
                    Toggle(l.t("connectors.historySource"),
                           isOn: $settings.historySourceEnabled)
                        .settingsAnchor("connectors.historySource",
                                        highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.localSourceSection"),
                        badge: .local, l: l)
                }
                Section {
                    Toggle(l.t("connectors.notionEnable"),
                           isOn: $settings.notionEnabled)
                        .settingsAnchor("connectors.notionEnabled",
                                        highlightID: highlightID)
                    SettingsSecretField(
                        title: l.t("connectors.notionToken"),
                        text: $settings.notionToken,
                        prompt: "secret_..."
                    )
                    .settingsAnchor("connectors.notionToken",
                                    highlightID: highlightID)
                    HStack {
                        Button(l.t("connectors.test")) {
                            intelligence.testConnector(id: "notion")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(settings.notionToken.isEmpty)
                        if let ok = intelligence.connectorTestSuccess,
                           intelligence.connectorTestMessage
                               .contains("Notion") || !ok {
                            Text(intelligence.connectorTestMessage)
                                .font(.caption)
                                .foregroundStyle(
                                    ok ? .green : Theme.recordRed)
                        }
                    }
                    .settingsAnchor("connectors.notionTest",
                                    highlightID: highlightID)
                    Text(l.t("connectors.notionHint"))
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("connectors.notionSection"),
                        badge: .network, l: l)
                }
                Section {
                    Toggle(l.t("connectors.feishuEnable"),
                           isOn: $settings.feishuEnabled)
                        .settingsAnchor("connectors.feishuEnabled",
                                        highlightID: highlightID)
                    SettingsInputField(
                        title: l.t("connectors.feishuAppID"),
                        text: $settings.feishuAppID,
                        prompt: "cli_...",
                        monospaced: true
                    )
                    .settingsAnchor("connectors.feishuAppID",
                                    highlightID: highlightID)
                    SettingsSecretField(
                        title: l.t("connectors.feishuAppSecret"),
                        text: $settings.feishuAppSecret,
                        prompt: "••••••••"
                    )
                    .settingsAnchor("connectors.feishuAppSecret",
                                    highlightID: highlightID)
                    HStack {
                        Button(l.t("connectors.test")) {
                            intelligence.testConnector(id: "feishu")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(settings.feishuAppID.isEmpty
                                  || settings.feishuAppSecret.isEmpty)
                        if let ok = intelligence.connectorTestSuccess,
                           intelligence.connectorTestMessage
                               .contains("Feishu") || !ok {
                            Text(intelligence.connectorTestMessage)
                                .font(.caption)
                                .foregroundStyle(
                                    ok ? .green : Theme.recordRed)
                        }
                    }
                    .settingsAnchor("connectors.feishuTest",
                                    highlightID: highlightID)
                    Text(l.t("connectors.feishuHint"))
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("connectors.feishuSection"),
                        badge: .network, l: l)
                }
                Section {
                    Toggle(l.t("connectors.customEnable"),
                           isOn: $settings.customConnectorEnabled)
                        .settingsAnchor("connectors.customEnabled",
                                        highlightID: highlightID)
                    SettingsInputField(
                        title: l.t("connectors.customName"),
                        text: $settings.customConnectorName,
                        prompt: "Wiki Search"
                    )
                    .settingsAnchor("connectors.customName",
                                    highlightID: highlightID)
                    SettingsInputField(
                        title: l.t("connectors.customURL"),
                        text: $settings.customConnectorURL,
                        prompt: "http://127.0.0.1:8787/search",
                        monospaced: true
                    )
                    .settingsAnchor("connectors.customURL",
                                    highlightID: highlightID)
                    SettingsSecretField(
                        title: l.t("connectors.customToken"),
                        text: $settings.customConnectorToken,
                        prompt: "Bearer token (optional)"
                    )
                    .settingsAnchor("connectors.customToken",
                                    highlightID: highlightID)
                    Text(l.t("connectors.customHint"))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(l.t("connectors.test")) {
                            intelligence.testConnector(id: "custom-http")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(settings.customConnectorURL.isEmpty)
                        if let ok = intelligence.connectorTestSuccess,
                           intelligence.connectorTestMessage
                               .contains("Custom") || !ok {
                            Text(intelligence.connectorTestMessage)
                                .font(.caption)
                                .foregroundStyle(
                                    ok ? .green : Theme.recordRed)
                        }
                    }
                    .settingsAnchor("connectors.customTest",
                                    highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("connectors.customSection"),
                        badge: customBadge, l: l)
                }
            }
            .formStyle(.grouped)
            .modifier(SettingsScrollModifier(
                proxy: proxy, request: scrollRequest,
                page: "connectors",
                onConsumed: onScrollConsumed))
        }
    }
}
