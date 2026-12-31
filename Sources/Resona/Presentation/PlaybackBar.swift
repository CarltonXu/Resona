import SwiftUI

/// Unified recording header + sleek 2-row media player for the selected
/// historical recording.
struct PlaybackBar: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var library: LibraryStore
    let recording: Recording
    @ObservedObject var player: PlaybackController
    var filteredSpeakerName: String? = nil
    var onClearSpeakerFilter: (() -> Void)? = nil

    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @State private var isHoveringTitle = false

    @State private var isEditingSummary = false
    @State private var summaryDraft = ""
    @FocusState private var summaryFocused: Bool
    @State private var isHoveringSummary = false

    private var l: L10n { settings.l10n }
    private var kindColor: Color {
        recording.kind.accentColor
    }

    private func beginTitleEdit() {
        titleDraft = recording.title
        isEditingTitle = true
        titleFocused = true
    }

    private func commitTitleEdit() {
        guard isEditingTitle else { return }
        isEditingTitle = false
        library.updateRecordingDetails(recording, title: titleDraft, summary: nil)
    }

    private func beginSummaryEdit() {
        summaryDraft = recording.summary ?? ""
        isEditingSummary = true
        summaryFocused = true
    }

    private func commitSummaryEdit() {
        guard isEditingSummary else { return }
        isEditingSummary = false
        library.updateRecordingDetails(recording, title: nil, summary: summaryDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Row 1: Recording Title + Kind Badge + Quick Actions + Transport
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(kindColor.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: recording.kind.systemImage)
                        .font(Theme.TypeScale.docH1)
                        .foregroundStyle(kindColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        if isEditingTitle {
                            TextField(l.t("action.rename"), text: $titleDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(Theme.TypeScale.pageTitle)
                                .focused($titleFocused)
                                .onSubmit { commitTitleEdit() }
                                .onExitCommand { isEditingTitle = false }
                                .onChange(of: titleFocused) { _, focused in
                                    if !focused && isEditingTitle {
                                        commitTitleEdit()
                                    }
                                }
                                .frame(minWidth: 180, maxWidth: 420)
                        } else {
                            HStack(spacing: 5) {
                                Text(recording.title)
                                    .font(Theme.TypeScale.pageTitle)
                                    .lineLimit(1)
                                if isHoveringTitle {
                                    Image(systemName: "pencil")
                                        .font(Theme.TypeScale.metaCaption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                isHoveringTitle ? Theme.subtleFill : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .contentShape(Rectangle())
                            .onHover { isHoveringTitle = $0 }
                            .onTapGesture(count: 2) { beginTitleEdit() }
                            .help(l.t("playback.doubleClickEditTitle"))
                        }
                        Text(recording.kind.displayName(l))
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .foregroundStyle(kindColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(kindColor.opacity(0.12), in: Capsule())
                    }
                    HStack(spacing: 10) {
                        Label(Self.formattedDate(recording.startedAt), systemImage: "calendar")
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.secondary)
                        if let source = recording.sourceContext,
                           !source.sourceLabel.isEmpty {
                            Label(l.tf("attach.source", source.sourceLabel),
                                  systemImage: "eye")
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if player.isPlaying {
                            ResonanceWave(level: 0.6, active: true, color: kindColor)
                                .frame(width: 48, height: 14)
                        }
                    }
                    if isEditingSummary {
                        HStack(spacing: 6) {
                            TextField(l.t("playback.descriptionPlaceholder"),
                                      text: $summaryDraft,
                                      axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .lineLimit(1...3)
                                .focused($summaryFocused)
                                .onSubmit { commitSummaryEdit() }
                                .onExitCommand { isEditingSummary = false }
                                .onChange(of: summaryFocused) { _, focused in
                                    if !focused && isEditingSummary {
                                        commitSummaryEdit()
                                    }
                                }
                            Button {
                                commitSummaryEdit()
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)
                            Button {
                                isEditingSummary = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: 520)
                    } else {
                        let hasSummary = recording.summary?.isEmpty == false
                        HStack(spacing: 4) {
                            Text(hasSummary
                                 ? (recording.summary ?? "")
                                 : l.t("playback.addDescription"))
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(hasSummary ? .secondary : .tertiary)
                                .lineLimit(2)
                            if isHoveringSummary {
                                Image(systemName: "pencil")
                                    .font(Theme.TypeScale.metaCaption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            isHoveringSummary ? Theme.subtleFill : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                        .onHover { isHoveringSummary = $0 }
                        .onTapGesture(count: 2) { beginSummaryEdit() }
                        .help(l.t("playback.doubleClickEditDescription"))
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            if appState.insightExpanded {
                                appState.insightExpanded = false
                            } else {
                                appState.insightExpanded = true
                                appState.qaExpanded = false
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(Theme.TypeScale.toolbarActionSemibold)
                            Text(l.t("insight.title"))
                                .font(Theme.TypeScale.toolbarActionSemibold)
                                .lineLimit(1)
                            if library.selectedInsight != nil && !appState.insightExpanded {
                                Circle()
                                    .fill(Theme.accent)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .foregroundStyle(appState.insightExpanded ? Theme.accent : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            appState.insightExpanded ? Theme.accentTint : Theme.subtleFill,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                appState.insightExpanded ? Theme.accentBorder : Color.clear,
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .fixedSize()
                    .help(l.t("insight.title"))

                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            let isQAActive = !appState.insightExpanded && appState.qaExpanded
                            if isQAActive {
                                appState.qaExpanded = false
                            } else {
                                appState.insightExpanded = false
                                appState.qaExpanded = true
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bubble.left.and.text.bubble.right")
                                .font(Theme.TypeScale.toolbarActionSemibold)
                            Text(l.t("qa.buttonTitle"))
                                .font(Theme.TypeScale.toolbarActionSemibold)
                                .lineLimit(1)
                            if !library.selectedQAs.isEmpty && !(!appState.insightExpanded && appState.qaExpanded) {
                                Circle()
                                    .fill(Theme.memoAccent)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .foregroundStyle(!appState.insightExpanded && appState.qaExpanded ? Theme.memoAccent : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            !appState.insightExpanded && appState.qaExpanded ? Theme.memoAccent.opacity(0.14) : Theme.subtleFill,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                !appState.insightExpanded && appState.qaExpanded ? Theme.memoAccent.opacity(0.35) : Color.clear,
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .fixedSize()
                    .help(l.t("qa.title"))

                    Button {
                        library.toggleFavorite(recording)
                    } label: {
                        Image(systemName: recording.isFavorite ? "star.fill" : "star")
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(recording.isFavorite ? .orange : .secondary)
                            .frame(width: 30, height: 30)
                            .background(Theme.subtleFill, in: Circle())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button { library.beginRename(recording) } label: {
                            Label(l.t("action.rename"), systemImage: "pencil")
                        }
                        ForEach(ExportRegistry.topLevel) { target in
                            Button { library.export(target, recording: recording) } label: {
                                Label(l.t(target.titleKey),
                                      systemImage: target.systemImage ?? "square.and.arrow.up")
                            }
                        }
                        if recording.kind != .screenWatch {
                            Menu(l.t("action.exportAudio")) {
                                ForEach(ExportRegistry.audioMenu) { target in
                                    Button(l.t(target.titleKey)) {
                                        library.export(target, recording: recording)
                                    }
                                }
                            }
                        }
                        ForEach(ExportRegistry.topLevelAfterAudio) { target in
                            Button { library.export(target, recording: recording) } label: {
                                Label(l.t(target.titleKey),
                                      systemImage: target.systemImage ?? "doc.on.doc")
                            }
                        }
                        if recording.kind != .screenWatch && player.hasAudio {
                            Divider()
                            Button {
                                appState.requestRetranscribe(recording)
                            } label: {
                                Label(l.t("action.retranscribe"), systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(session.isActive || session.isImportingMedia)
                        }
                        Divider()
                        Button(role: .destructive) {
                            library.deletingRecording = recording
                        } label: {
                            Label(l.t("action.delete"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(Theme.TypeScale.uiControlSemibold)
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Theme.subtleFill, in: Circle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }

            if recording.kind != .screenWatch {
                Divider().opacity(0.55)

                // Row 2: Media Transport + Scrubber + Track Selector
                HStack(spacing: 14) {
                HStack(spacing: 8) {
                    Button { player.skip(by: -10) } label: {
                        Image(systemName: "gobackward.10")
                            .font(Theme.TypeScale.uiControlMedium)
                            .frame(width: 30, height: 30)
                            .background(Theme.subtleFill, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.hasAudio)

                    Button {
                        player.toggle()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(player.hasAudio ? AnyShapeStyle(Theme.accentGradient)
                                                      : AnyShapeStyle(Theme.subtleFill))
                                .frame(width: 38, height: 38)
                                .shadow(color: player.isPlaying ? Theme.accent.opacity(0.35) : .clear,
                                        radius: 8, y: 2)
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(Theme.TypeScale.uiControlSemibold)
                                .foregroundStyle(player.hasAudio ? .white : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.hasAudio)
                    .help(l.t("playback.spaceHint"))

                    Button { player.skip(by: 10) } label: {
                        Image(systemName: "goforward.10")
                            .font(Theme.TypeScale.uiControlMedium)
                            .frame(width: 30, height: 30)
                            .background(Theme.subtleFill, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.hasAudio)
                }

                if player.hasAudio {
                    HStack(spacing: 8) {
                        AudioSpectrumBars(
                            level: player.playbackLevel,
                            isPlaying: player.isPlaying,
                            color: kindColor,
                            barCount: 5
                        )
                        .fixedSize()

                        Text(PlaybackController.clock(player.currentTime))
                            .font(Theme.TypeScale.toolbarActionMono)
                            .foregroundStyle(.secondary)
                            .fixedSize()

                        Slider(
                            value: Binding(
                                get: { player.currentTime },
                                set: { player.seek(to: $0) }
                            ),
                            in: 0...max(player.duration, 0.01)
                        )
                        .tint(Theme.accent)
                        .frame(minWidth: 110)

                        Text(PlaybackController.clock(player.duration))
                            .font(Theme.TypeScale.toolbarActionMono)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                } else if session.finalizingRecordingID == recording.id {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text(l.t("playback.finalizingAudio"))
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else {
                    Text(l.t("playback.noAudio"))
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                HStack(spacing: 8) {
                    if player.isFilteredPlaybackActive {
                        let labelText = filteredSpeakerName.map { l.tf("playback.filteredSpeaker", $0) }
                            ?? l.t("playback.filteredMode")
                        Button {
                            onClearSpeakerFilter?()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                Text(labelText)
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                    .lineLimit(1)
                                if onClearSpeakerFilter != nil {
                                    Image(systemName: "xmark")
                                        .font(Theme.TypeScale.microBadgeBold)
                                        .opacity(0.75)
                                }
                            }
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.accentTint, in: Capsule())
                            .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help(l.t("playback.clearFilteredHelp"))
                        .fixedSize()
                    }
                    if player.hasAudio && AudioRouteInspector.currentOutputTransportKind() == .bluetooth {
                        Label(l.t("playback.bluetoothHint"),
                              systemImage: "headphones")
                            .font(Theme.TypeScale.metaCaptionMedium)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.10), in: Capsule())
                            .help(l.t("playback.bluetoothHelp"))
                            .fixedSize()
                    }
                    if player.hasAudio {
                        trackPicker(iconOnly: true)
                            .fixedSize()

                        Menu {
                            ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                                Button("\(rate, specifier: "%.2g")×") {
                                    player.setRate(rate)
                                }
                            }
                        } label: {
                            Text("\(player.rate, specifier: "%.2g")×")
                                .font(Theme.TypeScale.toolbarActionMono)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Theme.subtleFill, in: Capsule())
                                .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            }
            }
        }
        .padding(18)
        .cardStyle()
        .onChange(of: recording.id) {
            isEditingTitle = false
            isEditingSummary = false
        }
    }

    private func trackPicker(iconOnly: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach([
                (PlaybackTrack.both, "person.2.wave.2.fill", l.t("playback.both")),
                (PlaybackTrack.system, "speaker.wave.2.fill", l.t("playback.system")),
                (PlaybackTrack.mic, "mic.fill", l.t("playback.mic")),
            ], id: \.0) { item in
                let selected = player.track == item.0
                let available = player.hasTrack(item.0)
                Button {
                    player.setTrack(item.0)
                } label: {
                    Group {
                        if iconOnly {
                            Image(systemName: item.1)
                                .font(selected ? Theme.TypeScale.metaCaptionSemibold : Theme.TypeScale.metaCaptionMedium)
                        } else {
                            Label(item.2, systemImage: item.1)
                                .font(selected ? Theme.TypeScale.metaCaptionSemibold : Theme.TypeScale.metaCaptionMedium)
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(selected ? Theme.accent : .secondary)
                    .padding(.horizontal, iconOnly ? 8 : 8)
                    .padding(.vertical, 5)
                    .background(
                        selected ? Theme.surface : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(!available)
                .opacity(available ? 1.0 : 0.32)
                .help(available ? item.2 : l.tf("playback.trackUnavailable", item.2))
            }
        }
        .padding(3)
        .background(Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private static let headerDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static func formattedDate(_ date: Date) -> String {
        headerDateFormatter.string(from: date)
    }
}
