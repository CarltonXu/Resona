import SwiftUI

/// Pet voice presentation: settings section + voice bubble.
/// Kept out of Views/OctopusPet (architecture note 2026-12-25):
/// those files only place these views; all voice UI lives
/// with the voice domain. Fixed-size bubble like every aux
/// variant — no SwiftUI size negotiation.

/// Settings: name (rename = new wake phrase), wake toggle
/// with live status + privacy statement, spoken-reply toggle,
/// model download/import when needed.
struct PetVoiceSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var voice: PetVoiceStore
    @ObservedObject var setup: SetupStore
    /// Settings search/signpost highlight (Settings IA v2).
    var highlightID: String? = nil
    /// Jump to another settings page/item (TTS -> LLM config).
    var navigate: SettingsNavigate? = nil

    @State private var sherpaSpeakerCount = 1
    private static let wakeTimeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt
    }()

    private var l: L10n { settings.l10n }
    private var name: String { voice.petName }

    var body: some View {
        SettingsCard {
            SettingsInputField(
                title: l.t("voice.name"),
                text: $settings.petName,
                prompt: PetNamePolicy.defaultName(isChinese: l.isChinese)
            )
            .settingsAnchor("pet.name", highlightID: highlightID)

            Text(l.tf("voice.nameHint", name, name))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)

            SettingsRowDivider()

            SettingsControlRow(title: l.tf("voice.wakeToggle", name, name)) {
                Toggle("", isOn: $settings.petWakeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .settingsAnchor("pet.wakeEnabled", highlightID: highlightID)

            SettingsRowDivider()

            statusRow

            wakeTestRow
                .settingsAnchor("pet.wakeTest", highlightID: highlightID)

            Text(l.t("voice.privacy"))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)

            if voice.status == .downloadingModel || voice.status == .modelMissing {
                SettingsRowDivider()
                if setup.setupRunning {
                    ProgressView(value: setup.setupProgress)
                    Text(setup.setupStatus)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        Button(l.t("voice.downloadModel")) {
                            setup.runWakeWordSetup()
                        }
                        .buttonStyle(SoftButtonStyle())
                        .settingsAnchor("pet.wakeDownload", highlightID: highlightID)

                        Button(l.t("voice.importModel")) {
                            setup.chooseLocalWakeModelDirectory()
                        }
                        .buttonStyle(SoftButtonStyle())
                        .settingsAnchor("pet.wakeImport", highlightID: highlightID)

                        Toggle(l.t("setup.mirror"), isOn: $setup.setupUseMirror)
                            .toggleStyle(.checkbox)
                            .settingsAnchor("pet.setupMirror", highlightID: highlightID)
                    }
                }
            }

            if voice.status == .libraryMissing {
                SettingsRowDivider()
                HStack {
                    Button(l.t("voice.openEngineSetup")) {
                        setup.openEngineSetup()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .settingsAnchor("pet.openEngineSetup", highlightID: highlightID)
                    Spacer()
                }
            }
        } header: {
            SettingsSectionHeader(
                title: l.tf("voice.section", name),
                badge: .conditional, l: l,
                anchorID: "section.pet.voice",
                highlightID: highlightID,
                fallbackHighlightIDs: [
                    "pet.wakeDownload", "pet.wakeImport",
                    "pet.setupMirror", "pet.openEngineSetup"])
        }

        SettingsCard {
            SettingsControlRow(
                title: l.t("voice.speechToggle"),
                subtitle: l.t("voice.speechHint")
            ) {
                Toggle("", isOn: $settings.petSpeechEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .settingsAnchor("pet.speechEnabled", highlightID: highlightID)

            SettingsRowDivider()

            SettingsControlRow(
                title: l.t("voice.bargeInMode"),
                subtitle: l.t("voice.bargeInHint")
            ) {
                Picker("", selection: $settings.voiceBargeInMode) {
                    Text(l.t("voice.bargeInAuto")).tag(VoiceBargeInMode.auto.rawValue)
                    Text(l.t("voice.bargeInWakeOnly")).tag(VoiceBargeInMode.wakeOnly.rawValue)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }
            .settingsAnchor("pet.bargeInMode", highlightID: highlightID)

            SettingsRowDivider()

            ttsProviderRows

            SettingsRowDivider()

            SettingsStatusJumpRow(
                title: l.t("settings.llmConfigRow"),
                status: settings.translationProvider == "none"
                    ? l.t("settings.statusOff")
                    : l.t("settings.statusOn"),
                badge: .conditional, l: l
            ) {
                navigate?("ai", "ai.provider")
            }

            SettingsRowDivider()

            HStack(spacing: 10) {
                Button(l.tf("voice.talk", name)) {
                    voice.beginVoiceInput()
                }
                .buttonStyle(SoftButtonStyle())
                .settingsAnchor("pet.talk", highlightID: highlightID)

                Button {
                    voice.testSpeechConfiguration(l.tf("voice.testSpeechText", name))
                } label: {
                    HStack(spacing: 6) {
                        if voice.ttsTestRunning {
                            ProgressView().controlSize(.small)
                        }
                        Text(l.t("voice.testSpeech"))
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(voice.ttsTestRunning)
                .settingsAnchor("pet.testSpeech", highlightID: highlightID)

                if let ok = voice.ttsTestSuccess, !voice.ttsTestMessage.isEmpty {
                    Label(voice.ttsTestMessage,
                          systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(ok ? .green : Theme.recordRed)
                        .lineLimit(2)
                }
                Spacer()
            }

            Text(l.tf("voice.gestureHint", name, name))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
        } header: {
            SettingsSectionHeader(
                title: l.t("settings.petSpeech"),
                badge: .conditional, l: l,
                anchorID: "section.pet.speech",
                highlightID: highlightID,
                fallbackHighlightIDs: [
                    "pet.ttsReuseLLM", "pet.ttsBaseURL",
                    "pet.ttsAPIKey", "pet.ttsGroupID",
                    "pet.ttsModel", "pet.ttsVoice",
                    "pet.ttsStyle", "pet.ttsSpeed",
                    "pet.ttsSherpaDir", "pet.ttsSherpaSpeakerID"])
        }
    }

    /// Wake test: live mic level while listening, spotted
    /// hits, and a recheck button — say the name twice and
    /// watch the meter move and the hit count climb. This is
    /// the diagnosis surface for "it never wakes": no meter
    /// movement = mic path dead; meter moves, no hit =
    /// threshold/model; hit climbs = wake works.
    private var wakeTestRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(l.tf("voice.wakeTest", name, name))
                    .font(Theme.TypeScale.toolbarAction)
                PetWakeLevelMeter(meterState: voice.meterState)
                Button(l.t("voice.wakeRecheck")) {
                    voice.recheckWake()
                }
                .controlSize(.small)
            }
            Text(wakeDiagText)
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
        }
    }

    private var wakeDiagText: String {
        var parts = [
            l.tf("voice.wakeDiagFrames", voice.micFramesReceived),
            l.tf("voice.wakeDiagHits", voice.wakeHitCount),
        ]
        if let hit = voice.lastWakeHit {
            parts.append(l.tf("voice.wakeDiagLast",
                              Self.wakeTimeFormatter.string(from: hit.at)))
            // No upstream trigger score exists; tokens +
            // duration + peak level are the tuning proxies.
            if !hit.tokens.isEmpty {
                parts.append(hit.tokens)
            }
            parts.append(l.tf(
                "voice.wakeDiagDetail",
                String(format: "%.2f", hit.durationSeconds),
                Int((hit.peakLevel * 100).rounded())))
        }
        return parts.joined(separator: " · ")
    }

    /// TTS provider choice: system / Xiaomi MiMo / OpenAI-compatible /
    /// ElevenLabs / Alibaba Qwen-TTS / MiniMax / local sherpa VITS.
    @ViewBuilder
    private var ttsProviderRows: some View {
        let activeProvider = TTSProvider.from(settings.ttsProvider)
        SettingsControlRow(title: l.t("voice.ttsProvider")) {
            Picker("", selection: $settings.ttsProvider) {
                Text(l.t("voice.ttsSystem")).tag("system")
                Text(l.t("voice.ttsMiMo")).tag("mimo")
                Text(l.t("voice.ttsOpenAI")).tag("openai")
                Text(l.t("voice.ttsElevenLabs")).tag("elevenlabs")
                Text(l.t("voice.ttsQwen")).tag("qwen")
                Text(l.t("voice.ttsMiniMax")).tag("minimax")
                Text(l.t("voice.ttsSherpa")).tag("sherpa")
            }
            .labelsHidden()
            .frame(maxWidth: 260, alignment: .trailing)
            .onChange(of: settings.ttsProvider) { _, newValue in
                settings.applyTTSPreset(newValue)
                if newValue == TTSProvider.sherpa.rawValue {
                    voice.prewarmTTS()
                }
            }
        }
        .settingsAnchor("pet.ttsProvider", highlightID: highlightID)

        if activeProvider.isRemote {
            if activeProvider.supportsLLMReuse {
                SettingsRowDivider()
                SettingsControlRow(title: l.t("voice.ttsReuseLLM")) {
                    Toggle("", isOn: $settings.ttsReuseLLMConfig)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("pet.ttsReuseLLM", highlightID: highlightID)
            }
            if !activeProvider.supportsLLMReuse || !settings.ttsReuseLLMConfig {
                SettingsRowDivider()
                SettingsInputField(
                    title: l.t("voice.ttsBaseURL"),
                    text: $settings.ttsBaseURL,
                    prompt: activeProvider.defaultBaseURL,
                    monospaced: true
                )
                .settingsAnchor("pet.ttsBaseURL", highlightID: highlightID)

                SettingsRowDivider()
                SettingsSecretField(
                    title: l.t("voice.ttsAPIKey"),
                    text: $settings.ttsAPIKeyInput,
                    prompt: "sk-..."
                )
                .settingsAnchor("pet.ttsAPIKey", highlightID: highlightID)
            }
            if activeProvider == .minimax {
                SettingsRowDivider()
                SettingsInputField(
                    title: l.t("voice.ttsGroupID"),
                    text: $settings.ttsGroupID,
                    prompt: "GroupId (optional)",
                    monospaced: true
                )
                .settingsAnchor("pet.ttsGroupID", highlightID: highlightID)
            }
            SettingsRowDivider()
            SettingsInputField(
                title: l.t("voice.ttsModel"),
                text: $settings.ttsModel,
                prompt: activeProvider.defaultModel,
                monospaced: true
            )
            .settingsAnchor("pet.ttsModel", highlightID: highlightID)

            SettingsRowDivider()
            SettingsInputField(
                title: l.t("voice.ttsVoice"),
                text: $settings.ttsVoice,
                prompt: activeProvider.defaultVoice,
                monospaced: true
            )
            .settingsAnchor("pet.ttsVoice", highlightID: highlightID)

            if !activeProvider.presetVoices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(l.t("voice.ttsPresetVoices"))
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                        ForEach(activeProvider.presetVoices, id: \.self) { preset in
                            let selected = settings.ttsVoice == preset
                            Button(preset) {
                                settings.ttsVoice = preset
                            }
                            .buttonStyle(.plain)
                            .font(selected ? Theme.TypeScale.metaCaptionSemibold : Theme.TypeScale.metaCaptionMedium)
                            .foregroundStyle(selected ? .white : Theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                selected ? Theme.accent : Theme.accentTint,
                                in: Capsule()
                            )
                        }
                    }
                }
                .padding(.leading, 166)
            }
            if activeProvider == .mimo || activeProvider == .openai {
                SettingsRowDivider()
                SettingsInputField(
                    title: l.t("voice.ttsStyleInstruction"),
                    text: $settings.ttsStyleInstruction,
                    prompt: l.t("voice.ttsStylePrompt")
                )
                .settingsAnchor("pet.ttsStyle", highlightID: highlightID)
            }
            Text(ttsProviderHint(for: activeProvider))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
        }
        if activeProvider == .openai || activeProvider == .elevenlabs || activeProvider == .minimax || activeProvider == .sherpa {
            SettingsRowDivider()
            HStack(spacing: 14) {
                Text(l.t("voice.ttsSpeed"))
                    .font(Theme.TypeScale.listRowRegular)
                    .frame(width: 152, alignment: .leading)
                Slider(value: $settings.ttsSpeed, in: 0.7...1.5, step: 0.05)
                Text("\(settings.ttsSpeed, specifier: "%.2g")×")
                    .font(Theme.TypeScale.uiControlMono.weight(.regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
            .settingsAnchor("pet.ttsSpeed", highlightID: highlightID)
        }
        if activeProvider == .sherpa {
            SettingsRowDivider()
            sherpaPresetSection

            SettingsRowDivider()
            SettingsControlRow(
                title: l.t("voice.ttsSherpaSpeakerID"),
                subtitle: sherpaSpeakerCount > 1
                    ? l.tf("voice.ttsSherpaSpeakerRange", sherpaSpeakerCount)
                    : l.t("voice.ttsSherpaSingleSpeaker")
            ) {
                HStack(spacing: 8) {
                    Text("#\(settings.ttsSherpaSpeakerID)")
                        .font(Theme.TypeScale.uiControlMono)
                        .frame(minWidth: 36, alignment: .trailing)
                    Stepper(
                        "",
                        value: $settings.ttsSherpaSpeakerID,
                        in: 0...max(0, sherpaSpeakerCount - 1)
                    )
                    .labelsHidden()
                    .disabled(sherpaSpeakerCount <= 1)
                }
            }
            .settingsAnchor("pet.ttsSherpaSpeakerID", highlightID: highlightID)
            .task(id: settings.ttsSherpaModelDir) {
                sherpaSpeakerCount = await SherpaTTSEngine.speakerCountHintAsync(in: settings.ttsSherpaModelDir)
            }

            SettingsRowDivider()
            SettingsPathField(
                title: l.t("voice.ttsSherpaDir"),
                path: $settings.ttsSherpaModelDir,
                placeholder: "/path/to/vits-model-folder",
                chooseFiles: false,
                chooseDirectories: true,
                chooseButtonTitle: l.t("action.choose")
            )
            .settingsAnchor("pet.ttsSherpaDir", highlightID: highlightID)
            sherpaModelStatusRow
            Text(l.t("voice.ttsSherpaSetupSteps"))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sherpaPresetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(l.t("voice.ttsSherpaPresetsTitle"))
                    .font(Theme.TypeScale.listTitleSemibold)
                Spacer()
                Toggle(l.t("setup.mirror"), isOn: $setup.setupUseMirror)
                    .toggleStyle(.checkbox)
                    .font(Theme.TypeScale.toolbarActionRegular)
            }

            ForEach(SherpaTTSPreset.allCases) { preset in
                let installed = setup.isSherpaTTSInstalled(preset)
                let selected = URL(fileURLWithPath: settings.ttsSherpaModelDir).standardizedFileURL
                    == setup.sherpaTTSDirectory(for: preset).standardizedFileURL
                let isThisDownloading: Bool = {
                    if case .running(.sherpaTTS(let id)) = setup.phase {
                        return id == preset.rawValue
                    }
                    return false
                }()

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(l.t(preset.titleKey))
                                .font(Theme.TypeScale.listTitleSemibold)
                            Text(preset.sizeLabel)
                                .font(Theme.TypeScale.metaMono)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Theme.subtleFill, in: Capsule())
                        }
                        Text(l.t(preset.descKey))
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    if isThisDownloading {
                        ProgressView(value: setup.setupProgress)
                            .frame(width: 72)
                        Button(l.t("update.cancel")) {
                            setup.cancelEngineSetup()
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    } else if selected && installed {
                        Label(l.t("voice.ttsSherpaInUse"), systemImage: "checkmark.circle.fill")
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(.green)
                    } else if installed {
                        Button(l.t("voice.ttsSherpaUse")) {
                            setup.selectSherpaTTSPreset(preset)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    } else {
                        Button(l.t("voice.ttsSherpaDownload")) {
                            setup.runSherpaTTSSetup(preset: preset)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                        .disabled(setup.setupRunning)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    (selected && installed) ? Theme.accentTint : Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke((selected && installed) ? Theme.accentBorder : Theme.hairline, lineWidth: 1)
                )
            }

            if case .running(.sherpaTTS) = setup.phase {
                Text(setup.setupStatus + (setup.setupDetail.isEmpty ? "" : " · \(setup.setupDetail)"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
            } else if case .failed = setup.phase, !setup.setupStatus.isEmpty {
                Text(setup.setupStatus)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(Theme.recordRed)
            }
        }
    }

    @ViewBuilder
    private var sherpaModelStatusRow: some View {
        let dir = settings.ttsSherpaModelDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dir.isEmpty {
            if let files = SherpaTTSEngine.modelFiles(in: dir) {
                let modelName = URL(fileURLWithPath: files.model).lastPathComponent
                let extras = [
                    files.lexicon != nil ? "lexicon.txt" : nil,
                    files.dataDir != nil ? "espeak-ng-data/" : nil,
                    files.dictDir != nil ? "dict/" : nil,
                    files.ruleFsts != nil ? "fst" : nil,
                ].compactMap { $0 }.joined(separator: ", ")
                let summary = extras.isEmpty
                    ? "\(modelName), tokens.txt"
                    : "\(modelName), tokens.txt, \(extras)"
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.green)
                    Text(l.t("voice.ttsSherpaReadyPrefix") + summary)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                let issue = SherpaTTSEngine.diagnoseMissingFiles(in: dir)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.orange)
                    Text(l.tf("voice.ttsSherpaMissingFiles", issue))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func ttsProviderHint(for provider: TTSProvider) -> String {
        switch provider {
        case .mimo: return l.t("voice.ttsMiMoHint")
        case .elevenlabs: return l.t("voice.ttsElevenLabsHint")
        case .qwen: return l.t("voice.ttsQwenHint")
        case .minimax: return l.t("voice.ttsMiniMaxHint")
        default: return l.t("voice.ttsOpenAIHint")
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
            Text(statusText)
                .font(Theme.TypeScale.toolbarAction)
                .foregroundStyle(.secondary)
        }
    }

    private var statusIcon: String {
        switch voice.status {
        case .listening: return "ear.fill"
        case .off, .waitingOnboarding: return "ear.badge.xmark"
        case .downloadingModel: return "arrow.down.circle"
        case .modelMissing, .libraryMissing,
             .unsupportedName, .nameTooShort, .micDenied,
             .micUnavailable:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch voice.status {
        case .listening: return .green
        case .off, .waitingOnboarding: return .secondary
        case .downloadingModel: return .accentColor
        case .modelMissing, .libraryMissing,
             .unsupportedName, .nameTooShort, .micDenied,
             .micUnavailable:
            return .orange
        }
    }

    private var statusText: String {
        switch voice.status {
        case .off:
            return l.t("voice.statusOff")
        case .waitingOnboarding:
            return l.t("voice.statusWaiting")
        case .listening:
            return l.tf("voice.statusListening", name, name)
        case .downloadingModel:
            return l.t("voice.statusDownloading")
        case .modelMissing:
            return l.t("voice.statusModelMissing")
        case .libraryMissing:
            return l.t("voice.statusLibMissing")
        case .unsupportedName:
            return l.tf("voice.statusUnsupported", name)
        case .nameTooShort:
            return l.t("voice.statusNameTooShort")
        case .micDenied:
            return l.t("voice.statusMicDenied")
        case .micUnavailable:
            return l.t("voice.statusMicUnavailable")
        }
    }
}

/// Aux-panel voice bubble (Tako `ListeningView` + `VoiceMeter` style):
/// Adaptive 5-bar waveform, up to 5-line tail-clipped live transcript, and
/// crisp cancel hint while listening; spoken status / barge-in banner when speaking.
struct PetVoiceBubbleView: View {
    @ObservedObject var voice: PetVoiceStore
    @ObservedObject var settings: AppSettings

    private var l: L10n { settings.l10n }
    private var cardSize: CGSize {
        let size = voice.isCommandListening
            ? PetAuxContentSize.voiceListening
            : PetAuxContentSize.bubble
        let m = PetAuxGeometry.shadowMargin * 2
        return CGSize(width: size.width - m, height: size.height - m)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                if voice.isCommandListening {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 8, height: 8)
                } else {
                    Image(systemName: voice.isSpeaking ? "speaker.wave.2.fill" : "sparkles")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Theme.accent, in: Circle())
                }
                Text(voice.isCommandListening ? l.t("voice.listeningTitle") : voice.petName)
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if voice.continuousVoiceMode {
                    Text(voice.isSpeaking ? l.t("voice.bargeInTip") : l.t("voice.continuousToggle"))
                        .font(Theme.TypeScale.microBadge)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if voice.isCommandListening {
                    Button {
                        voice.cancelVoiceInput()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(.quaternary.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(l.t("voice.cancel"))
                } else if voice.isSpeaking {
                    Button {
                        voice.interruptSpeech()
                    } label: {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(.quaternary.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(l.t("voice.stopSpeaking"))
                }
            }

            if voice.isCommandListening {
                HStack(alignment: .center, spacing: 10) {
                    PetVoiceBarsWaveform(meterState: voice.meterState)
                    let transcript = PetVoiceTranscriptClipper.tailDisplay(
                        voice.partialText.isEmpty ? (voice.bubbleText ?? "") : voice.partialText,
                        maxChars: 110
                    )
                    Text(transcript)
                        .font(Theme.TypeScale.uiControl)
                        .lineSpacing(2.5)
                        .foregroundStyle(voice.partialText.isEmpty ? .secondary : .primary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity, alignment: .center)

                Text(l.t("voice.listeningHint"))
                    .font(Theme.TypeScale.metaCaptionMedium)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else {
                Text(voice.bubbleText ?? (voice.isSpeaking ? l.t("voice.speakingHint") : ""))
                    .font(Theme.TypeScale.uiControl)
                    .lineSpacing(2.5)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: cardSize.width, height: cardSize.height, alignment: .topLeading)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14,
                                  style: .continuous)
            .stroke(voice.isCommandListening ? Theme.accent.opacity(0.45) : Theme.accentBorder,
                    lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
        .contentShape(Rectangle())
        .onTapGesture {
            if voice.isCommandListening {
                voice.cancelVoiceInput()
            } else if voice.isSpeaking {
                voice.interruptSpeech()
            }
        }
    }
}

private struct PetWakeLevelMeter: View {
    @ObservedObject var meterState: PetVoiceMeterState

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule().fill(Color.green)
                    .frame(width: geo.size.width * min(1, meterState.wakeLevel))
            }
        }
        .frame(width: 110, height: 6)
    }
}

struct PetVoiceCursorBadge: View {
    let state: VoiceCursorState
    let meterState: PetVoiceMeterState
    let language: L10n

    var body: some View {
        HStack(spacing: 7) {
            switch state {
            case .listening, .transcript:
                PetVoiceBarsWaveform(meterState: meterState)
                    .scaleEffect(0.58)
                    .frame(width: 20, height: 18)
            case .speaking:
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.cyan)
            case .micUnavailable:
                Image(systemName: "mic.slash.fill").foregroundStyle(.orange)
            case .processing, .preparing:
                ProgressView().controlSize(.small)
            case .hidden:
                EmptyView()
            }
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: 220, alignment: .leading)
        }
        .fixedSize()
        .padding(.horizontal, 11)
        .frame(height: 32)
        .foregroundStyle(.white)
        .background(Color.black.opacity(0.84), in: Capsule())
        .overlay(Capsule().strokeBorder(.cyan.opacity(0.45)))
        .environment(\.colorScheme, .dark)
    }

    private var label: String {
        switch state {
        case .hidden: return ""
        case .listening: return language.t("voice.cursorListening")
        case .transcript(let text): return text
        case .speaking: return language.t("voice.cursorSpeaking")
        case .processing: return language.t("askPet.thinking")
        case .preparing: return language.t("voice.cursorPreparing")
        case .micUnavailable: return language.t("voice.cursorMicUnavailable")
        }
    }
}

/// Adaptive 5-bar waveform driven by isolated `PetVoiceMeterState`.
private struct PetVoiceBarsWaveform: View {
    @ObservedObject var meterState: PetVoiceMeterState

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(0..<min(5, meterState.voiceBars.count), id: \.self) { index in
                let val = meterState.voiceBars[index]
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 4, height: 6 + 22 * CGFloat(val))
            }
        }
        .frame(width: 34, height: 30, alignment: .center)
        .animation(.easeOut(duration: 0.08), value: meterState.voiceBars)
    }
}
