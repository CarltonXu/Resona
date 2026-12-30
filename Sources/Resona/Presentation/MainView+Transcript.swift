import SwiftUI

extension MainView {
    // MARK: - Transcript

    var importProgressBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.tf("import.title", session.importMediaTitle))
                    .font(Theme.TypeScale.uiControlSemibold)
                    .lineLimit(1)
                if session.importQueueCount > 0 {
                    Text("+\(session.importQueueCount)")
                        .font(Theme.TypeScale.microBadgeMono)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accentTint, in: Capsule())
                }
                Spacer()
                Text(session.importStatusText)
                    .font(Theme.TypeScale.toolbarActionMono)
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
            Text(notice).font(Theme.TypeScale.uiControl)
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
            Text(notice).font(Theme.TypeScale.uiControl)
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

    func meetingAlertBanner(_ appName: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "video.badge.waveform.fill")
            Text(l.tf("meeting.alertDetected", appName))
                .font(Theme.TypeScale.uiControl)
            Spacer()
            Button(l.t("meeting.alertStart")) {
                appState.snoozeMeetingAlert()
                session.toggle()
            }
            .buttonStyle(PrimaryPillButtonStyle())
            .controlSize(.small)
            Button {
                appState.snoozeMeetingAlert()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .help(l.t("meeting.alertDismiss"))
        }
        .foregroundStyle(Theme.accent)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.accentBorder, lineWidth: 1)
        )
    }

    func silenceNoticeBanner(_ notice: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform.slash")
            Text(notice).font(Theme.TypeScale.uiControl)
            Spacer()
            Button(l.t("session.pause")) {
                session.pause()
                session.dismissSilenceNotice()
            }
            .buttonStyle(SoftButtonStyle())
            .controlSize(.small)
            Button(l.t("session.stop")) {
                session.stop()
            }
            .buttonStyle(SoftButtonStyle(destructive: true))
            .controlSize(.small)
            Button {
                session.dismissSilenceNotice()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.orange)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func errorBanner(_ error: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(error).font(Theme.TypeScale.uiControl)
            Spacer()
            if setup.micPermissionDenied {
                Button(l.t("mic.openSettings")) {
                    setup.openMicrophonePrivacySettings()
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            } else if !intelligence.isConfigured,
                      error == l.t("error.aiNotConfigured") {
                Button(l.t("menu.settings")) {
                    appState.openSettingsWindow(tab: "ai")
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
        return VStack(alignment: .leading, spacing: 0) {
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
                    detailTabButton(
                        id: "split",
                        icon: "rectangle.split.2x1",
                        title: l.t("tab.split")
                    )
                }
                .padding(3)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )
                .fixedSize(horizontal: true, vertical: false)

                Spacer()

                detailSearchControl

                if appState.detailTab == "minutes" || appState.detailTab == "split" {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            focusPromptExpanded.toggle()
                        }
                    } label: {
                        Label(
                            l.t("minutes.focus"),
                            systemImage: focusPromptExpanded || !focusPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "scope" : "scope"
                        )
                        .font(Theme.TypeScale.toolbarAction)
                        .foregroundStyle(focusPromptExpanded || !focusPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                         ? Theme.accent : .secondary)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                    .fixedSize()
                    .focusEffectDisabled()

                    if !appState.displayedMinutesMarkdown.isEmpty {
                        Button {
                            appState.copyMinutes()
                        } label: {
                            Label(l.t("minutes.copy"), systemImage: "doc.on.doc")
                                .font(Theme.TypeScale.toolbarAction)
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                        .fixedSize()
                        .focusEffectDisabled()

                        let canPushFeishu = settings.feishuEnabled
                            && !settings.feishuAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && !settings.feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let canPushNotion = settings.notionEnabled
                            && !settings.notionToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if canPushFeishu || canPushNotion {
                            let activeTitle = (session.isActive && session.viewingLiveSession
                                ? session.currentRecording?.title
                                : library.selectedRecording?.title) ?? "Resona Minutes"
                            Menu {
                                if canPushFeishu {
                                    Button(l.t("minutes.pushFeishu")) {
                                        pushMinutes(title: activeTitle, toFeishu: true)
                                    }
                                }
                                if canPushNotion {
                                    Button(l.t("minutes.pushNotion")) {
                                        pushMinutes(title: activeTitle, toFeishu: false)
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    if isPushingMinutes {
                                        ProgressView().controlSize(.mini)
                                        Text(l.t("minutes.pushing"))
                                    } else {
                                        Label(l.t("minutes.push"), systemImage: "paperplane")
                                    }
                                }
                                .font(Theme.TypeScale.toolbarAction)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .disabled(isPushingMinutes)
                        }
                    }
                    if intelligence.state(for: .minutes).isRunning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Button {
                                intelligence.cancelTask(.minutes)
                            } label: {
                                Image(systemName: "stop.fill")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                            }
                            .buttonStyle(SoftButtonStyle(destructive: true))
                            .controlSize(.small)
                            .help(l.t("askPet.stopReading"))
                        }
                    } else if appState.displayedMinutesMarkdown.isEmpty {
                        Button {
                            showRegeneratePopover = true
                        } label: {
                            Label(l.t("minutes.generate"), systemImage: "sparkles")
                                .font(Theme.TypeScale.toolbarAction)
                                .lineLimit(1)
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .controlSize(.small)
                        .fixedSize()
                        .focusEffectDisabled()
                        .popover(isPresented: $showRegeneratePopover, arrowEdge: .bottom) {
                            regenerateOptionsPopover()
                        }
                    } else {
                        Button {
                            showRegeneratePopover = true
                        } label: {
                            Label(l.t("minutes.regenerate"), systemImage: "arrow.clockwise")
                                .font(Theme.TypeScale.toolbarAction)
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                        .fixedSize()
                        .focusEffectDisabled()
                        .popover(isPresented: $showRegeneratePopover, arrowEdge: .bottom) {
                            regenerateOptionsPopover()
                        }
                    }
                } else {
                    if !session.isActive
                        && intelligence.isConfigured
                        && !library.selectedSegments.isEmpty {
                        if intelligence.state(for: .batchProofread).isRunning {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(l.tf("transcript.proofreading",
                                          Int(intelligence.batchProofreadProgress * 100)))
                                    .font(Theme.TypeScale.toolbarActionSemibold)
                                    .foregroundStyle(Theme.accent)
                                Button {
                                    intelligence.cancelTask(.batchProofread)
                                } label: {
                                    Image(systemName: "stop.fill")
                                        .font(Theme.TypeScale.microBadgeBold)
                                        .foregroundStyle(Theme.recordRed)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.accentTint, in: Capsule())
                            .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                        } else {
                            Button {
                                showProofreadPopover = true
                            } label: {
                                Label(l.t("transcript.proofreadAll"), systemImage: "text.badge.checkmark")
                                    .font(Theme.TypeScale.toolbarActionSemibold)
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Theme.accentTint, in: Capsule())
                                    .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .fixedSize()
                            .popover(isPresented: $showProofreadPopover, arrowEdge: .bottom) {
                                proofreadOptionsPopover()
                            }
                        }
                    }

                    if !session.isActive
                        && intelligence.isConfigured
                        && !library.selectedSegments.isEmpty {
                        let hasUntranslated = library.selectedSegments.contains {
                            !$0.isPartial && ($0.translation ?? "").isEmpty
                        }
                        if intelligence.state(for: .batchTranslation).isRunning {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(l.tf("transcript.translating",
                                          Int(intelligence.batchTranslateProgress * 100)))
                                    .font(Theme.TypeScale.toolbarActionSemibold)
                                    .foregroundStyle(Theme.accent)
                                Button {
                                    intelligence.cancelTask(.batchTranslation)
                                } label: {
                                    Image(systemName: "stop.fill")
                                        .font(Theme.TypeScale.microBadgeBold)
                                        .foregroundStyle(Theme.recordRed)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.accentTint, in: Capsule())
                            .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                        } else {
                            Button {
                                retranslateAllExisting = !hasUntranslated
                                showTranslatePopover = true
                            } label: {
                                Label(
                                    l.t(hasUntranslated ? "transcript.translateAll" : "transcript.retranslateAll"),
                                    systemImage: "translate"
                                )
                                .font(Theme.TypeScale.toolbarActionSemibold)
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Theme.accentTint, in: Capsule())
                                .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .fixedSize()
                            .popover(isPresented: $showTranslatePopover, arrowEdge: .bottom) {
                                translateOptionsPopover()
                            }
                        }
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
                                .font(Theme.TypeScale.metaCaptionSemibold)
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
                        .font(Theme.TypeScale.toolbarActionMono)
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

            if detailSearchExpanded && detailSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 6) {
                    Text(l.t("detail.searchSuggestions"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                    ForEach([l.t("detail.suggestAction"), l.t("detail.suggestDecision"), l.t("detail.suggestRisk")], id: \.self) { chip in
                        Button(chip) {
                            detailSearchQuery = chip
                            jumpToDetailSearchMatch(delta: 0)
                        }
                        .buttonStyle(.plain)
                        .font(Theme.TypeScale.toolbarAction)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accentTint, in: Capsule())
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Theme.subtleFill.opacity(0.45))
                Divider()
            }
            if (appState.detailTab == "minutes" || appState.detailTab == "split"),
               let notice = pushNotice {
                HStack(spacing: 8) {
                    Image(systemName: notice.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(notice.ok ? Theme.accent : Theme.recordRed)
                    Text(notice.text)
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(notice.ok ? Color.primary : Theme.recordRed)
                        .lineLimit(2)
                    Spacer()
                    if let url = notice.url {
                        Button(l.t("minutes.openDoc")) {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    }
                    Button {
                        pushNotice = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(Theme.TypeScale.metaCaption)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background((notice.ok ? Theme.accent : Theme.recordRed).opacity(0.08))
                Divider().opacity(0.45)
            }
            if (appState.detailTab == "minutes" || appState.detailTab == "split") && focusPromptExpanded {
                HStack(spacing: 8) {
                    Image(systemName: "scope")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(Theme.accent)
                    TextField(l.t("minutes.focusPlaceholder"), text: focusPromptBinding)
                        .textFieldStyle(.plain)
                        .font(Theme.TypeScale.uiControl)
                    if !focusPromptText.isEmpty {
                        Button {
                            updateFocusPrompt("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Theme.subtleFill)
                Divider().opacity(0.45)
            }

            if appState.detailTab == "minutes" {
                SmartMinutesView(
                    markdown: appState.displayedMinutesMarkdown,
                    searchQuery: detailSearchQuery)
            } else if appState.detailTab == "split" {
                HSplitView {
                    SmartMinutesView(
                        markdown: appState.displayedMinutesMarkdown,
                        searchQuery: detailSearchQuery)
                        .frame(minWidth: 320)
                    transcriptPane
                        .frame(minWidth: 280, idealWidth: 380)
                }
                .frame(maxHeight: .infinity)
            } else {
                transcriptPane
            }
        }
        .frame(maxHeight: .infinity)
        .cardStyle()
    }

    private var activeMinutesDirectory: URL? {
        if session.isActive && session.viewingLiveSession {
            return session.currentDirectory
        }
        if let rec = library.selectedRecording {
            return appState.store.directory(for: rec)
        }
        return nil
    }

    private var focusPromptText: String {
        guard let dir = activeMinutesDirectory else { return "" }
        if !focusPromptLoadedPath.isEmpty && focusPromptLoadedPath == dir.path {
            return focusPromptDraft
        }
        return appState.store.loadFocusPrompt(in: dir)
    }

    private var focusPromptBinding: Binding<String> {
        Binding(
            get: { focusPromptText },
            set: { updateFocusPrompt($0) }
        )
    }

    private func updateFocusPrompt(_ text: String) {
        focusPromptDraft = text
        if let dir = activeMinutesDirectory {
            focusPromptLoadedPath = dir.path
            appState.store.saveFocusPrompt(text, in: dir)
        }
    }

    private static func loadCustomTemplates() -> [CustomTemplateSpec] {
        CustomTemplateStore.loadValidated(from: DataStoragePaths.templatesURL()).templates
    }

    private static func openCustomTemplatesFolder() {
        let dir = DataStoragePaths.templatesURL()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let contents = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        if !contents.contains(where: { $0.hasSuffix(".json") }) {
            let sample = dir.appendingPathComponent("architecture-review.json")
            try? CustomTemplateStore.sampleTemplateJSON()
                .write(to: sample, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    @ViewBuilder
    private var transcriptPane: some View {
        let speakers = VoiceprintTagPlanner.summarizeSpeakers(
            in: appState.displayedSegments,
            embeddingsBySegmentID: session.isActive && session.viewingLiveSession
                ? session.currentSessionEmbeddings
                : library.selectedEmbeddings,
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
        let turnGroups = TranscriptTurnGrouper.group(visibleSegments)
        VStack(alignment: .leading, spacing: 0) {
            if !speakers.isEmpty {
                SpeakerSummaryBar(
                    speakers: speakers,
                    displayedSegments: appState.displayedSegments,
                    speakerFilterKey: $speakerFilterKey,
                    l: l,
                    onTag: { seg in appState.taggingSegment = seg },
                    onMerge: { sources, target in
                        appState.mergeRecordingSpeakers(from: sources, to: target)
                        if let activeKey = speakerFilterKey,
                           sources.contains(where: { $0.id == activeKey }) {
                            speakerFilterKey = target.id
                        }
                    },
                    onRecluster: session.isActive ? nil : {
                        _ = appState.reclusterSelectedRecording()
                    }
                )
                if let notice = appState.speakerActionNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(Theme.accent)
                        Text(notice)
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                }
                Divider().opacity(0.45)
            }
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(turnGroups) { group in
                                TranscriptTurnView(
                                    group: group,
                                    searchQuery: detailSearchQuery
                                ).id(group.id)
                            }
                            if visibleSegments.isEmpty {
                                emptyState
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                    .onChange(of: appState.displayedSegments.count) {
                        if session.isActive && !appState.liveAutoScrollPausedByJump {
                            scrollToBottom(turnGroups, proxy: proxy)
                        }
                    }
                    .onChange(of: session.partialSegments.values.first?.text) {
                        if session.isActive && !appState.liveAutoScrollPausedByJump {
                            scrollToBottom(turnGroups, proxy: proxy)
                        }
                    }
                    .onChange(of: appState.jumpScrollToken) {
                        guard let targetID = appState.jumpedSegmentID else { return }
                        if speakerFilterKey != nil,
                           !visibleSegments.contains(where: { $0.id == targetID }) {
                            speakerFilterKey = nil
                        }
                        scrollToSegment(id: targetID, in: turnGroups, proxy: proxy)
                    }
                    .onChange(of: appState.liveAutoScrollPausedByJump) {
                        if !appState.liveAutoScrollPausedByJump && session.isActive {
                            DispatchQueue.main.async {
                                scrollToBottom(turnGroups, proxy: proxy)
                            }
                        }
                    }
                    .onChange(of: library.activePlaybackSegmentID) {
                        guard !session.isActive,
                              library.playback.isPlaying,
                              let id = library.activePlaybackSegmentID
                        else { return }
                        scrollToSegment(id: id, in: turnGroups, proxy: proxy)
                    }
                    .onAppear {
                        syncPlaybackFilter(
                            speakers: speakers,
                            visibleSegments: visibleSegments
                        )
                        if let targetID = appState.jumpedSegmentID {
                            if speakerFilterKey != nil,
                               !visibleSegments.contains(where: { $0.id == targetID }) {
                                speakerFilterKey = nil
                            }
                            scrollToSegment(id: targetID, in: turnGroups, proxy: proxy)
                        }
                    }
                    .onChange(of: speakerFilterKey) {
                        syncPlaybackFilter(
                            speakers: speakers,
                            visibleSegments: visibleSegments
                        )
                    }
                    .onChange(of: visibleSegments.map(\.id)) {
                        syncPlaybackFilter(
                            speakers: speakers,
                            visibleSegments: visibleSegments
                        )
                    }

                    if session.isActive && session.viewingLiveSession && appState.liveAutoScrollPausedByJump {
                        Button {
                            appState.resumeLiveAutoScroll()
                        } label: {
                            Label(l.t("transcript.resumeLiveScroll"), systemImage: "arrow.down.circle.fill")
                                .font(Theme.TypeScale.toolbarActionSemibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Theme.accent, in: Capsule())
                                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 16)
                        .padding(.bottom, 14)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func syncPlaybackFilter(
        speakers: [SpeakerSummary],
        visibleSegments: [Segment]
    ) {
        guard !session.isActive,
              let filterKey = speakerFilterKey,
              speakers.contains(where: { $0.id == filterKey })
        else {
            library.playback.setFilterSegments(nil)
            return
        }
        library.playback.setFilterSegments(visibleSegments)
    }

    private func detailTabButton(id: String, icon: String, title: String) -> some View {
        let selected = appState.detailTab == id
        return Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                appState.detailTab = id
            }
        } label: {
            Label(title, systemImage: icon)
                .font(selected ? Theme.TypeScale.toolbarActionSemibold : Theme.TypeScale.toolbarAction)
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

    private func scrollToBottom(_ groups: [TranscriptTurnGroup], proxy: ScrollViewProxy) {
        guard settings.autoScroll,
              let lastGroup = groups.last
        else { return }
        withAnimation { proxy.scrollTo(lastGroup.id, anchor: .bottom) }
    }

    private func scrollToSegment(
        id targetID: UUID,
        in groups: [TranscriptTurnGroup],
        proxy: ScrollViewProxy
    ) {
        let scrollTarget = groups.first {
            $0.segments.contains(where: { $0.id == targetID })
        }?.id ?? targetID
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(scrollTarget, anchor: .center)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ResonanceWave(level: session.isActive ? 0.65 : 0.22,
                          active: session.isActive)
                .frame(width: 180, height: 42)
            Text(session.isActive
                 ? l.t("transcript.emptyLive")
                 : l.t("transcript.emptyIdle"))
                .font(Theme.TypeScale.uiControl)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

}

/// Compact top participants bar + expandable directory popover for
/// filtering, renaming, and batch-merging fragmented speakers.
private struct SpeakerSummaryBar: View {
    let speakers: [SpeakerSummary]
    let displayedSegments: [Segment]
    @Binding var speakerFilterKey: String?
    let l: L10n
    let onTag: (Segment) -> Void
    let onMerge: ([SpeakerSummary], SpeakerSummary) -> Void
    let onRecluster: (() -> Void)?

    @State private var showDirectory = false
    @State private var hideSingleLineUnknown = false
    @State private var selectedForMerge: Set<String> = []

    private var filteredSpeakers: [SpeakerSummary] {
        guard hideSingleLineUnknown else { return speakers }
        let kept = speakers.filter { spk in
            spk.isEnrolledProfile || spk.segmentCount > 1 || spk.id == speakerFilterKey
        }
        return kept.isEmpty ? speakers : kept
    }

    /// Show up to 4 top speakers in the compact bar (plus the active
    /// filter if outside top 4) so chips never clip off-screen invisibly.
    private var stripSpeakers: [SpeakerSummary] {
        let base = filteredSpeakers
        let limit = 4
        guard base.count > limit else { return base }
        var head = Array(base.prefix(limit))
        if let activeKey = speakerFilterKey,
           !head.contains(where: { $0.id == activeKey }),
           let active = base.first(where: { $0.id == activeKey }) {
            head.append(active)
        }
        return head
    }

    private var singleLineUnknownCount: Int {
        speakers.filter { !$0.isEnrolledProfile && $0.segmentCount == 1 }.count
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(stripSpeakers) { speaker in
                        speakerPill(speaker)
                    }
                }
            }

            if let onRecluster, speakers.count > 1 {
                Button {
                    onRecluster()
                } label: {
                    Image(systemName: "wand.and.stars")
                        .font(Theme.TypeScale.metaCaptionSemibold)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Theme.accentTint, in: Capsule())
                        .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .fixedSize()
                .help(l.t("speaker.recluster"))
            }

            if speakers.count > stripSpeakers.count || speakers.count > 2 {
                Button {
                    showDirectory.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "person.2.fill")
                            .font(Theme.TypeScale.metaCaption)
                        Text(l.tf("speaker.allCount", speakers.count))
                            .font(Theme.TypeScale.metaMono)
                        Image(systemName: "chevron.down")
                            .font(Theme.TypeScale.microBadgeBold)
                    }
                    .foregroundStyle(showDirectory ? Theme.accent : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        showDirectory ? Theme.accentTint : Theme.subtleFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            showDirectory ? Theme.accentBorder : Theme.hairline,
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .fixedSize()
                .popover(isPresented: $showDirectory, arrowEdge: .bottom) {
                    directoryPopover
                }
            }

            if speakerFilterKey != nil {
                Button(l.t("transcript.clearFilter")) {
                    speakerFilterKey = nil
                }
                .buttonStyle(.plain)
                .font(Theme.TypeScale.metaCaptionMedium)
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .onChange(of: speakers.map(\.id)) {
            let valid = Set(speakers.map(\.id))
            selectedForMerge = selectedForMerge.intersection(valid)
        }
    }

    private func colorFor(_ speaker: SpeakerSummary) -> Color {
        if let seg = displayedSegments.first(where: { $0.id == speaker.firstSegmentID }) {
            return Theme.speakerColor(for: seg)
        }
        return speaker.track == .mic ? Theme.memoAccent : Theme.accent
    }

    private func badgeFor(_ speaker: SpeakerSummary) -> String {
        SpeakerAvatarFormatter.badgeText(
            speakerName: speaker.displayName,
            speakerID: speaker.speakerID,
            track: speaker.track,
            isChinese: l.isChinese
        )
    }

    private func speakerPill(_ speaker: SpeakerSummary) -> some View {
        let repSegment = displayedSegments.first { $0.id == speaker.firstSegmentID }
        let color = colorFor(speaker)
        let badge = badgeFor(speaker)
        let isFiltered = speakerFilterKey == speaker.id
        return HStack(spacing: 5) {
            Button {
                if let seg = repSegment {
                    onTag(seg)
                }
            } label: {
                HStack(spacing: 5) {
                    Text(badge)
                        .font(Theme.TypeScale.microBadgeBold)
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Text(speaker.displayName)
                        .font(Theme.TypeScale.metaCaptionSemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let role = speaker.role, !role.isEmpty {
                        Text("· \(role)")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text("\(speaker.segmentCount)")
                        .font(Theme.TypeScale.metaMono)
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
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(isFiltered ? color : .secondary)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(l.t(isFiltered ? "transcript.clearFilter" : "transcript.filterSpeaker"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            isFiltered ? color.opacity(0.14) : Theme.subtleFill,
            in: Capsule()
        )
        .overlay(
            Capsule().stroke(isFiltered ? color.opacity(0.45) : Theme.hairline, lineWidth: 1)
        )
        .fixedSize()
        .contextMenu {
            if let seg = repSegment {
                Button {
                    onTag(seg)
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
                                onMerge([speaker], target)
                            }
                        }
                    }
                }
            }
        }
    }

    private var directoryPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l.tf("speaker.directoryTitle", speakers.count))
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                if singleLineUnknownCount > 0 {
                    Toggle(l.tf("speaker.hideFragments", singleLineUnknownCount),
                           isOn: $hideSingleLineUnknown)
                        .toggleStyle(.checkbox)
                        .font(Theme.TypeScale.toolbarActionRegular)
                }
            }

            if speakers.count > 1 {
                HStack(spacing: 8) {
                    if singleLineUnknownCount > 0 {
                        Button(l.t("speaker.selectFragments")) {
                            let fragIDs = speakers
                                .filter { !$0.isEnrolledProfile && $0.segmentCount == 1 }
                                .map(\.id)
                            selectedForMerge = Set(fragIDs)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    }
                    if let onRecluster {
                        Button {
                            onRecluster()
                        } label: {
                            Label(l.t("speaker.recluster"), systemImage: "wand.and.stars")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    }

                    if !selectedForMerge.isEmpty {
                        let chosen = speakers.filter { selectedForMerge.contains($0.id) }
                        let targets = speakers.filter { !selectedForMerge.contains($0.id) }
                        Menu {
                            ForEach(targets) { target in
                                Button("\(target.displayName) (\(target.segmentCount))") {
                                    onMerge(chosen, target)
                                    selectedForMerge.removeAll()
                                }
                            }
                        } label: {
                            Label(l.tf("speaker.mergeSelected", chosen.count),
                                  systemImage: "arrow.triangle.merge")
                                .font(Theme.TypeScale.toolbarActionSemibold)
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .disabled(targets.isEmpty)

                        Button(l.t("action.cancel")) {
                            selectedForMerge.removeAll()
                        }
                        .buttonStyle(.plain)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                    } else {
                        Text(l.t("speaker.mergeHint"))
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(filteredSpeakers) { speaker in
                        let repSegment = displayedSegments.first { $0.id == speaker.firstSegmentID }
                        let color = colorFor(speaker)
                        let badge = badgeFor(speaker)
                        let isFiltered = speakerFilterKey == speaker.id
                        let isSelected = selectedForMerge.contains(speaker.id)

                        HStack(spacing: 8) {
                            if speakers.count > 1 {
                                Button {
                                    if isSelected {
                                        selectedForMerge.remove(speaker.id)
                                    } else {
                                        selectedForMerge.insert(speaker.id)
                                    }
                                } label: {
                                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                        .font(Theme.TypeScale.toolbarActionRegular)
                                        .foregroundStyle(isSelected ? Theme.accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            Text(badge)
                                .font(Theme.TypeScale.microBadgeBold)
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(speaker.displayName)
                                        .font(Theme.TypeScale.listTitle)
                                        .lineLimit(1)
                                    if let role = speaker.role, !role.isEmpty {
                                        Text("· \(role)")
                                            .font(Theme.TypeScale.toolbarActionRegular)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Text(l.tf("transcript.count", speaker.segmentCount))
                                    .font(Theme.TypeScale.metaMono)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 4)

                            if speakers.count > 1 {
                                Button {
                                    speakerFilterKey = isFiltered ? nil : speaker.id
                                } label: {
                                    Image(systemName: isFiltered
                                          ? "line.3.horizontal.decrease.circle.fill"
                                          : "line.3.horizontal.decrease.circle")
                                        .font(Theme.TypeScale.uiControl)
                                        .foregroundStyle(isFiltered ? color : .secondary)
                                }
                                .buttonStyle(.plain)
                                .help(l.t(isFiltered ? "transcript.clearFilter" : "transcript.filterSpeaker"))
                            }

                            if let seg = repSegment {
                                Button {
                                    showDirectory = false
                                    onTag(seg)
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(Theme.TypeScale.toolbarActionRegular)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24, height: 24)
                                        .background(Theme.subtleFill, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help(l.t("voiceprint.tagTitle"))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            isFiltered ? color.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(14)
        .frame(width: 360)
    }
}

extension MainView {
    @ViewBuilder
    var detailSearchControl: some View {
        let q = detailSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedIDs = detailSearchMatchedSegmentIDs(query: q)
        let minutesMatches = detailSearchMatchedMinutesCount(query: q)
        let totalCount = appState.detailTab == "minutes"
            ? minutesMatches
            : (appState.detailTab == "split" ? (minutesMatches + matchedIDs.count) : matchedIDs.count)
        HStack(spacing: 4) {
            if detailSearchExpanded {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                    TextField(l.t("detail.searchPlaceholder"), text: $detailSearchQuery)
                        .textFieldStyle(.plain)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .frame(width: 120)
                        .onSubmit {
                            jumpToDetailSearchMatch(delta: 1)
                        }
                        .onChange(of: detailSearchQuery) {
                            detailSearchMatchIndex = 0
                            jumpToDetailSearchMatch(delta: 0)
                        }
                    if !q.isEmpty {
                        if !matchedIDs.isEmpty {
                            let labelCount = appState.detailTab == "split" && minutesMatches > 0
                                ? "\(min(detailSearchMatchIndex + 1, matchedIDs.count))/\(matchedIDs.count)+\(minutesMatches)"
                                : "\(min(detailSearchMatchIndex + 1, matchedIDs.count))/\(matchedIDs.count)"
                            Text(labelCount)
                                .font(Theme.TypeScale.metaMono)
                                .foregroundStyle(.secondary)
                            Button {
                                jumpToDetailSearchMatch(delta: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(Theme.TypeScale.microBadgeBold)
                            }
                            .buttonStyle(.plain)
                            Button {
                                jumpToDetailSearchMatch(delta: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(Theme.TypeScale.microBadgeBold)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("\(totalCount)")
                                .font(Theme.TypeScale.metaMono)
                                .foregroundStyle(totalCount > 0 ? Theme.accent : .secondary)
                        }
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            detailSearchQuery = ""
                            detailSearchExpanded = false
                            appState.jumpedSegmentID = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.subtleFill, in: Capsule())
                .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 1))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        detailSearchExpanded = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(Theme.TypeScale.toolbarAction)
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
                .fixedSize()
                .help(l.t("detail.searchPlaceholder"))
            }
        }
    }

    func detailSearchMatchedMinutesCount(query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        let lower = query.lowercased()
        let body = MinutesSourceComposer.strippingManaged(from: appState.displayedMinutesMarkdown)
        return body
            .split(separator: "\n")
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains(lower) }
            .count
    }

    func detailSearchMatchedSegmentIDs(query: String) -> [UUID] {
        guard !query.isEmpty else { return [] }
        let lower = query.lowercased()
        return appState.displayedSegments
            .filter {
                $0.text.lowercased().contains(lower)
                    || ($0.translation?.lowercased().contains(lower) ?? false)
            }
            .map(\.id)
    }

    func jumpToDetailSearchMatch(delta: Int) {
        let q = detailSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = detailSearchMatchedSegmentIDs(query: q)
        guard !ids.isEmpty else {
            appState.jumpedSegmentID = nil
            return
        }
        let next = (detailSearchMatchIndex + delta + ids.count) % ids.count
        detailSearchMatchIndex = next
        appState.jumpedSegmentID = ids[next]
        appState.jumpScrollToken += 1
    }

    @ViewBuilder
    func regenerateOptionsPopover() -> some View {
        let loadedTemplates = CustomTemplateStore.loadValidated(from: DataStoragePaths.templatesURL())
        let currentCustomTemplates = loadedTemplates.templates
        let activeRec = (session.isActive && session.viewingLiveSession)
            ? session.currentRecording : library.selectedRecording
        let currentTemplateID = activeRec?.minutesTemplate ?? settings.minutesTemplate
        let currentLanguageID = activeRec?.summaryLanguage ?? settings.summaryLanguage
        let selectedCustomTpl = currentCustomTemplates.first { $0.id == currentTemplateID }

        VStack(alignment: .leading, spacing: 12) {
            Text(l.t("minutes.regenerate"))
                .font(Theme.TypeScale.sectionTitle)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l.t("minutes.templateMenu"))
                        .font(Theme.TypeScale.toolbarAction)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.t("minutes.openTemplatesFolder")) {
                        Self.openCustomTemplatesFolder()
                    }
                    .buttonStyle(.link)
                    .font(Theme.TypeScale.metaCaption)
                }
                Picker("", selection: Binding(
                    get: { currentTemplateID },
                    set: { appState.setMinutesTemplate($0) }
                )) {
                    ForEach(MinutesTemplate.allCases) { tpl in
                        Text(l.t(tpl.titleKey)).tag(tpl.rawValue)
                    }
                    ForEach(currentCustomTemplates, id: \.id) { customTpl in
                        Text(customTpl.name).tag(customTpl.id)
                    }
                }
                .labelsHidden()
                if let custom = selectedCustomTpl {
                    if !custom.description.isEmpty {
                        Text(custom.description)
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(l.t("minutes.tplDesc.\(MinutesTemplate.from(currentTemplateID).rawValue)"))
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let tplErr = loadedTemplates.errors.first {
                    Text(tplErr)
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(Theme.recordRed)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(l.t("minutes.languageMenu"))
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { currentLanguageID },
                    set: { appState.setSummaryLanguage($0) }
                )) {
                    ForEach(SummaryLanguageOption.allCases) { lang in
                        Text(lang.displayName(l)).tag(lang.rawValue)
                    }
                }
                .labelsHidden()
                Text(l.t("minutes.languageHint"))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(l.t("minutes.focus"))
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(.secondary)
                TextField(l.t("minutes.focusPlaceholder"), text: focusPromptBinding)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button(l.t("minutes.generate")) {
                    showRegeneratePopover = false
                    appState.generateMinutes()
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 296)
    }

    @ViewBuilder
    func translateOptionsPopover() -> some View {
        let hasAnyExisting = library.selectedSegments.contains {
            !($0.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(l.t("transcript.translateAll"))
                .font(Theme.TypeScale.sectionTitle)
            VStack(alignment: .leading, spacing: 4) {
                Text(l.t("settings.targetLanguage"))
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(.secondary)
                TranslationTargetPicker(language: $settings.translationTargetLanguage)
            }
            if hasAnyExisting {
                Toggle(l.t("transcript.retranslateExisting"), isOn: $retranslateAllExisting)
                    .font(Theme.TypeScale.toolbarActionRegular)
            }
            HStack {
                Spacer()
                Button(l.t("transcript.startTranslate")) {
                    showTranslatePopover = false
                    intelligence.translateSelectedRecording(retranslateExisting: retranslateAllExisting)
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 256)
    }

    private func pushMinutes(title: String, toFeishu: Bool) {
        let md = appState.displayedMinutesMarkdown
        guard !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isPushingMinutes = true
        pushNotice = nil
        Task { @MainActor in
            defer { isPushingMinutes = false }
            do {
                let url: URL
                if toFeishu {
                    url = try await MinutesPushService.pushMinutesToFeishu(
                        title: title, markdown: md,
                        appID: settings.feishuAppID, appSecret: settings.feishuAppSecret
                    )
                } else {
                    url = try await MinutesPushService.pushMinutesToNotion(
                        title: title, markdown: md, token: settings.notionToken
                    )
                }
                pushNotice = (
                    ok: true,
                    text: l.tf("minutes.pushSuccess", toFeishu ? l.t("settings.feishuTitle") : "Notion"),
                    url: url
                )
                NSWorkspace.shared.open(url)
            } catch {
                pushNotice = (
                    ok: false,
                    text: l.tf("minutes.pushFailed", error.localizedDescription),
                    url: nil
                )
            }
        }
    }

    @ViewBuilder
    func proofreadOptionsPopover() -> some View {
        let hasRestorableOriginal = library.selectedSegments.contains {
            !$0.isPartial && !$0.rawText.isEmpty && $0.rawText != $0.text
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(l.t("transcript.proofreadAll"))
                .font(Theme.TypeScale.sectionTitle)
            Text(l.t("transcript.proofreadDesc"))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text(l.t("transcript.proofreadTerms"))
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(.secondary)
                TextField(
                    l.t("transcript.proofreadTermsPlaceholder"),
                    text: $settings.proofreadCustomTerms,
                    axis: .vertical
                )
                .textFieldStyle(.roundedBorder)
                .font(Theme.TypeScale.toolbarActionRegular)
                .lineLimit(1...3)
            }

            Toggle(l.t("transcript.proofreadAutoToggle"), isOn: $settings.autoProofreadOnStop)
                .font(Theme.TypeScale.toolbarActionRegular)

            HStack(spacing: 8) {
                if hasRestorableOriginal {
                    Button(l.t("transcript.restoreAllOriginal")) {
                        showProofreadPopover = false
                        appState.restoreAllOriginalSegmentText()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }
                Spacer()
                Button(l.t("transcript.startProofread")) {
                    showProofreadPopover = false
                    intelligence.proofreadSelectedRecording(
                        customTermsText: settings.proofreadCustomTerms
                    )
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 310)
    }
}
