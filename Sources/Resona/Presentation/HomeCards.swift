import SwiftUI

/// Ready-state workspace overview shown when no recording is selected
/// and no session is active, replacing an empty "0 segments" transcript box.
struct HomeOverviewCard: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var setup: SetupStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.accentTint)
                        .frame(width: 34, height: 34)
                    Image(systemName: "sparkles")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
                Text(l.t("home.tipsTitle"))
                    .font(.headline)
                if library.weeklyRecordingCount > 0 {
                    Text(l.tf("home.weeklyCount", library.weeklyRecordingCount))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accentTint, in: Capsule())
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach(settings.memoHotKeyTokens, id: \.self) { token in
                        Text(token)
                            .font(.caption2.monospaced().weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Theme.subtleFill,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                    }
                }
            }

            HStack(alignment: .top, spacing: 12) {
                tipTile(
                    icon: "mic.fill",
                    color: Theme.accent,
                    title: l.t("home.modeRecording"),
                    detail: l.t("home.tipMeeting")
                )
                tipTile(
                    icon: "waveform.badge.mic",
                    color: Theme.memoAccent,
                    title: l.t("home.modeMemo"),
                    detail: l.t("home.tipMemo")
                )
                Button {
                    session.chooseAndImportMedia()
                } label: {
                    tipTile(
                        icon: "square.and.arrow.down.fill",
                        color: Theme.accentSecondary,
                        title: l.t("home.modeImport"),
                        detail: l.t("home.tipImport")
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(session.isActive || session.isFinalizing || session.isImportingMedia || !setup.engineReady)
            }
            .fixedSize(horizontal: false, vertical: true)

            if !library.recentSprouts.isEmpty {
                Divider().opacity(0.55)
                VStack(alignment: .leading, spacing: 8) {
                    Text(l.t("home.sproutsTitle"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(library.recentSprouts.enumerated()), id: \.offset) { _, sprout in
                        Button {
                            library.select(id: sprout.recordingID)
                            appState.insightExpanded = true
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: sprout.isTodo ? "checkmark.square" : "sparkle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(sprout.isTodo ? Theme.accent : .orange)
                                RichMarkdownView.inlineText(sprout.text)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background((sprout.isTodo ? Theme.accent : Color.orange).opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
            }

            if !intelligence.isConfigured {
                SettingsLink {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                        Text(l.t("home.setupAIHint"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.accent)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Theme.accentTint,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Theme.accentBorder, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }

            if !library.recordings.isEmpty {
                Divider().opacity(0.55)
                VStack(alignment: .leading, spacing: 8) {
                    Text(l.t("home.recentTitle"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(library.recordings.prefix(3)) { rec in
                        let color = rec.kind.accentColor
                        Button {
                            library.select(id: rec.id)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: rec.kind.systemImage)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(color)
                                    .frame(width: 24, height: 24)
                                    .background(color.opacity(0.12),
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text(rec.title)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Theme.subtleFill,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private func tipTile(icon: String, color: Color, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }
}

/// Top status card: primary record trigger, resonance wave, live levels
/// and restrained preference chips.
struct StatusCard: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var setup: SetupStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                recordButton

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(session.isRecording ? Theme.recordRed
                                  : (session.isPaused ? Color.orange
                                     : (setup.engineReady ? Color.green : Color.orange)))
                            .frame(width: 8, height: 8)
                        Text(statusTitle)
                            .font(.title3.weight(.semibold))
                        if !session.isActive {
                            HStack(spacing: 2) {
                                modeIconButton(
                                    kind: .meeting,
                                    systemImage: "mic.fill",
                                    color: Theme.accent,
                                    helpText: l.t("library.meeting"),
                                    disabled: false
                                )
                                modeIconButton(
                                    kind: .memo,
                                    systemImage: "waveform.badge.mic",
                                    color: Theme.memoAccent,
                                    helpText: setup.hasMicrophoneDevice
                                        ? l.t("library.memo")
                                        : l.t("error.noMicDevice"),
                                    disabled: !setup.hasMicrophoneDevice
                                )
                            }
                            .padding(2.5)
                            .background(Theme.subtleFill, in: Capsule())
                            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                        }
                        if session.isActive {
                            LiveElapsedText(meter: session.meter)
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Theme.subtleFill, in: Capsule())
                        }
                    }

                    HStack(spacing: 12) {
                        LiveResonanceWave(
                            meter: session.meter,
                            active: session.isRecording
                        )
                        .frame(minWidth: 68, maxWidth: 120, minHeight: 24, maxHeight: 24)

                        HStack(spacing: 8) {
                            sourcePill(
                                title: l.t("session.meetingSound"),
                                iconOn: "speaker.wave.2.fill",
                                iconOff: "speaker.slash.fill",
                                color: Theme.accent,
                                meter: session.meter,
                                isSystem: true,
                                isOn: settings.captureSystem,
                                disabled: session.isActive
                            ) {
                                settings.captureSystem.toggle()
                            }

                            sourcePill(
                                title: l.t("session.myMic"),
                                iconOn: "mic.fill",
                                iconOff: "mic.slash.fill",
                                color: Theme.memoAccent,
                                meter: session.meter,
                                isSystem: false,
                                isOn: settings.captureMic && setup.hasMicrophoneDevice,
                                disabled: session.isActive || !setup.hasMicrophoneDevice
                            ) {
                                settings.captureMic.toggle()
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Text(appState.translationStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if intelligence.isConfigured && (!session.isActive || session.currentKind == .meeting) {
                            Button {
                                session.sessionTranslateEnabled.toggle()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: session.sessionTranslateEnabled
                                          ? "character.bubble.fill" : "character.bubble")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(l.t("session.liveTranslate"))
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(session.sessionTranslateEnabled ? Theme.accent : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    session.sessionTranslateEnabled ? Theme.accentTint : Theme.subtleFill,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        session.sessionTranslateEnabled ? Theme.accentBorder : Theme.hairline,
                                        lineWidth: 1
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()

                            if session.sessionTranslateEnabled {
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
                                .controlSize(.small)
                                .frame(maxWidth: 145)
                            }
                        }
                    }
                }

                Spacer()

                if session.isActive {
                    HStack(spacing: 8) {
                        if setup.hasMicrophoneDevice && intelligence.isConfigured {
                            Button {
                                session.toggleWhisperCopilot()
                            } label: {
                                Label(
                                    session.isWhisperListening
                                        ? l.t("copilot.listening")
                                        : l.t("copilot.whisper"),
                                    systemImage: session.isWhisperListening
                                        ? "waveform.circle.fill" : "sparkles"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(session.isWhisperListening ? Theme.memoAccent : Theme.accent)
                        }

                        Button {
                            session.togglePause()
                        } label: {
                            Label(session.isPaused ? l.t("session.resume")
                                                     : l.t("session.pause"),
                                  systemImage: session.isPaused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(SoftButtonStyle())

                        Button {
                            session.stop()
                        } label: {
                            Label(l.t("session.stop"), systemImage: "stop.fill")
                        }
                        .buttonStyle(SoftButtonStyle(destructive: true))
                    }
                }
            }

            if !setup.engineReady {
                HStack(spacing: 8) {
                    Image(systemName: "cpu.fill")
                        .foregroundStyle(.orange)
                    Text(l.t("status.noModelBanner"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.t("status.chooseModelDir")) {
                        setup.chooseLocalModelDirectory()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)

                    Button(l.t("status.downloadModel")) {
                        setup.openEngineSetup()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            if !setup.hasMicrophoneDevice {
                HStack(spacing: 8) {
                    Image(systemName: "mic.slash.fill")
                        .foregroundStyle(.orange)
                    Text(l.t("status.noMicBanner"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else if setup.micPermissionDenied {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.orange)
                    Text(l.t("mic.deniedBanner"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.t("mic.openSettings")) {
                        setup.openMicrophonePrivacySettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .padding(18)
        .background(
            session.isActive ? AnyShapeStyle(Theme.subtleAccentGradient)
                              : AnyShapeStyle(Theme.surface),
            in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .stroke(session.isActive ? Theme.accentBorder : Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.045), radius: 8, y: 2)
    }

    private var statusTitle: String {
        if session.isActive {
            return "\(session.currentKind.displayName(l)) · \(session.state.label(l))"
        }
        if case .error = session.state {
            return session.state.label(l)
        }
        return setup.engineReady ? l.t("status.readyTitle") : l.t("status.engineNotReady")
    }

    private func sourcePill(
        title: String,
        iconOn: String,
        iconOff: String,
        color: Color,
        meter: LiveMeterState,
        isSystem: Bool,
        isOn: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isOn ? iconOn : iconOff)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isOn ? color : .secondary)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isOn ? .primary : .secondary)
                    .lineLimit(1)
                LiveLevelBars(meter: meter, isSystem: isSystem, isOn: isOn, color: color)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isOn ? color.opacity(0.11) : Theme.subtleFill, in: Capsule())
            .overlay(
                Capsule().stroke(isOn ? color.opacity(0.32) : Theme.hairline, lineWidth: 1)
            )
            .fixedSize()
            .opacity(disabled && !isOn ? 0.55 : 1.0)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(disabled)
    }

    private func modeIconButton(
        kind: RecordingKind,
        systemImage: String,
        color: Color,
        helpText: String,
        disabled: Bool
    ) -> some View {
        let selected = session.currentKind == kind
        return Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                session.currentKind = kind
            }
        } label: {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? color : .secondary)
                .frame(width: 26, height: 22)
                .background(selected ? Theme.surface : Color.clear, in: Capsule())
                .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1.0)
        .help(helpText)
    }

    private var recordButton: some View {
        let isMemo = session.currentKind == .memo
        return RecordTriggerButton(
            isActive: session.isActive,
            isRecording: session.isRecording,
            iconName: isMemo ? "waveform.badge.mic" : "mic.fill",
            baseColor: isMemo ? Theme.memoAccent : Theme.accent,
            gradient: isMemo
                ? LinearGradient(
                    colors: [Theme.memoAccent, Theme.accent],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                : Theme.accentGradient,
            helpText: session.isActive
                ? l.t("session.stop")
                : (isMemo ? l.t("session.startMemo") : l.t("session.startMeeting"))
        ) {
            session.toggle(kind: session.currentKind)
        }
    }
}
