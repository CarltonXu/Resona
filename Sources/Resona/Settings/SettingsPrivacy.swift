import SwiftUI

/// Privacy & Data page: an audit view, not a second home for
/// switches (design v2, questions 4/9). Every outbound
/// channel mirrors its live state read-only and jumps to the
/// switch on its feature page; local data (moved from the old
/// General page) shows size, path and the Finder shortcut.
///
/// Statuses are computed from the actual gates and endpoints,
/// never from the provider name alone: an unconfigured LLM
/// sends nothing, a localhost endpoint stays on-device, and
/// a channel whose master switch is off reports off even if
/// its sub-switches are on. Scope is automatic/background
/// sending; manual triggers, connection tests, update checks
/// and model downloads are stated as out of scope in the
/// note (宁缺勿错: no row may claim more than it checks).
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

    /// "Local LLM" / "Network LLM" / "LLM not configured",
    /// by the configured endpoint (see SettingsEndpoint).
    private var llmDestination: String {
        guard settings.translationConfigured else {
            return l.t("settings.privacyLLMNotConfigured")
        }
        return settings.llmPrivacyKind == .local
            ? l.t("settings.privacyLLMLocal")
            : l.t("settings.privacyLLMNetwork")
    }

    // MARK: - Screen text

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
        settings.screenTextToLLMEnabled
            ? settings.llmPrivacyKind : .local
    }

    // MARK: - Transcript (Scout / automation / manual)

    private var automationOn: Bool {
        settings.autoTranslateMeeting || settings.autoTitleOnStop
            || settings.autoSummaryOnStop
            || settings.autoMinutesOnStop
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

    // MARK: - Connector keywords (Scout-driven only)

    private var connectorStatus: String {
        guard settings.proactiveScoutEnabled else {
            return l.t("settings.privacyScoutOff")
        }
        let count = settings.activeExternalConnectorCount
        guard count > 0 else {
            return l.t("settings.privacyNoExternalConnector")
        }
        var status = l.tf("settings.externalConnectorSummary",
                          count)
        if !settings.externalConnectorsSendOffDevice {
            status += " · " + l.t("settings.privacyLocalEndpoint")
        }
        return status
    }

    private var connectorBadge: SettingsPrivacyKind {
        settings.proactiveScoutEnabled
            && settings.externalConnectorsSendOffDevice
            ? .network : .local
    }

    // MARK: - Spoken-reply text (TTS)

    /// Effective TTS base URL, mirroring TTSPolicy.remoteConfig:
    /// the LLM endpoint when reusing its config, else the
    /// dedicated TTS field. Empty = unconfigured, and speech
    /// falls back to the system voice on-device.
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
            return l.t("voice.ttsSystem")
                + " · " + l.t("settings.privacyLocal")
        case .sherpa:
            return l.t("voice.ttsSherpa")
                + " · " + l.t("settings.privacyLocal")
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

    // MARK: - Voiceprints (count shown even while disabled)

    private var voiceprintStatus: String {
        let count = l.tf("settings.voiceprintCount",
                         voiceprints.profiles.count)
        return settings.voiceprintEnabled
            ? count
            : l.t("settings.statusOff") + " · " + count
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsPageHeader(
                        icon: "lock.shield.fill",
                        tint: Theme.accent,
                        title: l.t("settings.privacy"),
                        subtitle: l.t("privacy.pageSubtitle")
                    )
                }
                Section {
                    Text(l.t("settings.privacyNote"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyScreenText"),
                        status: screenTextStatus,
                        badge: screenTextBadge, l: l) {
                        navigate("pet", "pet.screenTextToLLM")
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyTranscript"),
                        status: transcriptStatus,
                        badge: settings.llmPrivacyKind, l: l) {
                        navigate("ai", transcriptJumpTarget)
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyConnectorKeywords"),
                        status: connectorStatus,
                        badge: connectorBadge, l: l) {
                        navigate("connectors", nil)
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyTTS"),
                        status: ttsStatus,
                        badge: ttsBadge, l: l) {
                        navigate("pet", "pet.ttsProvider")
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyVoiceprint"),
                        status: voiceprintStatus,
                        badge: .local, l: l) {
                        navigate("recording",
                                 "recording.voiceprintEnabled")
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyWakeAudio"),
                        status: onOff(settings.petWakeEnabled),
                        badge: .local, l: l) {
                        navigate("pet", "pet.wakeEnabled")
                    }
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.privacyOutbound"), l: l)
                }
                Section {
                    SettingsStatusJumpRow(
                        title: l.t("settings.storage"),
                        status: appState.currentDataDirectoryURL.path,
                        badge: .local,
                        l: l
                    ) {
                        navigate("storage", "storage.dataPath")
                    }
                    Text(l.tf("settings.storageUsed",
                              RecordingStore.formatBytes(
                                  library.storageBytes)))
                        .font(.callout)
                        .settingsAnchor("privacy.storageUsed",
                                        highlightID: highlightID)
                    Text(appState.currentDataDirectoryURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .settingsAnchor("privacy.dataPath",
                                        highlightID: highlightID)
                    Button(l.t("settings.openDataFolder")) {
                        appState.openDataFolder()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .settingsAnchor("privacy.openDataFolder",
                                    highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.data"),
                        badge: .local, l: l)
                }
            }
            .formStyle(.grouped)
            .modifier(SettingsScrollModifier(
                proxy: proxy, request: scrollRequest, page: "privacy",
                onConsumed: onScrollConsumed))
        }
        .onAppear { library.refresh() }
    }
}
