import SwiftUI

/// Privacy & Data page: audit view mirroring live outbound channels and local data.
struct SettingsPrivacyPage: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    private var onOff: (Bool) -> String {
        { $0 ? l.t("settings.statusOn") : l.t("settings.statusOff") }
    }

    private var llmDestination: String {
        guard settings.translationConfigured else {
            return l.t("settings.privacyLLMNotConfigured")
        }
        return settings.llmPrivacyKind == .local
            ? l.t("settings.privacyLLMLocal")
            : l.t("settings.privacyLLMNetwork")
    }

    private var screenTextStatus: String {
        guard settings.screenTextToLLMEnabled else {
            return l.t("settings.statusOff")
        }
        var parts = [l.t("settings.statusOn"), llmDestination]
        if !settings.continuousWatchingEnabled {
            parts.append(l.t("settings.privacyContinuousOff"))
        }
        if !settings.showOctopusPet {
            parts.append(l.t("settings.privacyPetOff"))
        }
        return parts.joined(separator: " · ")
    }

    private var screenTextBadge: SettingsPrivacyKind {
        settings.screenTextToLLMEnabled ? settings.llmPrivacyKind : .local
    }

    private var automationOn: Bool {
        settings.autoTranslateMeeting || settings.autoTitleOnStop
            || settings.autoSummaryOnStop
            || settings.autoMinutesOnStop
            || settings.autoProofreadOnStop
    }

    private var transcriptStatus: String {
        guard settings.translationConfigured else {
            return l.t("settings.privacyLLMNotConfigured")
        }
        var channels: [String] = []
        if settings.proactiveScoutEnabled { channels.append("Scout") }
        if automationOn {
            channels.append(l.t("settings.privacyAutomation"))
        }
        let head = channels.isEmpty
            ? l.t("settings.privacyManualOnly")
            : channels.joined(separator: "+")
        return head + " · " + llmDestination
    }

    private var transcriptJumpTarget: String {
        if settings.proactiveScoutEnabled { return "ai.scout" }
        if automationOn { return "ai.autoTranslate" }
        return "ai.provider"
    }

    private var connectorStatus: String {
        guard settings.proactiveScoutEnabled else {
            return l.t("settings.privacyScoutOff")
        }
        let count = settings.activeExternalConnectorCount
        guard count > 0 else {
            return l.t("settings.privacyNoExternalConnector")
        }
        var status = l.tf("settings.externalConnectorSummary", count)
        if !settings.externalConnectorsSendOffDevice {
            status += " · " + l.t("settings.privacyLocalEndpoint")
        }
        return status
    }

    private var connectorBadge: SettingsPrivacyKind {
        settings.proactiveScoutEnabled && settings.externalConnectorsSendOffDevice
            ? .network : .local
    }

    private var ttsBaseURL: String {
        (settings.ttsReuseLLMConfig
            ? settings.translationBaseURL : settings.ttsBaseURL)
            .trimmingCharacters(in: .whitespaces)
    }

    private var ttsStatus: String {
        guard settings.petSpeechEnabled else {
            return l.t("settings.statusOff")
        }
        let provider = TTSProvider.from(settings.ttsProvider)
        switch provider {
        case .system:
            return l.t("voice.ttsSystem") + " · " + l.t("settings.privacyLocal")
        case .sherpa:
            return l.t("voice.ttsSherpa") + " · " + l.t("settings.privacyLocal")
        case .mimo, .openai, .elevenlabs, .qwen, .minimax:
            let base = provider.supportsLLMReuse && settings.ttsReuseLLMConfig
                ? settings.translationBaseURL.trimmingCharacters(in: .whitespaces)
                : (settings.ttsBaseURL.trimmingCharacters(in: .whitespaces).isEmpty
                   ? provider.defaultBaseURL : settings.ttsBaseURL.trimmingCharacters(in: .whitespaces))
            guard !base.isEmpty, URL(string: base)?.scheme != nil else {
                return l.t("settings.privacyTTSUnconfigured")
            }
            let label = l.t(ttsProviderTitleKey(provider))
            return label + " · "
                + (SettingsEndpoint.isLocal(base)
                    ? l.t("settings.privacyLocalEndpoint")
                    : l.t("settings.privacyNetwork"))
        }
    }

    private func ttsProviderTitleKey(_ provider: TTSProvider) -> String {
        switch provider {
        case .mimo: return "voice.ttsMiMo"
        case .openai: return "voice.ttsOpenAI"
        case .elevenlabs: return "voice.ttsElevenLabs"
        case .qwen: return "voice.ttsQwen"
        case .minimax: return "voice.ttsMiniMax"
        case .sherpa: return "voice.ttsSherpa"
        case .system: return "voice.ttsSystem"
        }
    }

    private var ttsBadge: SettingsPrivacyKind {
        let provider = TTSProvider.from(settings.ttsProvider)
        guard settings.petSpeechEnabled, provider.isRemote else { return .local }
        let base = provider.supportsLLMReuse && settings.ttsReuseLLMConfig
            ? settings.translationBaseURL.trimmingCharacters(in: .whitespaces)
            : (settings.ttsBaseURL.trimmingCharacters(in: .whitespaces).isEmpty
               ? provider.defaultBaseURL : settings.ttsBaseURL.trimmingCharacters(in: .whitespaces))
        guard !base.isEmpty,
              URL(string: base)?.scheme != nil,
              !SettingsEndpoint.isLocal(base)
        else { return .local }
        return .network
    }

    private var voiceprintStatus: String {
        let count = l.tf("settings.voiceprintCount", voiceprints.profiles.count)
        return settings.voiceprintEnabled
            ? count
            : l.t("settings.statusOff") + " · " + count
    }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "privacy",
            onScrollConsumed: onScrollConsumed
        ) {
                SettingsPageHeader(
                    icon: "lock.shield.fill",
                    tint: Theme.accent,
                    title: l.t("settings.privacy"),
                    subtitle: l.t("privacy.pageSubtitle")
                )

                SettingsCard {
                    Text(l.t("settings.privacyNote"))
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyScreenText"),
                        status: screenTextStatus,
                        badge: screenTextBadge, l: l
                    ) {
                        navigate("pet", "pet.screenTextToLLM")
                    }

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyTranscript"),
                        status: transcriptStatus,
                        badge: settings.llmPrivacyKind, l: l
                    ) {
                        navigate("ai", transcriptJumpTarget)
                    }

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyConnectorKeywords"),
                        status: connectorStatus,
                        badge: connectorBadge, l: l
                    ) {
                        navigate("connectors", nil)
                    }

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyTTS"),
                        status: ttsStatus,
                        badge: ttsBadge, l: l
                    ) {
                        navigate("pet", "pet.ttsProvider")
                    }

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyVoiceprint"),
                        status: voiceprintStatus,
                        badge: .local, l: l
                    ) {
                        navigate("recording", "recording.voiceprintEnabled")
                    }

                    SettingsRowDivider()

                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyWakeAudio"),
                        status: onOff(settings.petWakeEnabled),
                        badge: .local, l: l
                    ) {
                        navigate("pet", "pet.wakeEnabled")
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.privacyOutbound"), l: l)
                }

                SettingsCard {
                    SettingsStatusJumpRow(
                        title: l.t("settings.storage"),
                        status: appState.currentDataDirectoryURL.path,
                        badge: .local,
                        l: l
                    ) {
                        navigate("storage", "storage.dataPath")
                    }

                    SettingsRowDivider()

                    Text(l.tf("settings.storageUsed",
                              RecordingStore.formatBytes(library.storageBytes)))
                        .font(Theme.TypeScale.uiControl)
                        .settingsAnchor("privacy.storageUsed", highlightID: highlightID)

                    Text(appState.currentDataDirectoryURL.path)
                        .font(Theme.TypeScale.toolbarCode)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .settingsAnchor("privacy.dataPath", highlightID: highlightID)

                    HStack {
                        Button(l.t("settings.openDataFolder")) {
                            appState.openDataFolder()
                        }
                        .buttonStyle(SoftButtonStyle())
                        .settingsAnchor("privacy.openDataFolder", highlightID: highlightID)
                        Spacer()
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.data"),
                        badge: .local, l: l)
                }
            }
            .onAppear { library.refresh() }
        }
    }
