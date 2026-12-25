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

    private var l: L10n { settings.l10n }
    private var kindColor: Color {
        recording.kind.accentColor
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
                        Text(recording.title)
                            .font(.title3.weight(.bold))
                            .lineLimit(1)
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
                    if let summary = recording.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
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
                        Menu(l.t("action.exportAudio")) {
                            ForEach(ExportRegistry.audioMenu) { target in
                                Button(l.t(target.titleKey)) {
                                    library.export(target, recording: recording)
                                }
                            }
                        }
                        ForEach(ExportRegistry.topLevelAfterAudio) { target in
                            Button { library.export(target, recording: recording) } label: {
                                Label(l.t(target.titleKey),
                                      systemImage: target.systemImage ?? "doc.on.doc")
                            }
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
                }
            }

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
        .padding(18)
        .cardStyle()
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
                .help(available ? item.2 : "\(item.2)（无音频）")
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
