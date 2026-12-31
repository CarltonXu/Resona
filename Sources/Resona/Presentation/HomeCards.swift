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
    @Environment(\.openWindow) private var openWindow
    @State private var isDropTargeted = false
    @State private var showCompletedTodos = false
    @State private var showAllTodos = false
    @State private var copiedTodos = false

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accentTint)
                        .frame(width: 30, height: 30)
                    Image(systemName: "sparkles")
                        .font(Theme.TypeScale.uiControlSemibold)
                        .foregroundStyle(Theme.accent)
                }
                Text(l.t("home.workspaceTitle"))
                    .font(Theme.TypeScale.pageSubtitleTitle)
                if library.weeklyRecordingCount > 0 {
                    Text(l.tf("home.weeklyCount", library.weeklyRecordingCount))
                        .font(Theme.TypeScale.toolbarActionMono)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accentTint, in: Capsule())
                }
                Spacer()
                HStack(spacing: 4) {
                    Text(l.t("home.hotkeyLabel"))
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                    ForEach(settings.memoHotKeyTokens, id: \.self) { token in
                        Text(token)
                            .font(Theme.TypeScale.microKeycap)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.subtleFill,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                    }
                }
            }

            dropzoneStrip

            permissionHealthStrip

            globalActionItemsStrip

            if !intelligence.isConfigured {
                Button {
                    appState.settingsTab = "ai"
                    openWindow(id: "settings")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(Theme.accent)
                        Text(l.t("home.setupAIHint"))
                            .font(Theme.TypeScale.toolbarAction)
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

            if library.recordings.isEmpty {
                emptyOnboardingGuide
            } else {
                returningWorkspaceFeed
            }

            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.tertiary)
                Text(l.tf("home.storageFootprint",
                          appState.currentDataDirectoryURL.lastPathComponent,
                          RecordingStore.formatBytes(library.storageBytes)))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    appState.settingsTab = "storage"
                    openWindow(id: "settings")
                } label: {
                    Text(l.t("home.manageStorage"))
                        .font(Theme.TypeScale.metaCaptionSemibold)
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.subtleFill,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var dropzoneStrip: some View {
        let canImport = !session.isActive && !session.isFinalizing
            && !session.isImportingMedia && setup.engineReady
        return Button {
            session.chooseAndImportMedia()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accent.opacity(isDropTargeted ? 0.22 : 0.12))
                        .frame(width: 34, height: 34)
                    Image(systemName: "square.and.arrow.down.fill")
                        .font(Theme.TypeScale.uiControlSemibold)
                        .foregroundStyle(Theme.accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.t("home.dropzoneTitle"))
                        .font(Theme.TypeScale.sectionTitle)
                        .foregroundStyle(.primary)
                    Text(l.t("home.dropzoneSubtitle"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(l.t("home.dropzoneButton"))
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.surface,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Theme.accentBorder, lineWidth: 1)
                    )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                (isDropTargeted ? Theme.accent.opacity(0.11) : Theme.accent.opacity(0.035)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        isDropTargeted ? Theme.accent : Theme.accent.opacity(0.36),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.4, dash: [6, 4])
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(!canImport)
        .opacity(canImport ? 1.0 : 0.5)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard canImport else { return false }
            return session.handleDroppedMediaProviders(providers)
        }
    }

    private var returningWorkspaceFeed: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                recentRecordingsPanel
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                if !library.recentSprouts.isEmpty {
                    recentSproutsPanel
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(minWidth: 560)

            VStack(alignment: .leading, spacing: 14) {
                recentRecordingsPanel
                if !library.recentSprouts.isEmpty {
                    recentSproutsPanel
                }
            }
        }
    }

    private var recentRecordingsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l.t("home.recentTitle"))
                .font(Theme.TypeScale.sectionTitle)
                .foregroundStyle(.secondary)
            ForEach(library.recordings.prefix(4)) { rec in
                let color = rec.kind.accentColor
                Button {
                    library.select(id: rec.id)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: rec.kind.systemImage)
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(color)
                            .frame(width: 26, height: 26)
                            .background(color.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.title)
                                .font(Theme.TypeScale.listTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(MainView.rowDateFormatter.string(from: rec.startedAt))
                                    .font(Theme.TypeScale.metaMono)
                                    .foregroundStyle(.secondary)
                                if let endedAt = rec.endedAt, endedAt > rec.startedAt {
                                    Text("· \(Self.durationText(endedAt.timeIntervalSince(rec.startedAt)))")
                                        .font(Theme.TypeScale.metaMono)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(Theme.TypeScale.metaCaption)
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

    private var recentSproutsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l.t("home.sproutsTitle"))
                .font(Theme.TypeScale.sectionTitle)
                .foregroundStyle(.secondary)
            ForEach(Array(library.recentSprouts.enumerated()), id: \.offset) { _, sprout in
                Button {
                    library.select(id: sprout.recordingID)
                    appState.insightExpanded = true
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: sprout.isTodo ? "checkmark.square" : "sparkle")
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(sprout.isTodo ? Theme.accent : .orange)
                        RichMarkdownView.inlineText(sprout.text)
                            .font(Theme.TypeScale.listRowRegular)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background((sprout.isTodo ? Theme.accent : Color.orange).opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
    }

    private var emptyOnboardingGuide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l.t("home.tipsTitle"))
                .font(Theme.TypeScale.sectionTitle)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                guideStepTile(
                    step: "1",
                    color: Theme.accent,
                    title: l.t("home.guideStep1Title"),
                    detail: l.t("home.tipMeeting")
                )
                guideStepTile(
                    step: "2",
                    color: Theme.memoAccent,
                    title: l.t("home.guideStep2Title"),
                    detail: l.t("home.tipMemo")
                )
                guideStepTile(
                    step: "3",
                    color: Theme.accentSecondary,
                    title: l.t("home.guideStep3Title"),
                    detail: l.t("home.tipImport")
                )
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func guideStepTile(step: String, color: Color, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Text(step)
                    .font(Theme.TypeScale.microBadgeBold.monospacedDigit())
                    .foregroundStyle(color)
                    .frame(width: 20, height: 20)
                    .background(color.opacity(0.14), in: Circle())
                Text(title)
                    .font(Theme.TypeScale.listTitleSemibold)
            }
            Text(detail)
                .font(Theme.TypeScale.uiControl)
                .foregroundStyle(.secondary)
                .lineSpacing(2.5)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int((seconds / 60).rounded()))
        if mins >= 60 {
            return "\(mins / 60)h \(mins % 60)m"
        }
        return "\(mins)m"
    }

    @ViewBuilder
    private var permissionHealthStrip: some View {
        HomePermissionHealthStrip(
            perception: appState.perception,
            setup: setup,
            l: l
        )
    }

    private func permissionBadgeButton(_ title: String, pane: String) -> some View {
        Button {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Text(l.t("home.permGrant"))
                    .foregroundStyle(.orange)
            }
            .font(Theme.TypeScale.toolbarActionSemibold)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Theme.subtleFill, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var globalActionItemsStrip: some View {
        let pending = library.homeActionItems
        let completed = library.homeCompletedActionItems
        if !pending.isEmpty || !completed.isEmpty {
            let shown = showCompletedTodos ? completed : pending
            let collapsedLimit = HomeActionItemsDisplayPolicy.collapsedLimit
            let overflow = HomeActionItemsDisplayPolicy.overflowCount(
                totalCount: shown.count, collapsedLimit: collapsedLimit)
            let isExpanded = showAllTodos && overflow > 0
            let displayed = HomeActionItemsDisplayPolicy.visibleItems(
                from: shown, expanded: isExpanded, collapsedLimit: collapsedLimit)
            let groups = HomeActionItemsDisplayPolicy.grouped(displayed)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(Theme.TypeScale.sectionTitle)
                        .foregroundStyle(Theme.accent)
                    Text(l.t("home.actionItemsTitle"))
                        .font(Theme.TypeScale.sectionTitle)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 3) {
                        todoTabPill(title: l.tf("home.todoPending", pending.count), active: !showCompletedTodos) {
                            showCompletedTodos = false
                            showAllTodos = false
                        }
                        todoTabPill(title: l.tf("home.todoCompleted", completed.count), active: showCompletedTodos) {
                            showCompletedTodos = true
                            showAllTodos = false
                        }
                    }
                    .padding(2)
                    .background(Theme.subtleFill, in: Capsule())

                    Spacer()

                    if !pending.isEmpty {
                        Button {
                            let md = pending.map { "- [ ] \($0.text)（\($0.recordingTitle)）" }.joined(separator: "\n")
                            appState.copyText(md)
                            copiedTodos = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedTodos = false
                            }
                        } label: {
                            Label(
                                l.t(copiedTodos ? "home.todosCopied" : "home.copyTodos"),
                                systemImage: copiedTodos ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    }
                }

                if shown.isEmpty {
                    Text(l.t("home.todoEmptyCompleted"))
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    if isExpanded {
                        ScrollView {
                            actionItemsGroupList(groups, expanded: true)
                                .padding(.trailing, 4)
                        }
                        .frame(maxHeight: 360)
                    } else {
                        actionItemsGroupList(groups, expanded: false)
                    }

                    if overflow > 0 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showAllTodos.toggle()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(isExpanded
                                     ? l.t("home.todosCollapse")
                                     : l.tf("home.todosExpandMore", overflow))
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(Theme.TypeScale.metaCaption)
                            }
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Theme.accentTint,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
        }
    }

    private func actionItemsGroupList(_ groups: [WorkspaceActionItemGroup], expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                        Text(group.recordingTitle)
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            appState.openRecordingAtMinutes(group.recordingID)
                        } label: {
                            Label(l.t("home.openMinutes"), systemImage: "arrow.up.right")
                                .font(Theme.TypeScale.metaCaptionMedium)
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }

                    ForEach(group.items) { item in
                        actionItemRow(item, expanded: expanded)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func actionItemRow(_ item: WorkspaceActionItem, expanded: Bool) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if item.lineIndex != nil {
                Button {
                    appState.toggleTodoInMinutes(
                        recordingID: item.recordingID,
                        lineIndex: item.lineIndex,
                        itemText: item.text
                    )
                } label: {
                    Image(systemName: item.isCompleted ? "checkmark.square.fill" : "square")
                        .font(Theme.TypeScale.uiControlSemibold)
                        .foregroundStyle(item.isCompleted ? .secondary : Theme.accent)
                        .padding(.top, 2)
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: "sparkle")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(.orange)
                    .padding(.top, 3)
            }

            Text(item.text)
                .font(Theme.TypeScale.uiControl)
                .foregroundStyle(item.isCompleted ? .secondary : .primary)
                .strikethrough(item.isCompleted)
                .lineLimit(expanded ? 4 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    private func todoTabPill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(active ? Theme.TypeScale.metaCaptionSemibold : Theme.TypeScale.metaCaption)
                .foregroundStyle(active ? Theme.accent : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? Theme.surface : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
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
        let liveOrStopping = session.isActive || session.isFinalizing
        return VStack(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    statusCoreCluster
                    Spacer()
                    trailingStatusActions
                }

                VStack(alignment: .leading, spacing: 12) {
                    statusCoreCluster
                    trailingStatusActions
                }
            }

            if !setup.engineReady {
                HStack(spacing: 8) {
                    Image(systemName: "cpu.fill")
                        .foregroundStyle(.orange)
                    Text(l.t("status.noModelBanner"))
                        .font(Theme.TypeScale.toolbarActionRegular)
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
                        .font(Theme.TypeScale.toolbarActionRegular)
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
                        .font(Theme.TypeScale.toolbarActionRegular)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            liveOrStopping ? AnyShapeStyle(Theme.subtleAccentGradient)
                           : AnyShapeStyle(Theme.surface),
            in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .stroke(liveOrStopping ? Theme.accentBorder : Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.045), radius: 8, y: 2)
    }

    private var statusTitle: String {
        if session.isActive || session.isFinalizing {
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
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(isOn ? color : .secondary)
                Text(title)
                    .font(Theme.TypeScale.toolbarAction)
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

    private var statusCoreCluster: some View {
        HStack(spacing: 16) {
            recordButton

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    if session.isFinalizing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Circle()
                            .fill(session.isRecording ? Theme.recordRed
                                  : (session.isPaused ? Color.orange
                                     : (setup.engineReady ? Color.green : Color.orange)))
                            .frame(width: 8, height: 8)
                    }
                    Text(statusTitle)
                        .font(Theme.TypeScale.liveStatusTitle)
                    if session.isActive || session.isFinalizing {
                        LiveElapsedText(meter: session.meter)
                            .font(Theme.TypeScale.uiControlMono)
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
                    .frame(minWidth: 68, maxWidth: 112, minHeight: 24, maxHeight: 24)

                    let isLiveOrStopping = session.isActive || session.isFinalizing
                    let liveTracks = CaptureTrackPlan.plan(
                        kind: session.currentKind,
                        captureSystem: settings.captureSystem,
                        captureMic: settings.captureMic,
                        hasMicrophoneDevice: setup.hasMicrophoneDevice
                    )
                    let systemOn = isLiveOrStopping ? liveTracks.system : settings.captureSystem
                    let micOn = isLiveOrStopping ? liveTracks.mic : (settings.captureMic && setup.hasMicrophoneDevice)

                    HStack(spacing: 8) {
                        sourcePill(
                            title: l.t("session.meetingSound"),
                            iconOn: "speaker.wave.2.fill",
                            iconOff: "speaker.slash.fill",
                            color: Theme.accent,
                            meter: session.meter,
                            isSystem: true,
                            isOn: systemOn,
                            disabled: isLiveOrStopping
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
                            isOn: micOn,
                            disabled: isLiveOrStopping || !setup.hasMicrophoneDevice
                        ) {
                            settings.captureMic.toggle()
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text(appState.translationStatus)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                    if intelligence.isConfigured && (!session.isActive || session.currentKind == .meeting) {
                        Button {
                            session.sessionTranslateEnabled.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: session.sessionTranslateEnabled
                                      ? "character.bubble.fill" : "character.bubble")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                Text(l.t("session.liveTranslate"))
                                    .font(Theme.TypeScale.metaCaptionSemibold)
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
                            TranslationTargetPicker(language: $settings.translationTargetLanguage)
                                .frame(maxWidth: 145)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var trailingStatusActions: some View {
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

                if intelligence.isConfigured {
                    Button {
                        appState.toggleLiveCopilotPanel()
                    } label: {
                        Label(l.t("copilot.openPanel"), systemImage: "leaf.fill")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .help(l.t("copilot.sproutsTitle"))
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
        } else if session.isFinalizing {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(l.t("session.finalizingHint"))
                    .font(Theme.TypeScale.uiControlMedium)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.subtleFill, in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
        } else {
            idleActionButtons
        }
    }

    private var idleActionButtons: some View {
        HStack(spacing: 8) {
            Button {
                session.toggle(kind: .meeting)
            } label: {
                Label(l.t("session.startMeeting"), systemImage: "mic.fill")
                    .font(Theme.TypeScale.uiControlSemibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accentGradient,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Theme.accent.opacity(0.24), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(session.isFinalizing)
            .opacity(session.isFinalizing ? 0.5 : 1.0)

            Button {
                session.toggle(kind: .memo)
            } label: {
                let hotKeyText = settings.memoHotKeyTokens.joined()
                HStack(spacing: 5) {
                    Image(systemName: "waveform.badge.mic")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                    Text(l.t("session.memo"))
                        .font(Theme.TypeScale.uiControlSemibold)
                    if !hotKeyText.isEmpty {
                        Text(hotKeyText)
                            .font(Theme.TypeScale.microKeycap)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Theme.memoAccent.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                .foregroundStyle(Theme.memoAccent)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Theme.memoAccent.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.memoAccent.opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(!setup.hasMicrophoneDevice || session.isFinalizing)
            .opacity((!setup.hasMicrophoneDevice || session.isFinalizing) ? 0.45 : 1.0)
            .help(setup.hasMicrophoneDevice ? l.t("session.startMemo") : l.t("error.noMicDevice"))

            Button {
                session.chooseAndImportMedia()
            } label: {
                Label(l.t("import.button"), systemImage: "square.and.arrow.down")
                    .font(Theme.TypeScale.toolbarAction)
            }
            .buttonStyle(SoftButtonStyle())
            .focusEffectDisabled()
            .disabled(session.isImportingMedia || session.isFinalizing || !setup.engineReady)
            .help(l.t("import.help"))
        }
        .fixedSize()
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
        .disabled(session.isFinalizing)
        .opacity(session.isFinalizing ? 0.65 : 1.0)
    }
}

private struct HomePermissionHealthStrip: View {
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var setup: SetupStore
    let l: L10n

    var body: some View {
        let micOK = setup.micPermissionGranted
        let screenOK = perception.screenCaptureAuthorized
        let axOK = perception.accessibilityTrusted
        if !micOK || !screenOK || !axOK {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(.orange)
                Text(l.t("home.permTitle"))
                    .font(Theme.TypeScale.uiControlSemibold)
                Spacer(minLength: 4)
                if !micOK {
                    badge(l.t("home.permMic"), pane: "Privacy_Microphone")
                }
                if !screenOK {
                    badge(l.t("home.permScreen"), pane: "Privacy_ScreenCapture")
                }
                if !axOK {
                    badge(l.t("home.permAX"), pane: "Privacy_Accessibility")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.orange.opacity(0.28), lineWidth: 1)
            )
        }
    }

    private func badge(_ title: String, pane: String) -> some View {
        Button {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Text(l.t("home.permGrant"))
                    .foregroundStyle(.orange)
            }
            .font(Theme.TypeScale.toolbarActionSemibold)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Theme.subtleFill, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
