import SwiftUI

extension MainView {
    // MARK: - Transcript

    private var liveBackgroundBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(session.isRecording ? Theme.recordRed : Color.orange)
                .frame(width: 8, height: 8)
            LiveElapsedText(meter: session.meter, format: l.t("recording.banner"))
                .font(.subheadline.monospacedDigit().weight(.semibold))
            Spacer()
            Button(l.t("recording.returnToLive")) {
                session.returnToLiveSession()
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .controlSize(.small)

            Button {
                session.togglePause()
            } label: {
                Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(SoftButtonStyle())
            .controlSize(.small)

            Button {
                session.stop()
            } label: {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(SoftButtonStyle(destructive: true))
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.subtleAccentGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.accentBorder, lineWidth: 1))
    }

    var importProgressBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.tf("import.title", session.importMediaTitle))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if session.importQueueCount > 0 {
                    Text("+\(session.importQueueCount)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accentTint, in: Capsule())
                }
                Spacer()
                Text(session.importStatusText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button(l.t("update.cancel")) {
                    session.cancelMediaImport()
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            }
            ProgressView(value: session.importProgress)
                .tint(Theme.accent)
        }
        .padding(14)
        .modifier(CardBackground())
    }

    /// Mic device-change notice (recovered / lost): amber when the
    /// mic track is down, neutral once recovered; dismissible.
    func deviceNoticeBanner(_ notice: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: session.micTrackInterrupted
                  ? "mic.slash.fill" : "mic.fill")
            Text(notice).font(.callout)
            Spacer()
            Button {
                session.dismissDeviceNotice()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(session.micTrackInterrupted ? Color.orange : Theme.accent)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((session.micTrackInterrupted ? Color.orange : Theme.accent)
            .opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Speaker-echo dedup notice: throttled, auto-expiring,
    /// dismissible; neutral accent (nothing is broken).
    func echoNoticeBanner(_ notice: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.wave.2.fill")
            Text(notice).font(.callout)
            Spacer()
            Button {
                session.dismissEchoNotice()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(Theme.accent)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func errorBanner(_ error: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(error).font(.callout)
            Spacer()
            if setup.micPermissionDenied {
                Button(l.t("mic.openSettings")) {
                    setup.openMicrophonePrivacySettings()
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            } else if !intelligence.isConfigured,
                      error == l.t("error.aiNotConfigured") {
                SettingsLink {
                    Text(l.t("menu.settings"))
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            }
            Button {
                appState.lastError = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(Theme.recordRed)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.recordRed.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    detailTabButton(
                        id: "minutes",
                        icon: "doc.text.magnifyingglass",
                        title: l.t("tab.minutes")
                    )
                    detailTabButton(
                        id: "transcript",
                        icon: "text.quote",
                        title: l.t("tab.transcript")
                    )
                }
                .padding(3)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                Spacer()

                if appState.detailTab == "minutes" {
                    if !appState.displayedMinutesMarkdown.isEmpty {
                        Button {
                            appState.copyMinutes()
                        } label: {
                            Label(l.t("minutes.copy"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .focusEffectDisabled()
                    }
                    if intelligence.state(for: .minutes).isRunning {
                        ProgressView().controlSize(.small)
                    } else if appState.displayedMinutesMarkdown.isEmpty {
                        Button {
                            appState.generateMinutes()
                        } label: {
                            Label(l.t("minutes.generate"), systemImage: "sparkles")
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .focusEffectDisabled()
                    } else {
                        Button {
                            appState.generateMinutes()
                        } label: {
                            Label(l.t("minutes.regenerate"), systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .focusEffectDisabled()
                    }
                } else {
                    if !session.isActive
                        && intelligence.isConfigured
                        && library.selectedSegments.contains(where: {
                            ($0.translation ?? "").isEmpty
                        }) {
                        Button {
                            intelligence.translateSelectedRecording()
                        } label: {
                            HStack(spacing: 5) {
                                if intelligence.state(for: .batchTranslation).isRunning {
                                    ProgressView().controlSize(.mini)
                                    Text(l.tf("transcript.translating",
                                              Int(intelligence.batchTranslateProgress * 100)))
                                } else {
                                    Image(systemName: "translate")
                                    Text(l.t("transcript.translateAll"))
                                }
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.accentTint, in: Capsule())
                            .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .disabled(intelligence.state(for: .batchTranslation).isRunning)
                    }

                    if session.isActive || appState.displayedSegments.contains(where: {
                        !($0.translation ?? "").isEmpty || $0.translationError != nil
                    }) {
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                settings.showTranslation.toggle()
                            }
                        } label: {
                            Label(l.t("session.showTranslation"),
                                  systemImage: settings.showTranslation
                                      ? "character.bubble.fill" : "character.bubble")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(settings.showTranslation ? Theme.accent : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    settings.showTranslation ? Theme.accentTint : Theme.subtleFill,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        settings.showTranslation ? Theme.accentBorder : Theme.hairline,
                                        lineWidth: 1
                                    )
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }

                    Text(l.tf("transcript.count", appState.displayedSegments.count))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Theme.accentTint, in: Capsule())
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .allowsHitTesting(!library.isLoadingSelection)

            Divider().opacity(0.6)

            if appState.detailTab == "minutes" {
                SmartMinutesView(
                    markdown: appState.displayedMinutesMarkdown)
            } else {
                let speakers = VoiceprintTagPlanner.summarizeSpeakers(
                    in: appState.displayedSegments,
                    embeddingsBySegmentID: [:],
                    profiles: appState.voiceprints.profiles,
                    isChinese: settings.l10n.isChinese
                )
                let visibleSegments: [Segment] = {
                    guard let filterKey = speakerFilterKey,
                          speakers.contains(where: { $0.id == filterKey })
                    else { return appState.displayedSegments }
                    return appState.displayedSegments.filter {
                        ($0.speakerID ?? "__track_\($0.track.rawValue)") == filterKey
                    }
                }()
                if !speakers.isEmpty {
                    speakerSummaryStrip(speakers: speakers)
                    Divider().opacity(0.45)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(visibleSegments) { segment in
                                SegmentRow(segment: segment).id(segment.id)
                            }
                            if visibleSegments.isEmpty {
                                emptyState
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .onChange(of: appState.displayedSegments.count) {
                        if session.isActive { scrollToBottom(proxy) }
                    }
                    .onChange(of: session.partialSegments.values.first?.text) {
                        if session.isActive { scrollToBottom(proxy) }
                    }
                    .onChange(of: library.activePlaybackSegmentID) {
                        guard !session.isActive,
                              library.playback.isPlaying,
                              let id = library.activePlaybackSegmentID
                        else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .cardStyle()
    }

    private func detailTabButton(id: String, icon: String, title: String) -> some View {
        let selected = appState.detailTab == id
        return Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                appState.detailTab = id
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.accent : .secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    selected ? Theme.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard settings.autoScroll,
              let last = appState.displayedSegments.last
        else { return }
        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ResonanceWave(level: session.isActive ? 0.65 : 0.22,
                          active: session.isActive)
                .frame(width: 180, height: 42)
            Text(session.isActive
                 ? l.t("transcript.emptyLive")
                 : l.t("transcript.emptyIdle"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private func speakerSummaryStrip(speakers: [SpeakerSummary]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(speakers) { speaker in
                    let repSegment = appState.displayedSegments.first { $0.id == speaker.firstSegmentID }
                    let color = repSegment.map { Theme.speakerColor(for: $0) } ?? Theme.accent
                    let isFiltered = speakerFilterKey == speaker.id
                    HStack(spacing: 5) {
                        Button {
                            if let seg = repSegment {
                                appState.taggingSegment = seg
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 6, height: 6)
                                Text(speaker.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if let role = speaker.role, !role.isEmpty {
                                    Text("· \(role)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(speaker.segmentCount)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help(l.t("voiceprint.tagTitle"))

                        if speakers.count > 1 {
                            Button {
                                speakerFilterKey = isFiltered ? nil : speaker.id
                            } label: {
                                Image(systemName: isFiltered
                                      ? "line.3.horizontal.decrease.circle.fill"
                                      : "line.3.horizontal.decrease.circle")
                                    .font(.caption2)
                                    .foregroundStyle(isFiltered ? color : .secondary)
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .help(l.t(isFiltered ? "transcript.clearFilter" : "transcript.filterSpeaker"))
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        isFiltered ? color.opacity(0.14) : Theme.subtleFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(isFiltered ? color.opacity(0.45) : Theme.hairline, lineWidth: 1)
                    )
                    .contextMenu {
                        if let seg = repSegment {
                            Button {
                                appState.taggingSegment = seg
                            } label: {
                                Label(l.t("voiceprint.tagTitle"), systemImage: "person.crop.circle.badge.plus")
                            }
                        }
                        if speakers.count > 1 {
                            Button {
                                speakerFilterKey = isFiltered ? nil : speaker.id
                            } label: {
                                Label(
                                    l.t(isFiltered ? "transcript.clearFilter" : "transcript.filterSpeaker"),
                                    systemImage: "line.3.horizontal.decrease.circle"
                                )
                            }
                            let others = speakers.filter { $0.id != speaker.id }
                            if !others.isEmpty {
                                Menu(l.t("voiceprint.mergeInto")) {
                                    ForEach(others) { target in
                                        Button(target.displayName) {
                                            appState.mergeRecordingSpeaker(from: speaker, to: target)
                                            if speakerFilterKey == speaker.id {
                                                speakerFilterKey = target.id
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if speakerFilterKey != nil {
                    Button(l.t("transcript.clearFilter")) {
                        speakerFilterKey = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}
