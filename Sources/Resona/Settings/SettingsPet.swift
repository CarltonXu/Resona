import SwiftUI

/// Desktop Pet page: appearance & outfits, voice wake & TTS, and window awareness.
struct SettingsPetPage: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject var setup: SetupStore
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    @State private var localJump: SettingsScrollRequest?
    @State private var localJumpNonce = 0
    @State private var localHighlightID: String?

    private var l: L10n { settings.l10n }
    private var activeHighlightID: String? { highlightID ?? localHighlightID }

    var body: some View {
        VStack(spacing: 0) {
            SettingsAnchorBar(items: [
                .init(title: l.t("settings.petAppearance"),
                      anchorID: "section.pet.appearance"),
                .init(title: l.tf("voice.section", appState.voice.petName),
                      anchorID: "section.pet.voice"),
                .init(title: l.t("settings.petSpeech"),
                      anchorID: "section.pet.speech"),
                .init(title: l.t("settings.petPerception"),
                      anchorID: "section.pet.perception"),
            ]) { anchorID in
                localJumpNonce += 1
                let nonce = -localJumpNonce
                localHighlightID = anchorID
                localJump = SettingsScrollRequest(
                    page: "pet",
                    targetID: anchorID,
                    nonce: nonce
                )
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    if localJumpNonce == -nonce {
                        localHighlightID = nil
                    }
                }
            }
            Divider()
            canvas
        }
    }

    private var canvas: some View {
        SettingsPageCanvas(
            scrollRequest: localJump ?? scrollRequest,
            page: "pet",
            onScrollConsumed: { nonce in
                if nonce < 0 {
                    if localJump?.nonce == nonce { localJump = nil }
                } else {
                    onScrollConsumed(nonce)
                }
            }
        ) {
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

            SettingsCard {
                SettingsControlRow(title: l.t("pet.show")) {
                    Toggle("", isOn: $settings.showOctopusPet)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("pet.show", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("pet.summonHotKey")) {
                    Toggle("", isOn: $settings.petSummonHotKeyEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("pet.summonHotKeyEnabled", highlightID: highlightID)

                SettingsRowDivider()

                SettingsHotKeyRecorderRow(
                    title: l.t("pet.summonHotKeyLabel"),
                    tokens: settings.petSummonHotKeyTokens,
                    isRecording: appState.isRecordingPetSummonHotKey,
                    recordLabel: l.t("hotkey.record"),
                    recordingLabel: l.t("hotkey.recording"),
                    resetLabel: l.t("hotkey.reset"),
                    onToggleRecord: { appState.togglePetSummonHotKeyRecording() },
                    onReset: { settings.resetPetSummonHotKey() }
                )
                .disabled(!settings.petSummonHotKeyEnabled)
                .settingsAnchor("pet.summonHotKeyRecord", highlightID: highlightID)

                Text(l.tf("pet.summonHotKeyHint", settings.petSummonHotKeyTokens.joined()))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)

                Group {
                    SettingsRowDivider()

                    SettingsControlRow(
                        title: l.t("pet.activity"),
                        subtitle: l.t("pet.activityHint")
                    ) {
                        Picker("", selection: $settings.petActivityLevel) {
                            Text(l.t("pet.activityQuiet")).tag("quiet")
                            Text(l.t("pet.activityLively")).tag("lively")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 180, alignment: .trailing)
                    }
                    .settingsAnchor("pet.activity", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("pet.autoPeek")) {
                        Toggle("", isOn: $settings.petAutoPeek)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("pet.autoPeek", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("pet.followActiveScreen")) {
                        Toggle("", isOn: $settings.petFollowActiveScreen)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("pet.followActiveScreen", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("pet.outfit")) {
                        Picker("", selection: $settings.petOutfitChoice) {
                            ForEach(PetOutfitChoice.allCases, id: \.rawValue) { choice in
                                Text(l.t("pet.outfit"
                                    + choice.rawValue.prefix(1).uppercased()
                                    + choice.rawValue.dropFirst()))
                                    .tag(choice.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 200, alignment: .trailing)
                    }
                    .settingsAnchor("pet.outfit", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("pet.birthdayMonth")) {
                        Picker("", selection: $settings.petBirthdayMonth) {
                            Text(l.t("pet.birthdayUnset")).tag(0)
                            ForEach(1...12, id: \.self) { m in
                                Text("\(m)").tag(m)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 140, alignment: .trailing)
                    }
                    .settingsAnchor("pet.birthdayMonth", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("pet.birthdayDay")) {
                        Picker("", selection: $settings.petBirthdayDay) {
                            ForEach(1...31, id: \.self) { d in
                                Text("\(d)").tag(d)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 140, alignment: .trailing)
                        .disabled(settings.petBirthdayMonth == 0)
                    }
                    .settingsAnchor("pet.birthdayDay", highlightID: highlightID)

                    Text(l.t("pet.outfitHint"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                }
                .disabled(!settings.showOctopusPet)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.petAppearance"),
                    badge: .local, l: l,
                    anchorID: "section.pet.appearance",
                    highlightID: activeHighlightID)
            }

            PetVoiceSettingsSection(
                settings: settings,
                voice: appState.voice,
                setup: setup,
                highlightID: activeHighlightID,
                navigate: navigate
            )

            SettingsCard {
                Group {
                    SettingsControlRow(title: l.t("settings.continuousWatching")) {
                        Toggle("", isOn: $settings.continuousWatchingEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: settings.continuousWatchingEnabled) {
                                if !settings.continuousWatchingEnabled {
                                    appState.intelligence.replyWatchingInterrupted()
                                }
                            }
                    }
                    .settingsAnchor("pet.continuousWatching", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.screenTextToLLM")) {
                        Toggle("", isOn: $settings.screenTextToLLMEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: settings.screenTextToLLMEnabled) {
                                if !settings.screenTextToLLMEnabled {
                                    appState.intelligence.replyWatchingInterrupted()
                                }
                            }
                    }
                    .settingsAnchor("pet.screenTextToLLM", highlightID: highlightID)

                    Text(l.t("settings.screenTextPrivacy"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)

                    if !settings.showOctopusPet {
                        Text(l.t("settings.petPerceptionOffHint"))
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.secondary)
                    }
                }

                SettingsRowDivider()

                SettingsStatusJumpRow(
                    title: l.t("settings.replySprout"),
                    status: settings.replySproutEnabled
                        ? l.t("settings.statusOn")
                        : l.t("settings.statusOff"),
                    badge: .conditional, l: l
                ) {
                    navigate("ai", "ai.replySprout")
                }
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.petPerception"),
                    badge: .conditional, l: l,
                    anchorID: "section.pet.perception",
                    highlightID: activeHighlightID)
            }
        }
    }
}
