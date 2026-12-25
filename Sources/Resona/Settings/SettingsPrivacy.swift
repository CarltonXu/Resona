import SwiftUI

/// Privacy & Data page: an audit view, not a second home for
/// switches (design v2, questions 4/9). Every outbound
/// channel mirrors its live state read-only and jumps to the
/// switch on its feature page; local data (moved from the old
/// General page) shows size, path and the Finder shortcut.
struct SettingsPrivacyPage: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    private var onOff: (Bool) -> String {
        { $0 ? l.t("settings.statusOn") : l.t("settings.statusOff") }
    }

    private var transcriptStatus: String {
        switch settings.translationProvider {
        case "none": return l.t("settings.statusOff")
        case "ollama": return l.t("settings.privacyLocal")
        default: return l.t("settings.privacyNetwork")
        }
    }

    private var keywordConnectorCount: Int {
        [settings.notionEnabled, settings.feishuEnabled,
         settings.customConnectorEnabled].filter { $0 }.count
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    Text(l.t("settings.privacyNote"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyScreenText"),
                        status: onOff(settings.screenTextToLLMEnabled),
                        badge: settings.screenTextToLLMEnabled
                            ? .network : .local, l: l) {
                        navigate("pet", "pet.screenTextToLLM")
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyTranscript"),
                        status: transcriptStatus,
                        badge: .conditional, l: l) {
                        navigate("ai", "ai.scout")
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyConnectorKeywords"),
                        status: keywordConnectorCount == 0
                            ? l.t("settings.statusOff")
                            : l.tf("settings.connectorSummary",
                                   keywordConnectorCount),
                        badge: keywordConnectorCount == 0
                            ? .local : .network, l: l) {
                        navigate("connectors", nil)
                    }
                    SettingsStatusJumpRow(
                        title: l.t("settings.privacyVoiceprint"),
                        status: settings.voiceprintEnabled
                            ? l.tf("settings.voiceprintCount",
                                   voiceprints.profiles.count)
                            : l.t("settings.statusOff"),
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
                    Text(l.tf("settings.storageUsed",
                              RecordingStore.formatBytes(
                                  library.storageBytes)))
                        .font(.callout)
                        .settingsAnchor("privacy.storageUsed",
                                        highlightID: highlightID)
                    Text(l.t("settings.dataPath"))
                        .font(.callout).foregroundStyle(.secondary)
                        .settingsAnchor("privacy.dataPath",
                                        highlightID: highlightID)
                    Button(l.t("settings.openDataFolder")) {
                        appState.openDataFolder()
                    }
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
                proxy: proxy, request: scrollRequest, page: "privacy"))
        }
        .onAppear { library.refresh() }
    }
}
