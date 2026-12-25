import SwiftUI

/// AI page: LLM service configuration (renamed from the old
/// translation/AI-service wording — one shared configuration
/// powers translation, minutes, insight, Q&A, Scout and reply
/// drafts), automation, and Scout & reply drafts. Connectors
/// and TTS deliberately live elsewhere (design v2, questions
/// 1/2/5); signpost rows keep the cross-page workflow legible.
struct SettingsAIPage: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    /// Judged by the configured endpoint, not the provider
    /// name: unconfigured or localhost stays on-device.
    private var llmBadge: SettingsPrivacyKind {
        settings.llmPrivacyKind
    }

    /// Same counting basis as the Privacy page: active
    /// external connectors, local history listed separately.
    private var connectorStatus: String {
        l.tf("settings.externalConnectorSummary",
             settings.activeExternalConnectorCount)
            + " · " + l.t("settings.localSourceSection")
            + (settings.historySourceEnabled
                ? l.t("settings.statusOn")
                : l.t("settings.statusOff"))
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsPageHeader(
                        icon: "sparkles",
                        tint: Theme.accent,
                        title: l.t("settings.ai"),
                        subtitle: l.t("ai.pageSubtitle"),
                        statusText: settings.translationConfigured
                            ? settings.translationModel
                            : l.t("settings.statusOff"),
                        statusColor: settings.translationConfigured ? .green : .secondary
                    )
                }
                Section {
                    Picker(l.t("settings.translationService"),
                           selection: $settings.translationProvider) {
                        Text(l.t("settings.providerNone")).tag("none")
                        Text(l.t("settings.providerQwen")).tag("qwen")
                        Text(l.t("settings.providerDeepSeek"))
                            .tag("deepseek")
                        Text("OpenAI").tag("openai")
                        Text(l.t("settings.providerAnthropic"))
                            .tag("anthropic")
                        Text(l.t("settings.providerOllama"))
                            .tag("ollama")
                        Text(l.t("settings.providerCustom"))
                            .tag("custom")
                    }
                    .onChange(of: settings.translationProvider) {
                        settings.applyTranslationPreset(
                            settings.translationProvider)
                    }
                    .settingsAnchor("ai.provider",
                                    highlightID: highlightID)
                    if settings.translationProvider == "custom" {
                        Picker(l.t("settings.apiProtocol"),
                               selection: $settings.translationAPIProtocol) {
                            Text("OpenAI").tag("openai")
                            Text("Anthropic").tag("anthropic")
                        }
                        .pickerStyle(.segmented)
                        .settingsAnchor("ai.apiProtocol",
                                        highlightID: highlightID)
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.llmSection"),
                        badge: llmBadge, l: l,
                        anchorID: "section.ai.llm",
                        highlightID: highlightID,
                        fallbackHighlightIDs: ["ai.apiProtocol"])
                }
                Section {
                    SettingsInputField(
                        title: l.t("settings.baseURL"),
                        text: $settings.translationBaseURL,
                        prompt: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                        monospaced: true
                    )
                    .settingsAnchor("ai.baseURL", highlightID: highlightID)
                    SettingsInputField(
                        title: l.t("settings.model"),
                        text: $settings.translationModel,
                        prompt: "qwen-plus",
                        monospaced: true
                    )
                    .settingsAnchor("ai.model", highlightID: highlightID)
                    SettingsSecretField(
                        title: l.t("settings.apiKey"),
                        text: $settings.apiKeyInput,
                        prompt: "sk-..."
                    )
                    .settingsAnchor("ai.apiKey", highlightID: highlightID)
                    HStack(spacing: 10) {
                        Button(intelligence.aiTestRunning
                               ? l.t("ai.testing")
                               : l.t("ai.testButton")) {
                            intelligence.testAIConnection()
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(intelligence.aiTestRunning
                                  || !settings.translationConfigured)
                        if intelligence.aiTestRunning {
                            ProgressView().controlSize(.small)
                        } else if let ok = intelligence.aiTestSuccess {
                            Label(intelligence.aiTestMessage,
                                  systemImage: ok
                                      ? "checkmark.circle.fill"
                                      : "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(
                                    ok ? .green : Theme.recordRed)
                                .lineLimit(2)
                        }
                    }
                    .settingsAnchor("ai.test", highlightID: highlightID)
                    Text(l.t("settings.aiHint"))
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.interface"),
                        badge: llmBadge, l: l)
                }
                Section {
                    Toggle(l.t("settings.autoTranslateMeeting"),
                           isOn: $settings.autoTranslateMeeting)
                        .onChange(of: settings.autoTranslateMeeting) {
                            _, newValue in
                            if !session.isActive {
                                session.sessionTranslateEnabled = newValue
                            }
                        }
                        .settingsAnchor("ai.autoTranslate",
                                        highlightID: highlightID)
                    Picker(l.t("settings.targetLanguage"),
                           selection: $settings.translationTargetLanguage) {
                        Text(l.t("lang.auto")).tag("auto")
                        Text("简体中文").tag("zh")
                        Text("English").tag("en")
                        Text("日本語").tag("ja")
                        Text("한국어").tag("ko")
                        Text("Español").tag("es")
                        Text("ภาษาไทย").tag("th")
                        Text("Français").tag("fr")
                        Text("Deutsch").tag("de")
                    }
                    .settingsAnchor("ai.targetLanguage",
                                    highlightID: highlightID)
                    Toggle(l.t("settings.autoTitle"),
                           isOn: $settings.autoTitleOnStop)
                        .settingsAnchor("ai.autoTitle",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.autoSummary"),
                           isOn: $settings.autoSummaryOnStop)
                        .settingsAnchor("ai.autoSummary",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.autoMinutes"),
                           isOn: $settings.autoMinutesOnStop)
                        .settingsAnchor("ai.autoMinutes",
                                        highlightID: highlightID)
                    Text(l.t("settings.autoHint"))
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.aiAutomation"),
                        badge: .conditional, l: l)
                }
                Section {
                    Toggle(l.t("connectors.proactiveScout"),
                           isOn: $settings.proactiveScoutEnabled)
                        .onChange(of: settings.proactiveScoutEnabled) {
                            intelligence.scoutSettingChanged()
                        }
                        .settingsAnchor("ai.scout",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.replySprout"),
                           isOn: $settings.replySproutEnabled)
                        .onChange(of: settings.replySproutEnabled) {
                            intelligence.replySproutSettingChanged()
                        }
                        .settingsAnchor("ai.replySprout",
                                        highlightID: highlightID)
                    Text(l.t("settings.replySproutHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(l.t("connectors.privacyNote"))
                        .font(.caption).foregroundStyle(.secondary)
                    // Signpost: credentials live on Connectors.
                    SettingsStatusJumpRow(
                        title: l.t("settings.connectors"),
                        status: connectorStatus,
                        badge: settings
                            .externalConnectorsSendOffDevice
                            ? .network : .local, l: l) {
                        navigate("connectors", nil)
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.scoutSection"),
                        badge: .conditional, l: l)
                }
            }
            .formStyle(.grouped)
            .modifier(SettingsScrollModifier(
                proxy: proxy, request: scrollRequest, page: "ai",
                onConsumed: onScrollConsumed))
        }
    }
}
