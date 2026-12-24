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

    private var l: L10n { settings.l10n }
    private var name: String { voice.petName }

    var body: some View {
        Section(l.tf("voice.section", name)) {
            HStack {
                Text(l.t("voice.name"))
                TextField(
                    PetNamePolicy.defaultName(
                        isChinese: l.isChinese),
                    text: $settings.petName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
            }
            Text(l.tf("voice.nameHint", name, name))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(l.tf("voice.wakeToggle", name, name),
                   isOn: $settings.petWakeEnabled)
            statusRow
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
                        Button(l.t("voice.importModel")) {
                            setup.chooseLocalWakeModelDirectory()
                        }
                        Toggle(l.t("setup.mirror"),
                               isOn: $setup.setupUseMirror)
                            .toggleStyle(.checkbox)
                    }
                }
            }
            if voice.status == .libraryMissing {
                Button(l.t("voice.openEngineSetup")) {
                    setup.openEngineSetup()
                }
            }
            Toggle(l.t("voice.speechToggle"),
                   isOn: $settings.petSpeechEnabled)
            Text(l.t("voice.speechHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button(l.tf("voice.talk", name)) {
                    voice.beginVoiceInput()
                }
                Button(l.t("voice.testSpeech")) {
                    voice.showFeedback(
                        l.tf("voice.testSpeechText", name))
                }
            }
            Text(l.tf("voice.gestureHint", name, name))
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
             .unsupportedName, .nameTooShort, .micDenied:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch voice.status {
        case .listening: return .green
        case .off, .waitingOnboarding: return .secondary
        case .downloadingModel: return .accentColor
        case .modelMissing, .libraryMissing,
             .unsupportedName, .nameTooShort, .micDenied:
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
