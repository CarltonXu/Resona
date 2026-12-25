import SwiftUI

/// Desktop Pet page: everything about the pet character in
/// one place — appearance & outfits, name & wake word, voice
/// replies & TTS voice, attached-window awareness. The voice
/// loop (wake in, speech out) and the attach workflow (OCR
/// switch next to the screen-text gate) each stay on one page
/// (design v2, questions 4/5/7); the reply-draft switch lives
/// with Scout on the AI page and is signposted from here.
struct SettingsPetPage: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject var setup: SetupStore
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    private var l: L10n { settings.l10n }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                SettingsAnchorBar(items: [
                    .init(title: l.t("settings.petAppearance"),
                          anchorID: "section.pet.appearance"),
                    .init(title: l.tf("voice.section",
                                      appState.voice.petName),
                          anchorID: "section.pet.voice"),
                    .init(title: l.t("settings.petSpeech"),
                          anchorID: "section.pet.speech"),
                    .init(title: l.t("settings.petPerception"),
                          anchorID: "section.pet.perception"),
                ]) { proxy.scrollTo($0, anchor: .top) }
                Divider()
                form
                    .modifier(SettingsScrollModifier(
                        proxy: proxy, request: scrollRequest,
                        page: "pet",
                        onConsumed: onScrollConsumed))
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                SettingsPageHeader(
                    icon: "pawprint.fill",
                    tint: Theme.memoAccent,
                    title: l.t("settings.pet"),
                    subtitle: l.t("pet.pageSubtitle"),
                    statusText: settings.showOctopusPet
                        ? l.t("settings.statusOn")
                        : l.t("settings.statusOff"),
                    statusColor: settings.showOctopusPet ? Theme.memoAccent : .secondary
                )
            }
            Section {
                Toggle(l.t("pet.show"),
                       isOn: $settings.showOctopusPet)
                    .settingsAnchor("pet.show",
                                    highlightID: highlightID)
                // Always shown (disabled while the pet is off)
                // so search can land on every item; bindings
                // and behaviour are unchanged.
                Group {
                    Picker(l.t("pet.activity"),
                           selection: $settings.petActivityLevel) {
                        Text(l.t("pet.activityQuiet")).tag("quiet")
                        Text(l.t("pet.activityLively")).tag("lively")
                    }
                    .settingsAnchor("pet.activity",
                                    highlightID: highlightID)
                    Text(l.t("pet.activityHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l.t("pet.autoPeek"),
                           isOn: $settings.petAutoPeek)
                        .settingsAnchor("pet.autoPeek",
                                        highlightID: highlightID)
                    Picker(l.t("pet.outfit"),
                           selection: $settings.petOutfitChoice) {
                        ForEach(PetOutfitChoice.allCases,
                                id: \.rawValue) { choice in
                            Text(l.t("pet.outfit"
                                + choice.rawValue.prefix(1).uppercased()
                                + choice.rawValue.dropFirst()))
                                .tag(choice.rawValue)
                        }
                    }
                    .settingsAnchor("pet.outfit",
                                    highlightID: highlightID)
                    Picker(l.t("pet.birthdayMonth"),
                           selection: $settings.petBirthdayMonth) {
                        Text(l.t("pet.birthdayUnset")).tag(0)
                        ForEach(1...12, id: \.self) { m in
                            Text("\(m)").tag(m)
                        }
                    }
                    .settingsAnchor("pet.birthdayMonth",
                                    highlightID: highlightID)
                    Picker(l.t("pet.birthdayDay"),
                           selection: $settings.petBirthdayDay) {
                        ForEach(1...31, id: \.self) { d in
                            Text("\(d)").tag(d)
                        }
                    }
                    .disabled(settings.petBirthdayMonth == 0)
                    .settingsAnchor("pet.birthdayDay",
                                    highlightID: highlightID)
                    Text(l.t("pet.outfitHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(!settings.showOctopusPet)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.petAppearance"),
                    badge: .local, l: l,
                    anchorID: "section.pet.appearance",
                    highlightID: highlightID)
            }
            PetVoiceSettingsSection(settings: settings,
                                    voice: appState.voice,
                                    setup: setup,
                                    highlightID: highlightID,
                                    navigate: navigate)
            Section {
                // Perception/privacy switches stay editable
                // while the pet is off (unlike appearance):
                // turning screen-text sharing OFF must never
                // require turning the pet ON first.
                Group {
                    Toggle(l.t("settings.continuousWatching"),
                           isOn: $settings.continuousWatchingEnabled)
                        .onChange(
                            of: settings.continuousWatchingEnabled) {
                            if !settings.continuousWatchingEnabled {
                                appState.intelligence
                                    .replyWatchingInterrupted()
                            }
                        }
                        .settingsAnchor("pet.continuousWatching",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.screenTextToLLM"),
                           isOn: $settings.screenTextToLLMEnabled)
                        .onChange(
                            of: settings.screenTextToLLMEnabled) {
                            if !settings.screenTextToLLMEnabled {
                                appState.intelligence
                                    .replyWatchingInterrupted()
                            }
                        }
                        .settingsAnchor("pet.screenTextToLLM",
                                        highlightID: highlightID)
                    Text(l.t("settings.screenTextPrivacy"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !settings.showOctopusPet {
                        Text(l.t("settings.petPerceptionOffHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // Signpost: the reply-draft switch lives with
                // Scout on the AI page.
                SettingsStatusJumpRow(
                    title: l.t("settings.replySprout"),
                    status: settings.replySproutEnabled
                        ? l.t("settings.statusOn")
                        : l.t("settings.statusOff"),
                    badge: .conditional, l: l) {
                    navigate("ai", "ai.replySprout")
                }
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.petPerception"),
                    badge: .conditional, l: l,
                    anchorID: "section.pet.perception",
                    highlightID: highlightID)
            }
        }
        .formStyle(.grouped)
    }
}
