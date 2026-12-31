import SwiftUI

extension MainView {
    // MARK: - Sidebar

    var sidebar: some View {
        let filtered = library.filteredRecordings
        let grouped = LibraryGrouping.grouped(filtered, now: Date(), calendar: .current)
        let hasActiveFilter = !library.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || library.favoritesOnly
            || library.filter != .all

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accentGradient)
                        .frame(width: 32, height: 32)
                        .shadow(color: Theme.accent.opacity(0.28), radius: 6, y: 2)
                    ResonanceWave(
                        level: session.isRecording ? 0.68 : 0.45,
                        active: session.isRecording,
                        color: .white
                    )
                        .frame(width: 20, height: 13)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Resona").font(Theme.TypeScale.brandTitle)
                    Text(l.t("app.tagline"))
                        .font(Theme.TypeScale.metaCaption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 8)

            SidebarPetStatusPill(
                appState: appState,
                perception: appState.perception,
                settings: settings,
                l: l
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // Fixed Workspace navigation entry (always returns home).
            Button {
                library.select(id: nil)
            } label: {
                let isHome = library.selectedRecordingID == nil
                HStack(spacing: 8) {
                    Image(systemName: isHome ? "house.fill" : "house")
                        .font(Theme.TypeScale.uiControlSemibold)
                    Text(l.t("nav.workspace"))
                        .font(isHome ? Theme.TypeScale.uiControlSemibold : Theme.TypeScale.uiControlMedium)
                    Spacer()
                    if !library.recordings.isEmpty {
                        Text("\(library.recordings.count)")
                            .font(Theme.TypeScale.microBadgeMono)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                isHome ? Theme.accent.opacity(0.16) : Theme.subtleFill,
                                in: Capsule()
                            )
                    }
                }
                .foregroundStyle(isHome ? Theme.accent : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    isHome ? Theme.accentTint : Color.clear,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isHome ? Theme.accentBorder : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // Search + Star Favorites toggle
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary).font(Theme.TypeScale.toolbarActionRegular)
                    TextField(l.t("library.search"), text: $library.searchQuery)
                        .textFieldStyle(.plain)
                        .font(Theme.TypeScale.uiControl)
                    if !library.searchQuery.isEmpty {
                        Button {
                            library.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        library.favoritesOnly.toggle()
                    }
                } label: {
                    Image(systemName: library.favoritesOnly ? "star.fill" : "star")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(library.favoritesOnly ? Color.orange : .secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            library.favoritesOnly ? Color.orange.opacity(0.14) : Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(
                                    library.favoritesOnly ? Color.orange.opacity(0.35) : Theme.hairline,
                                    lineWidth: 1
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(l.t("library.favoritesOnly"))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // Filter pills: wrap cleanly onto a second row when the sidebar is narrow
            // instead of clipping trailing pills behind a horizontal scroll view.
            WrappingFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                ForEach(LibraryFilter.allCases) { filter in
                    let selected = library.filter == filter
                    let count = library.count(for: filter)
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            library.filter = filter
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(filter.displayName(l))
                                .font(selected ? Theme.TypeScale.toolbarActionSemibold : Theme.TypeScale.toolbarAction)
                            if count > 0 {
                                Text("\(count)")
                                    .font(Theme.TypeScale.microBadgeMono)
                                    .foregroundStyle(selected ? Theme.accent : .secondary)
                            }
                        }
                        .foregroundStyle(selected ? Theme.accent : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            selected ? Theme.accentTint : Theme.subtleFill,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                selected ? Theme.accentBorder : Theme.hairline,
                                lineWidth: 1
                            )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .padding(.bottom, 6)

            if !library.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || library.favoritesOnly {
                HStack {
                    Text(l.tf("library.matchCount", filtered.count))
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.t("library.clearFilters")) {
                        library.searchQuery = ""
                        library.favoritesOnly = false
                        library.filter = .all
                    }
                    .buttonStyle(.plain)
                    .font(Theme.TypeScale.metaCaptionMedium)
                    .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 4)
            }

            List(selection: selectionBinding) {
                ForEach(grouped, id: \.group) { group in
                    Section(l.t(group.group.titleKey)) {
                        ForEach(group.items) { recording in
                            recordingRow(recording, in: group.group)
                                .tag(recording.id)
                                .contextMenu { contextMenu(recording) }
                        }
                    }
                }
                if grouped.isEmpty {
                    VStack(spacing: 8) {
                        Text(hasActiveFilter
                             ? l.t("library.noMatches")
                             : l.t("library.empty"))
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if hasActiveFilter {
                            Button(l.t("library.clearFilters")) {
                                library.searchQuery = ""
                                library.favoritesOnly = false
                                library.filter = .all
                            }
                            .buttonStyle(SoftButtonStyle())
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            }
            .listStyle(.sidebar)

            Divider()
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        intelligence.generateDigest(weekly: false)
                    } label: {
                        Label(l.t("digest.daily"), systemImage: "calendar")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .focusEffectDisabled()
                    .disabled(intelligence.state(for: .digest).isRunning)

                    Button {
                        intelligence.generateDigest(weekly: true)
                    } label: {
                        Label(l.t("digest.weekly"), systemImage: "calendar.badge.clock")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .focusEffectDisabled()
                    .disabled(intelligence.state(for: .digest).isRunning)

                    if intelligence.state(for: .digest).isRunning {
                        ProgressView().controlSize(.small)
                        Button {
                            intelligence.cancelTask(.digest)
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(Theme.TypeScale.metaCaptionSemibold)
                        }
                        .buttonStyle(SoftButtonStyle(destructive: true))
                        .controlSize(.small)
                        .help(l.t("askPet.stopReading"))
                    } else if !intelligence.digestFiles.isEmpty {
                        Button {
                            if let first = intelligence.digestFiles.first {
                                intelligence.openDigest(first)
                            }
                        } label: {
                            Image(systemName: "doc.text")
                                .font(Theme.TypeScale.toolbarActionRegular)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                        .help(l.t("digest.history"))
                    }
                }
                if let status = intelligence.digestStatus {
                    let isSuccess = intelligence.digestSavedURL != nil
                    HStack(spacing: 6) {
                        Button {
                            if isSuccess {
                                intelligence.revealSavedDigest()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isSuccess
                                      ? "checkmark.circle.fill"
                                      : "exclamationmark.triangle.fill")
                                    .font(Theme.TypeScale.metaCaption)
                                Text(status)
                                    .font(Theme.TypeScale.metaCaptionMedium)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!isSuccess)

                        Spacer(minLength: 0)

                        Button {
                            intelligence.dismissDigestStatus()
                        } label: {
                            Image(systemName: "xmark")
                                .font(Theme.TypeScale.microBadgeBold)
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(isSuccess ? Color.green : Theme.recordRed)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        (isSuccess ? Color.green : Theme.recordRed).opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .onAppear {
                intelligence.loadDigestHistory()
            }
            .sheet(isPresented: $intelligence.showDigestSheet) {
                DigestViewerSheet(l: l)
                    .environmentObject(intelligence)
                    .environmentObject(appState)
            }

            Divider()
            HStack(spacing: 6) {
                Button {
                    appState.openDataFolder()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive")
                            .font(Theme.TypeScale.metaCaption)
                        Text("\(appState.currentDataDirectoryURL.lastPathComponent) · \(RecordingStore.formatBytes(library.storageBytes))")
                            .font(Theme.TypeScale.metaCaption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "folder")
                            .font(Theme.TypeScale.toolbarActionRegular)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(l.t("settings.openDataFolder"))

                Button {
                    appState.openSettingsWindow(tab: "storage")
                } label: {
                    Image(systemName: "gearshape")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(l.t("settings.storage"))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(l.t("library.title"))
        .navigationSplitViewColumnWidth(
                min: MainWindowLayoutPolicy.sidebarMinWidth,
                ideal: MainWindowLayoutPolicy.sidebarIdealWidth,
                max: MainWindowLayoutPolicy.sidebarMaxWidth)
    }

    private func recordingRow(_ recording: Recording, in group: LibraryGroup) -> some View {
        let isSelected = library.selectedRecordingID == recording.id
        let iconColor = recording.kind.accentColor
        let timeLabel = Self.rowTimeLabel(recording, in: group)
        let matchSnippet = library.searchSnippet(for: recording.id)
        let isFinalizingAudio = session.finalizingRecordingID == recording.id
        let isGeneratingAI = intelligence.isGenerating(recordingID: recording.id)
        let isProcessing = isFinalizingAudio || isGeneratingAI
        return HStack(spacing: 10) {
            if isProcessing {
                SidebarProcessingIcon(
                    color: isSelected ? .white : iconColor,
                    systemImage: isFinalizingAudio ? recording.kind.systemImage : "sparkles"
                )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? Color.white.opacity(0.92) : iconColor.opacity(0.13))
                        .frame(width: 28, height: 28)
                    Image(systemName: recording.kind.systemImage)
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(iconColor)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(recording.title)
                    .font(Theme.TypeScale.listTitle)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(timeLabel)
                        .font(Theme.TypeScale.metaMono)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                    if isFinalizingAudio {
                        Text("· \(l.t("sidebar.finalizing"))")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .foregroundStyle(isSelected ? Color.white : iconColor)
                            .lineLimit(1)
                    } else if isGeneratingAI {
                        Text("· \(l.t("sidebar.generating"))")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .foregroundStyle(isSelected ? Color.white : Theme.accent)
                            .lineLimit(1)
                    }
                }
                if let matchSnippet {
                    Text(matchSnippet)
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Theme.accent.opacity(0.9))
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            if recording.isFavorite {
                Image(systemName: "star.fill")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(isSelected ? .white : .orange)
            }
        }
        .padding(.vertical, 3)
    }

    private static let timeOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static func rowTimeLabel(_ recording: Recording, in group: LibraryGroup) -> String {
        let calendar = Calendar.current
        let useTimeOnly = group == .today
            || group == .yesterday
            || calendar.isDateInToday(recording.startedAt)
            || calendar.isDateInYesterday(recording.startedAt)
        let stamp = useTimeOnly
            ? timeOnlyFormatter.string(from: recording.startedAt)
            : rowDateFormatter.string(from: recording.startedAt)
        if let endedAt = recording.endedAt, endedAt > recording.startedAt {
            let secs = endedAt.timeIntervalSince(recording.startedAt)
            let mins = max(1, Int((secs / 60).rounded()))
            let dur = mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m"
            return "\(stamp) · \(dur)"
        }
        return stamp
    }

    @ViewBuilder
    private func contextMenu(_ recording: Recording) -> some View {
        Button(l.t("action.rename")) { library.beginRename(recording) }
        Button(recording.isFavorite ? l.t("action.unfavorite")
                                     : l.t("action.favorite")) {
            library.toggleFavorite(recording)
        }
        // Export menu renders from the registry (blueprint §3.3):
        // top-level targets, then the audio submenu, in registry order.
        ForEach(ExportRegistry.topLevel) { target in
            Button(l.t(target.titleKey)) { library.export(target, recording: recording) }
        }
        Menu(l.t("action.exportAudio")) {
            ForEach(ExportRegistry.audioMenu) { target in
                Button(l.t(target.titleKey)) { library.export(target, recording: recording) }
            }
        }
        ForEach(ExportRegistry.topLevelAfterAudio) { target in
            Button(l.t(target.titleKey)) { library.export(target, recording: recording) }
        }
        if recording.kind != .screenWatch {
            Button(l.t("action.retranscribe")) {
                appState.requestRetranscribe(recording)
            }
            .disabled(session.isActive || session.isImportingMedia)
        }
        Divider()
        Button(l.t("action.delete"), role: .destructive) {
            library.deletingRecording = recording
        }
        .disabled(!appState.canDeleteRecording(recording))
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { library.selectedRecordingID },
            set: { library.select(id: $0) }
        )
    }
}

private struct SidebarPetStatusPill: View {
    let appState: AppState
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var settings: AppSettings
    let l: L10n

    @State private var anchorView: NSView?

    private var statusInfo: (dot: Color, title: String, actionLabel: String) {
        if !settings.showOctopusPet {
            return (.secondary, l.t("pet.sidebarHidden"), l.t("pet.sidebarRecall"))
        }
        if let att = perception.attached {
            let name = att.appName.isEmpty ? att.sourceLabel : att.appName
            if perception.attachedOffSpace {
                return (.orange, l.tf("pet.sidebarOffSpace", name), l.t("pet.sidebarSwitch"))
            }
            return (Theme.accent, l.tf("pet.sidebarAttached", name), l.t("pet.sidebarSwitch"))
        }
        return (Theme.memoAccent, l.t("pet.sidebarFree"), l.t("pet.sidebarRecall"))
    }

    var body: some View {
        let info = statusInfo
        Button {
            if let anchorView {
                appState.pet.showSidebarQuickMenu(from: anchorView, appState: appState)
            } else {
                appState.pet.recallPetToUser(appState: appState, nearMainWindow: true)
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(info.dot)
                    .frame(width: 6.5, height: 6.5)
                Text(info.title)
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(info.actionLabel)
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(info.dot == .secondary ? Color.secondary : info.dot)
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(Theme.TypeScale.microBadgeBold)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(
                Theme.subtleFill,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(l.tf("pet.sidebarHelp", settings.petSummonHotKeyTokens.joined()))
        .background(
            SidebarMenuAnchorRepresentable(anchorView: $anchorView)
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        )
    }
}

private struct SidebarMenuAnchorRepresentable: NSViewRepresentable {
    @Binding var anchorView: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if self.anchorView !== view {
                self.anchorView = view
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if anchorView !== nsView {
            DispatchQueue.main.async {
                self.anchorView = nsView
            }
        }
    }
}

/// Animated rotating arc + pulsing emblem shown only on sidebar rows whose audio
/// finalization or post-session AI generation is actively running.
private struct SidebarProcessingIcon: View {
    let color: Color
    let systemImage: String

    @State private var spinning = false
    @State private var pulsing = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(pulsing ? 0.22 : 0.11))
                .frame(width: 28, height: 28)
            Circle()
                .trim(from: 0.08, to: 0.72)
                .stroke(
                    color.opacity(0.85),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                )
                .frame(width: 22, height: 22)
                .rotationEffect(.degrees(spinning ? 360 : 0))
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .scaleEffect(pulsing ? 1.05 : 0.92)
        }
        .onAppear {
            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                spinning = true
            }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}

private struct DigestViewerSheet: View {
    let l: L10n
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "calendar.badge.clock")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                Text(intelligence.activeDigestTitle.isEmpty
                     ? l.t("digest.viewerTitle")
                     : intelligence.activeDigestTitle)
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                if !intelligence.digestFiles.isEmpty {
                    Menu {
                        ForEach(intelligence.digestFiles, id: \.path) { fileURL in
                            Button(fileURL.deletingPathExtension().lastPathComponent) {
                                intelligence.openDigest(fileURL)
                            }
                        }
                    } label: {
                        Label(l.t("digest.history"), systemImage: "clock.arrow.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                Button {
                    appState.copyText(intelligence.activeDigestMarkdown)
                } label: {
                    Label(l.t("minutes.copy"), systemImage: "doc.on.doc")
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)

                if intelligence.digestSavedURL != nil {
                    Button {
                        intelligence.revealSavedDigestInFinder()
                    } label: {
                        Label(l.t("digest.revealFinder"), systemImage: "folder")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }

                Button(l.t("action.close")) {
                    dismiss()
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            }

            Divider()

            if intelligence.activeDigestMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 8) {
                    Text(l.t("digest.emptyHistory"))
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    RichMarkdownView(markdown: intelligence.activeDigestMarkdown)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 540)
    }
}
