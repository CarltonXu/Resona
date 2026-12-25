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

    private var l: L10n { settings.l10n }
    private var name: String { voice.petName }

    var body: some View {
        Section {
            HStack {
                Text(l.t("voice.name"))
                TextField(
                    PetNamePolicy.defaultName(
                        isChinese: l.isChinese),
                    text: $settings.petName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
            }
            .settingsAnchor("pet.name", highlightID: highlightID)
            Text(l.tf("voice.nameHint", name, name))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(l.tf("voice.wakeToggle", name, name),
                   isOn: $settings.petWakeEnabled)
                .settingsAnchor("pet.wakeEnabled",
                                highlightID: highlightID)
            statusRow
            wakeTestRow
                .settingsAnchor("pet.wakeTest",
                                highlightID: highlightID)
            Text(l.t("voice.privacy"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if voice.status == .downloadingModel
                || voice.status == .modelMissing {
                if setup.setupRunning {
                    ProgressView(value: setup.setupProgress)
                    Text(setup.setupStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Button(l.t("voice.downloadModel")) {
                            setup.runWakeWordSetup()
                        }
                        .settingsAnchor("pet.wakeDownload",
                                        highlightID: highlightID)
                        Button(l.t("voice.importModel")) {
                            setup.chooseLocalWakeModelDirectory()
                        }
                        .settingsAnchor("pet.wakeImport",
                                        highlightID: highlightID)
                        Toggle(l.t("setup.mirror"),
                               isOn: $setup.setupUseMirror)
                            .toggleStyle(.checkbox)
                            .settingsAnchor("pet.setupMirror",
                                            highlightID: highlightID)
                    }
                }
            }
            if voice.status == .libraryMissing {
                Button(l.t("voice.openEngineSetup")) {
                    setup.openEngineSetup()
                }
                .settingsAnchor("pet.openEngineSetup",
                                highlightID: highlightID)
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
        Section {
            Toggle(l.t("voice.speechToggle"),
                   isOn: $settings.petSpeechEnabled)
                .settingsAnchor("pet.speechEnabled",
                                highlightID: highlightID)
            Text(l.t("voice.speechHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
            ttsProviderRows
            // Signpost: cloud TTS can reuse the LLM service
            // configured on the AI page.
            SettingsStatusJumpRow(
                title: l.t("settings.llmConfigRow"),
                status: settings.translationProvider == "none"
                    ? l.t("settings.statusOff")
                    : l.t("settings.statusOn"),
                badge: .conditional, l: l) {
                navigate?("ai", "ai.provider")
            }
            HStack {
                Button(l.tf("voice.talk", name)) {
                    voice.beginVoiceInput()
                }
                .settingsAnchor("pet.talk", highlightID: highlightID)
                Button(l.t("voice.testSpeech")) {
                    voice.showFeedback(
                        l.tf("voice.testSpeechText", name))
                }
                .settingsAnchor("pet.testSpeech",
                                highlightID: highlightID)
            }
            Text(l.tf("voice.gestureHint", name, name))
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            SettingsSectionHeader(
                title: l.t("settings.petSpeech"),
                badge: .conditional, l: l,
                anchorID: "section.pet.speech",
                highlightID: highlightID,
                fallbackHighlightIDs: [
                    "pet.ttsReuseLLM", "pet.ttsBaseURL",
                    "pet.ttsAPIKey", "pet.ttsModel",
                    "pet.ttsVoice", "pet.ttsSherpaDir"])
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
                    .font(.caption.weight(.medium))
                levelMeter
                Button(l.t("voice.wakeRecheck")) {
                    voice.recheckWake()
                }
                .controlSize(.small)
            }
            Text(wakeDiagText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var levelMeter: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule().fill(Color.green)
                    .frame(width: geo.size.width
                           * min(1, voice.wakeLevel))
            }
        }
        .frame(width: 110, height: 6)
    }

    private var wakeDiagText: String {
        var parts = [
            l.tf("voice.wakeDiagFrames", voice.micFramesReceived),
            l.tf("voice.wakeDiagHits", voice.wakeHitCount),
        ]
        if let hit = voice.lastWakeHit {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            parts.append(l.tf("voice.wakeDiagLast",
                              fmt.string(from: hit.at)))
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

    /// TTS provider choice: system / OpenAI-compatible /
    /// local sherpa VITS. Keys go to the Keychain via
    /// AppSettings; failure falls back to system voice.
    @ViewBuilder
    private var ttsProviderRows: some View {
        Picker(l.t("voice.ttsProvider"),
               selection: $settings.ttsProvider) {
            Text(l.t("voice.ttsSystem")).tag("system")
            Text(l.t("voice.ttsOpenAI")).tag("openai")
            Text(l.t("voice.ttsSherpa")).tag("sherpa")
        }
        .pickerStyle(.segmented)
        .settingsAnchor("pet.ttsProvider", highlightID: highlightID)
        if settings.ttsProvider == "openai" {
            Toggle(l.t("voice.ttsReuseLLM"),
                   isOn: $settings.ttsReuseLLMConfig)
                .settingsAnchor("pet.ttsReuseLLM",
                                highlightID: highlightID)
            if !settings.ttsReuseLLMConfig {
                TextField(l.t("voice.ttsBaseURL"),
                          text: $settings.ttsBaseURL,
                          prompt: Text("https://api.openai.com/v1"))
                    .textFieldStyle(.roundedBorder)
                    .settingsAnchor("pet.ttsBaseURL",
                                    highlightID: highlightID)
                SecureField(l.t("voice.ttsAPIKey"),
                            text: $settings.ttsAPIKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .settingsAnchor("pet.ttsAPIKey",
                                    highlightID: highlightID)
            }
            HStack {
                TextField(l.t("voice.ttsModel"),
                          text: $settings.ttsModel)
                    .textFieldStyle(.roundedBorder)
                    .settingsAnchor("pet.ttsModel",
                                    highlightID: highlightID)
                TextField(l.t("voice.ttsVoice"),
                          text: $settings.ttsVoice)
                    .textFieldStyle(.roundedBorder)
                    .settingsAnchor("pet.ttsVoice",
                                    highlightID: highlightID)
            }
            Text(l.t("voice.ttsOpenAIHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if settings.ttsProvider == "sherpa" {
            TextField(l.t("voice.ttsSherpaDir"),
                      text: $settings.ttsSherpaModelDir)
                .textFieldStyle(.roundedBorder)
                .settingsAnchor("pet.ttsSherpaDir",
                                highlightID: highlightID)
            Text(l.t("voice.ttsSherpaHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
            Text(statusText)
                .font(.caption.weight(.medium))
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

/// Aux-panel voice bubble: listening waveform + partial text
/// + cancel while the command window is open; otherwise the
/// feedback/answer text, in sync with the spoken reply.
struct PetVoiceBubbleView: View {
    @ObservedObject var voice: PetVoiceStore
    @ObservedObject var settings: AppSettings

    private var l: L10n { settings.l10n }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: voice.isCommandListening
                  ? "waveform" : "sparkles")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Theme.accent, in: Circle())
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(voice.petName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if voice.isCommandListening {
                    waveform
                    Text(voice.partialText.isEmpty
                         ? (voice.bubbleText ?? "")
                         : voice.partialText)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                } else {
                    Text(voice.bubbleText ?? "")
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            if voice.isCommandListening {
                Button {
                    voice.cancelVoiceInput()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(l.t("voice.cancel"))
            } else if voice.isSpeaking {
                Button {
                    voice.interruptSpeech()
                } label: {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(l.t("voice.stopSpeaking"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: CGFloat(PetAuxContentSize.cardWidth),
               height: 84, alignment: .topLeading)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12,
                                  style: .continuous)
            .stroke(Theme.accentBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
    }

    /// Five bars driven by the live mic level.
    private var waveform: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { index in
                let scale = [0.5, 0.8, 1.0, 0.8, 0.5][index]
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 4,
                           height: 4 + 14 * voice.level * scale)
            }
        }
        .frame(height: 18, alignment: .center)
        .animation(.linear(duration: 0.08), value: voice.level)
    }
}
