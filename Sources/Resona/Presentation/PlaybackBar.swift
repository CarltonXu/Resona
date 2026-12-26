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

    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @State private var isHoveringTitle = false

    @State private var isEditingSummary = false
    @State private var summaryDraft = ""
    @FocusState private var summaryFocused: Bool
    @State private var isHoveringSummary = false
    @State private var confirmRetranscribe = false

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
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(kindColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        if isEditingTitle {
                            TextField(l.t("action.rename"), text: $titleDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.title3.weight(.bold))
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
                                    .font(.title3.weight(.bold))
                                    .lineLimit(1)
                                if isHoveringTitle {
                                    Image(systemName: "pencil")
                                        .font(.caption2)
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
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(kindColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(kindColor.opacity(0.12), in: Capsule())
                    }
                    HStack(spacing: 10) {
                        Label(Self.formattedDate(recording.startedAt), systemImage: "calendar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let source = recording.sourceContext,
                           !source.sourceLabel.isEmpty {
                            Label(l.tf("attach.source", source.sourceLabel),
                                  systemImage: "eye")
                                .font(.caption)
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
                                .font(.caption)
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
                                .font(.caption)
                                .foregroundStyle(hasSummary ? .secondary : .tertiary)
                                .lineLimit(2)
                            if isHoveringSummary {
                                Image(systemName: "pencil")
                                    .font(.system(size: 10))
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
                            let willOpen = !appState.insightExpanded
                            appState.insightExpanded = willOpen
                            if willOpen { appState.qaExpanded = false }
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "sparkles")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(appState.insightExpanded ? Theme.accent : .secondary)
                                .frame(width: 30, height: 30)
                                .background(
                                    appState.insightExpanded ? Theme.accentTint : Theme.subtleFill,
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().stroke(
                                        appState.insightExpanded ? Theme.accentBorder : Color.clear,
                                        lineWidth: 1
                                    )
                                )
                            if !library.selectedInsights.isEmpty && !appState.insightExpanded {
                                Circle()
                                    .fill(Theme.accent)
                                    .frame(width: 6, height: 6)
                                    .offset(x: -2, y: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .fixedSize()
                    .help(l.t("insight.title"))

                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            let willOpen = !appState.qaExpanded
                            appState.qaExpanded = willOpen
                            if willOpen { appState.insightExpanded = false }
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "questionmark.bubble.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(appState.qaExpanded ? Theme.memoAccent : .secondary)
                                .frame(width: 30, height: 30)
                                .background(
                                    appState.qaExpanded ? Theme.memoAccent.opacity(0.14) : Theme.subtleFill,
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().stroke(
                                        appState.qaExpanded ? Theme.memoAccent.opacity(0.35) : Color.clear,
                                        lineWidth: 1
                                    )
                                )
                            if !library.selectedQAs.isEmpty && !appState.qaExpanded {
                                Circle()
                                    .fill(Theme.memoAccent)
                                    .frame(width: 6, height: 6)
                                    .offset(x: -2, y: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .fixedSize()
                    .help(l.t("qa.title"))

                    Button {
                        library.toggleFavorite(recording)
                    } label: {
                        Image(systemName: recording.isFavorite ? "star.fill" : "star")
                            .font(.callout)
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
                                if library.selectedSegments.isEmpty {
                                    appState.requestRetranscribe(recording)
                                } else {
                                    confirmRetranscribe = true
                                }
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
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Theme.subtleFill, in: Circle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .confirmationDialog(
                        l.t("retranscribe.confirmTitle"),
                        isPresented: $confirmRetranscribe,
                        titleVisibility: .visible
                    ) {
                        Button(l.t("retranscribe.confirmAction")) {
                            appState.requestRetranscribe(recording)
                        }
                        Button(l.t("action.cancel"), role: .cancel) {}
                    } message: {
                        Text(l.t("retranscribe.confirmBody"))
                    }
                }
            }

            if recording.kind != .screenWatch {
                Divider().opacity(0.55)

                // Row 2: Media Transport + Scrubber + Track Selector
                HStack(spacing: 14) {
                HStack(spacing: 8) {
                    Button { player.skip(by: -10) } label: {
                        Image(systemName: "gobackward.10")
                            .font(.callout.weight(.medium))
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
                                .font(.callout.weight(.bold))
                                .foregroundStyle(player.hasAudio ? .white : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.hasAudio)
                    .help(l.t("playback.spaceHint"))

                    Button { player.skip(by: 10) } label: {
                        Image(systemName: "goforward.10")
                            .font(.callout.weight(.medium))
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
                            .font(.caption.monospacedDigit().weight(.medium))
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
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                } else {
                    Text(l.t("playback.noAudio"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                HStack(spacing: 8) {
                    if player.isFilteredPlaybackActive {
                        Label(l.t("playback.filteredMode"),
                              systemImage: "line.3.horizontal.decrease.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.accentTint, in: Capsule())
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
                                .font(.caption.monospacedDigit().weight(.semibold))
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
                                .font(.caption2.weight(selected ? .semibold : .medium))
                        } else {
                            Label(item.2, systemImage: item.1)
                                .font(.caption2.weight(selected ? .semibold : .medium))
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
