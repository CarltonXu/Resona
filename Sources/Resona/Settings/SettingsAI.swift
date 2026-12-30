import SwiftUI

/// AI page: LLM service configuration, automation switches,
/// and Scout & reply drafts.
struct SettingsAIPage: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    @State private var fetchedModels: [String] = []
    @State private var fetchingModels = false
    @State private var fetchModelsError: String?

    private var l: L10n { settings.l10n }

    private var llmBadge: SettingsPrivacyKind {
        settings.llmPrivacyKind
    }

    private var connectorStatus: String {
        l.tf("settings.externalConnectorSummary",
             settings.activeExternalConnectorCount)
            + " · " + l.t("settings.localSourceSection")
            + (settings.historySourceEnabled
                ? l.t("settings.statusOn")
                : l.t("settings.statusOff"))
    }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "ai",
            onScrollConsumed: onScrollConsumed
        ) {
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

                SettingsCard {
                    SettingsControlRow(title: l.t("settings.translationService")) {
                        Picker("", selection: $settings.translationProvider) {
                            Text(l.t("settings.providerNone")).tag("none")
                            Text(l.t("settings.providerQwen")).tag("qwen")
                            Text(l.t("settings.providerDeepSeek")).tag("deepseek")
                            Text("OpenAI").tag("openai")
                            Text(l.t("settings.providerAnthropic")).tag("anthropic")
                            Text(l.t("settings.providerOllama")).tag("ollama")
                            Text(l.t("settings.providerCustom")).tag("custom")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260, alignment: .trailing)
                        .onChange(of: settings.translationProvider) {
                            settings.applyTranslationPreset(settings.translationProvider)
                        }
                    }
                    .settingsAnchor("ai.provider", highlightID: highlightID)

                    if settings.translationProvider == "custom" {
                        SettingsRowDivider()
                        SettingsControlRow(
                            title: l.t("settings.apiProtocol"),
                            subtitle: l.t("settings.apiProtocolHint")
                        ) {
                            LLMProtocolCapsulePicker(
                                selection: $settings.translationAPIProtocol,
                                l: l
                            )
                        }
                        .settingsAnchor("ai.apiProtocol", highlightID: highlightID)
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.llmSection"),
                        badge: llmBadge, l: l,
                        anchorID: "section.ai.llm",
                        highlightID: highlightID,
                        fallbackHighlightIDs: ["ai.apiProtocol"])
                }

                SettingsCard {
                    SettingsInputField(
                        title: l.t("settings.baseURL"),
                        text: $settings.translationBaseURL,
                        prompt: "https://api.openai.com",
                        monospaced: true
                    )
                    .settingsAnchor("ai.baseURL", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsInputField(
                        title: l.t("settings.model"),
                        text: $settings.translationModel,
                        prompt: "qwen-plus",
                        monospaced: true
                    )
                    .settingsAnchor("ai.model", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsInputField(
                        title: l.t("settings.fastModel"),
                        text: $settings.translationFastModel,
                        prompt: l.t("settings.fastModelPrompt"),
                        monospaced: true
                    )
                    .settingsAnchor("ai.fastModel", highlightID: highlightID)

                    HStack(spacing: 8) {
                        Button {
                            fetchingModels = true
                            fetchModelsError = nil
                            let s = settings
                            Task {
                                do {
                                    let models = try await LLMClient(settings: s).fetchAvailableModels()
                                    await MainActor.run {
                                        fetchedModels = models
                                        fetchingModels = false
                                        if models.isEmpty {
                                            fetchModelsError = l.t("ai.modelsEmpty")
                                        }
                                    }
                                } catch {
                                    await MainActor.run {
                                        fetchingModels = false
                                        fetchModelsError = error.localizedDescription
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if fetchingModels {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                                Text(fetchingModels ? l.t("ai.fetchingModels") : l.t("ai.fetchModels"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                        .disabled(fetchingModels || settings.translationProvider == "none"
                                  || settings.translationBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if !fetchedModels.isEmpty {
                            Menu(l.t("ai.pickPrimaryModel")) {
                                ForEach(fetchedModels, id: \.self) { m in
                                    Button(m) { settings.translationModel = m }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()

                            Menu(l.t("ai.pickFastModel")) {
                                ForEach(fetchedModels, id: \.self) { m in
                                    Button(m) { settings.translationFastModel = m }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                        Spacer()
                    }
                    if let err = fetchModelsError {
                        Text(err)
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if LLMAPIProtocol.from(settings.translationAPIProtocol) == .openaiResponses {
                        SettingsRowDivider()
                        SettingsControlRow(
                            title: l.t("settings.reasoningEffort"),
                            subtitle: l.t("settings.reasoningEffortHint")
                        ) {
                            Picker("", selection: $settings.responsesReasoningEffort) {
                                Text(l.t("settings.reasoningLow")).tag("low")
                                Text(l.t("settings.reasoningMedium")).tag("medium")
                                Text(l.t("settings.reasoningOff")).tag("off")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 220, alignment: .trailing)
                        }
                        .settingsAnchor("ai.reasoningEffort", highlightID: highlightID)
                    }

                    SettingsRowDivider()

                    SettingsSecretField(
                        title: l.t("settings.apiKey"),
                        text: $settings.apiKeyInput,
                        prompt: "sk-..."
                    )
                    .settingsAnchor("ai.apiKey", highlightID: highlightID)

                    SettingsRowDivider()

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
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(ok ? .green : Theme.recordRed)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                    .settingsAnchor("ai.test", highlightID: highlightID)

                    Text(l.t("settings.aiHint"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.interface"),
                        badge: llmBadge, l: l)
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("settings.autoTranslateMeeting")) {
                        Toggle("", isOn: $settings.autoTranslateMeeting)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: settings.autoTranslateMeeting) { _, newValue in
                                if !session.isActive {
                                    session.sessionTranslateEnabled = newValue
                                }
                            }
                    }
                    .settingsAnchor("ai.autoTranslate", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.targetLanguage")) {
                        Picker("", selection: $settings.translationTargetLanguage) {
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
                        .labelsHidden()
                        .frame(maxWidth: 200, alignment: .trailing)
                    }
                    .settingsAnchor("ai.targetLanguage", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.autoTitle")) {
                        Toggle("", isOn: $settings.autoTitleOnStop)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("ai.autoTitle", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.autoSummary")) {
                        Toggle("", isOn: $settings.autoSummaryOnStop)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("ai.autoSummary", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.autoMinutes")) {
                        Toggle("", isOn: $settings.autoMinutesOnStop)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("ai.autoMinutes", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.autoProofread")) {
                        Toggle("", isOn: $settings.autoProofreadOnStop)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("ai.autoProofread", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.summaryLanguage")) {
                        Picker("", selection: $settings.summaryLanguage) {
                            ForEach(SummaryLanguageOption.allCases) { opt in
                                Text(opt.displayName(l)).tag(opt.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220, alignment: .trailing)
                    }
                    .settingsAnchor("ai.summaryLanguage", highlightID: highlightID)

                    Text(l.t("settings.autoHint"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.aiAutomation"),
                        badge: .conditional, l: l)
                }

                SettingsCard {
                    SettingsControlRow(title: l.t("connectors.proactiveScout")) {
                        Toggle("", isOn: $settings.proactiveScoutEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: settings.proactiveScoutEnabled) {
                                intelligence.scoutSettingChanged()
                            }
                    }
                    .settingsAnchor("ai.scout", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(
                        title: l.t("settings.replySprout"),
                        subtitle: l.t("settings.replySproutHint")
                    ) {
                        Toggle("", isOn: $settings.replySproutEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: settings.replySproutEnabled) {
                                intelligence.replySproutSettingChanged()
                            }
                    }
                    .settingsAnchor("ai.replySprout", highlightID: highlightID)

                    Text(l.t("connectors.privacyNote"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.connectors"),
                        status: connectorStatus,
                        badge: settings.externalConnectorsSendOffDevice ? .network : .local,
                        l: l
                    ) {
                        navigate("connectors", nil)
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.scoutSection"),
                        badge: .conditional, l: l)
                }
            }
        }
    }

/// Reusable capsule-style protocol selector (`OpenAI Chat` / `OpenAI Responses` / `Anthropic`)
/// shared between AI settings and onboarding so 3 labels never overflow.
struct LLMProtocolCapsulePicker: View {
    @Binding var selection: String
    let l: L10n

    private var options: [(id: String, title: String)] {
        [
            ("openai", l.t("settings.protocolOpenAIChat")),
            ("openai_responses", l.t("settings.protocolOpenAIResponses")),
            ("anthropic", l.t("settings.protocolAnthropic")),
        ]
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { option in
                let isSelected = selection == option.id
                Button {
                    selection = option.id
                } label: {
                    Text(option.title)
                        .font(isSelected ? Theme.TypeScale.toolbarActionSemibold : Theme.TypeScale.toolbarAction)
                        .foregroundStyle(isSelected ? .white : .primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.subtleFill),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                isSelected ? Color.clear : Theme.hairline,
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
    }
}
