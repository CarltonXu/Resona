import SwiftUI
import UniformTypeIdentifiers

extension RecordingKind {
    /// Row/badge accent per kind (imported media gets its own tone
    /// instead of borrowing the memo color).
    var accentColor: Color {
        switch self {
        case .meeting: return Theme.accent
        case .memo: return Theme.memoAccent
        case .imported: return Theme.accent.opacity(0.65)
        case .screenWatch: return Theme.accentSecondary
        }
    }
}

struct MainView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var setup: SetupStore
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var wasNarrowWindow: Bool?

    private var l: L10n { settings.l10n }

    var body: some View {
        Group {
            if setup.showOnboarding {
                OnboardingView(settings: settings, setup: setup)
                    .environmentObject(appState)
                    .environmentObject(session)
                    .preferredColorScheme(colorScheme)
            } else {
                mainWorkspace
            }
        }
        .frame(minWidth: MainWindowLayoutPolicy.minWindowWidth,
               minHeight: MainWindowLayoutPolicy.minWindowHeight)
        .background(MainWindowConfigurator())
    }

    private var mainWorkspace: some View {
        GeometryReader { geo in
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } detail: {
                GeometryReader { detailGeo in
                    detailContent(width: detailGeo.size.width)
                }
            }
            .onAppear { applySidebarBand(windowWidth: geo.size.width) }
            .onChange(of: geo.size.width) { _, width in
                applySidebarBand(windowWidth: width)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            session.handleDroppedMediaProviders(providers)
        }
        .sheet(isPresented: $appState.showUpdateSheet) {
            UpdateSheetView(updater: appState.updater)
                .environmentObject(appState)
                .environmentObject(session)
        }
        .sheet(item: $appState.taggingSegment) { seg in
            SpeakerTagSheet(segment: seg)
                .environmentObject(appState)
                .environmentObject(session)
        }
        .alert(l.t("action.rename"), isPresented: renamePresented) {
            TextField(l.t("action.rename"), text: $library.renameDraft)
            Button(l.t("action.cancel"), role: .cancel) {
                library.renamingRecordingID = nil
            }
            Button(l.t("action.save")) { library.commitRename() }
        }
        .confirmationDialog(
            l.t("action.confirmDeleteTitle"),
            isPresented: deletePresented,
            titleVisibility: .visible
        ) {
            Button(l.t("action.delete"), role: .destructive) {
                if let recording = library.deletingRecording {
                    library.delete(recording)
                }
            }
            Button(l.t("action.cancel"), role: .cancel) {
                library.deletingRecording = nil
            }
        } message: {
            Text(l.t("action.confirmDeleteBody"))
        }
    }

    /// Auto-collapse/restore the sidebar only when the window
    /// crosses the narrow band, so a manual toggle inside a
    /// band is never fought by the resize handler.
    private func applySidebarBand(windowWidth: Double) {
        let narrow = MainWindowLayoutPolicy.sidebarCollapsed(
            windowWidth: windowWidth)
        guard wasNarrowWindow != narrow else { return }
        wasNarrowWindow = narrow
        columnVisibility = narrow ? .detailOnly : .all
    }

    private func detailContent(width: Double) -> some View {
        let pad = MainWindowLayoutPolicy.detailPadding(
            detailWidth: width)
        return Group {
            if session.isActive && session.viewingLiveSession {
                let showSprouts = !intelligence.liveSprouts.isEmpty
                    || intelligence.state(for: .copilot).isRunning
                    || intelligence.scoutFailureNotice != nil
                let placement = MainWindowLayoutPolicy.panelPlacement(
                    detailWidth: width, panelWidth: 330)
                ZStack(alignment: .trailing) {
                HStack(spacing: 14) {
                    VStack(spacing: 14) {
                        StatusCard(settings: settings, setup: setup)
                        transcriptCard
                        if let notice = session.deviceNotice {
                            deviceNoticeBanner(notice)
                        }
                        if let notice = session.echoNotice {
                            echoNoticeBanner(notice)
                        }
                        if let error = appState.lastError {
                            errorBanner(error)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    if showSprouts && placement == .side {
                        LiveSproutPanel()
                            .frame(width: 330)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                if showSprouts && placement == .overlay {
                    LiveSproutPanel()
                        .frame(width: MainWindowLayoutPolicy
                            .overlayPanelWidth(detailWidth: width,
                                               panelWidth: 330))
                        .frame(maxHeight: .infinity)
                        .shadow(color: .black.opacity(0.18),
                                radius: 18, x: -6, y: 0)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                }
                .padding(.horizontal, pad)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.window)
            } else if let recording = library.selectedRecording {
                let showInspector = appState.insightExpanded
                    || appState.qaExpanded
                let placement = MainWindowLayoutPolicy.panelPlacement(
                    detailWidth: width, panelWidth: 356)
                ZStack(alignment: .trailing) {
                HStack(spacing: 14) {
                    VStack(spacing: 14) {
                        topActionHeader
                        if session.isImportingMedia {
                            importProgressBanner
                        } else {
                            PlaybackBar(recording: recording, player: library.playback)
                        }
                        transcriptCard
                        if let error = appState.lastError {
                            errorBanner(error)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    if showInspector && placement == .side {
                        AIInspectorPanel()
                            .frame(width: 356)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                if showInspector && placement == .overlay {
                    AIInspectorPanel()
                        .frame(width: MainWindowLayoutPolicy
                            .overlayPanelWidth(detailWidth: width,
                                               panelWidth: 356))
                        .frame(maxHeight: .infinity)
                        .shadow(color: .black.opacity(0.18),
                                radius: 18, x: -6, y: 0)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                }
                .padding(.horizontal, pad)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.window)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        if session.isImportingMedia {
                            importProgressBanner
                        }
                        StatusCard(settings: settings, setup: setup)
                        HomeOverviewCard(setup: setup)
                        if let error = appState.lastError {
                            errorBanner(error)
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.top, 10)
                    .padding(.bottom, 20)
                }
                .background(Theme.window)
            }
        }
        .navigationTitle(detailTitle)
        .toolbar {
            if session.isActive && !session.viewingLiveSession {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        session.returnToLiveSession()
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(session.isRecording ? Theme.recordRed : Color.orange)
                                .frame(width: 7, height: 7)
                            LiveElapsedText(meter: session.meter)
                                .font(.caption2.monospacedDigit().weight(.semibold))
                            Text(l.t("recording.returnToLive"))
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(Theme.recordRed)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.recordRed.opacity(0.11), in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.recordRed.opacity(0.32), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                UpdateToolbarBadge(updater: appState.updater, l: l) {
                    appState.showUpdateSheet = true
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.chooseAndImportMedia()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 26, height: 26, alignment: .center)
                        .background(Theme.accentTint, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(session.isActive || session.isFinalizing || session.isImportingMedia || !setup.engineReady)
                .help(l.t("import.help"))
            }
            ToolbarItem(placement: .primaryAction) {
                Image(systemName: setup.hasMicrophoneDevice
                      ? "mic.fill" : "mic.slash.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(setup.hasMicrophoneDevice
                                     ? Theme.memoAccent : Color.orange)
                    .frame(width: 26, height: 26, alignment: .center)
                    .background(
                        (setup.hasMicrophoneDevice
                         ? Theme.memoAccent : Color.orange).opacity(0.14),
                        in: Circle()
                    )
                    .help(setup.hasMicrophoneDevice
                          ? (setup.micDeviceName.isEmpty
                             ? l.t("session.mic") : setup.micDeviceName)
                          : l.t("status.noMicBanner"))
            }
            ToolbarItem(placement: .primaryAction) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(intelligence.isConfigured
                                     ? Theme.accent : Theme.accent.opacity(0.45))
                    .frame(width: 26, height: 26, alignment: .center)
                    .background(Theme.accentTint, in: Circle())
                    .help(appState.translationStatus)
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 26, height: 26, alignment: .center)
                        .background(Theme.accentTint, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(l.t("menu.settings"))
            }
        }
    }

    private var topActionHeader: some View {
        HStack(spacing: 12) {
            if session.isActive && session.viewingLiveSession {
                HStack(spacing: 8) {
                    Circle()
                        .fill(session.isRecording ? Theme.recordRed : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(session.currentKind.displayName(l))
                        .font(.subheadline.weight(.semibold))
                    LiveElapsedText(meter: session.meter)
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            } else if let rec = library.selectedRecording {
                Button {
                    library.select(id: nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text(l.t("nav.workspace"))
                            .font(.callout.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Theme.subtleFill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(rec.title)
            } else {
                Text(l.t("app.tagline"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if session.isActive && session.viewingLiveSession {
                HStack(spacing: 8) {
                    Button {
                        session.togglePause()
                    } label: {
                        Label(session.isPaused ? l.t("session.resume") : l.t("session.pause"),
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
            } else {
                HStack(spacing: 10) {
                    HoverExpandToolbarButton(
                        title: l.t("import.button"),
                        systemImage: "square.and.arrow.down",
                        isPrimary: false,
                        accentColor: Theme.accent,
                        isDisabled: session.isImportingMedia || session.isFinalizing || !setup.engineReady
                    ) {
                        session.chooseAndImportMedia()
                    }
                    .help(l.t("import.help"))

                    HoverExpandToolbarButton(
                        title: l.t("session.memo"),
                        systemImage: "waveform.badge.mic",
                        isPrimary: false,
                        accentColor: Theme.memoAccent,
                        isDisabled: !setup.hasMicrophoneDevice || session.isFinalizing
                    ) {
                        session.toggleMemo()
                    }
                    .help(setup.hasMicrophoneDevice
                          ? l.t("session.startMemo")
                          : l.t("error.noMicDevice"))

                    HoverExpandToolbarButton(
                        title: l.t("session.startMeeting"),
                        systemImage: "mic.fill",
                        isPrimary: true,
                        isDisabled: session.isFinalizing
                    ) {
                        session.toggle()
                    }
                }
            }
        }
    }

    private var detailTitle: String {
        if session.isActive {
            return session.currentKind.displayName(l)
        }
        return library.selectedRecording == nil ? "Resona" : ""
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var renamePresented: Binding<Bool> {
        Binding(
            get: { library.renamingRecordingID != nil },
            set: { if !$0 { library.renamingRecordingID = nil } }
        )
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { library.deletingRecording != nil },
            set: { if !$0 { library.deletingRecording = nil } }
        )
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        // Grouping/filtering once per body evaluation (it used to
        // run twice: ForEach + isEmpty, each re-filtering the list).
        let grouped = groupedRecordings
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accentGradient)
                        .frame(width: 34, height: 34)
                        .shadow(color: Theme.accent.opacity(0.28), radius: 6, y: 2)
                    ResonanceWave(level: 0.55, active: session.isRecording, color: .white)
                        .frame(width: 22, height: 14)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Resona").font(.headline.weight(.bold))
                    Text(l.t("app.tagline"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 8)

            HStack(spacing: 4) {
                ForEach(LibraryFilter.allCases) { filter in
                    let selected = library.filter == filter
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            library.filter = filter
                        }
                    } label: {
                        Text(filter.displayName(l))
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Theme.surface : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .shadow(color: selected ? .black.opacity(0.06) : .clear,
                                    radius: 2, y: 1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            .padding(3)
            .background(Theme.subtleFill,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary).font(.caption)
                TextField(l.t("library.search"), text: $library.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !library.searchQuery.isEmpty {
                    Button {
                        library.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            List(selection: selectionBinding) {
                ForEach(grouped, id: \.group) { group in
                    Section(l.t(group.group.titleKey)) {
                        ForEach(group.items) { recording in
                            recordingRow(recording)
                                .tag(recording.id)
                                .contextMenu { contextMenu(recording) }
                        }
                    }
                }
                if grouped.isEmpty {
                    Text(l.t("library.empty"))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.vertical, 16)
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
                    }
                }
                if let status = intelligence.digestStatus {
                    Text(status)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
            HStack {
                Image(systemName: "internaldrive").font(.caption2)
                Text(library.storageLabel).font(.caption2)
                Spacer()
                Button {
                    appState.openDataFolder()
                } label: {
                    Image(systemName: "folder")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help(l.t("settings.openDataFolder"))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(l.t("library.title"))
        .navigationSplitViewColumnWidth(
                min: MainWindowLayoutPolicy.sidebarMinWidth,
                ideal: MainWindowLayoutPolicy.sidebarIdealWidth,
                max: MainWindowLayoutPolicy.sidebarMaxWidth)
    }

    private var groupedRecordings: [(group: LibraryGroup, items: [Recording])] {
        LibraryGrouping.grouped(library.filteredRecordings, now: Date(), calendar: .current)
    }

    private func recordingRow(_ recording: Recording) -> some View {
        let iconColor = recording.kind.accentColor
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(iconColor.opacity(0.13))
                    .frame(width: 28, height: 28)
                Image(systemName: recording.kind.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(recording.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(Self.rowDate(recording.startedAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if recording.isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 3)
    }

    private static let rowDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static func rowDate(_ date: Date) -> String {
        rowDateFormatter.string(from: date)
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
        Divider()
        Button(l.t("action.delete"), role: .destructive) {
            library.deletingRecording = recording
        }
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { library.selectedRecordingID },
            set: { library.select(id: $0) }
        )
    }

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

    private var importProgressBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.tf("import.title", session.importMediaTitle))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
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
    private func deviceNoticeBanner(_ notice: String) -> some View {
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
    private func echoNoticeBanner(_ notice: String) -> some View {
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

    private func errorBanner(_ error: String) -> some View {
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
            }
        }
        .foregroundStyle(Theme.recordRed)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.recordRed.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var transcriptCard: some View {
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
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(appState.displayedSegments) { segment in
                                SegmentRow(segment: segment).id(segment.id)
                            }
                            if appState.displayedSegments.isEmpty {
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
}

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
                                Text(sprout.text)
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

/// Side-by-side right inspector panel hosting AI Insight and Recording Q&A
/// at full vertical height alongside the transcript.
struct AIInspectorPanel: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    tabPill(
                        title: l.t("insight.title"),
                        icon: "sparkles",
                        color: Theme.accent,
                        active: appState.insightExpanded
                    ) {
                        appState.insightExpanded = true
                        appState.qaExpanded = false
                    }
                    tabPill(
                        title: l.t("qa.title"),
                        icon: "questionmark.bubble.fill",
                        color: Theme.memoAccent,
                        active: !appState.insightExpanded && appState.qaExpanded
                    ) {
                        appState.insightExpanded = false
                        appState.qaExpanded = true
                    }
                }
                .padding(3)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        appState.insightExpanded = false
                        appState.qaExpanded = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Theme.subtleFill, in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().opacity(0.6)

            if appState.insightExpanded {
                InsightCard()
            } else {
                QACard()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cardStyle()
    }

    private func tabPill(
        title: String,
        icon: String,
        color: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? color : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    active ? Theme.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// Insight ("发芽") content inside the right AI inspector panel.
struct InsightCard: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Theme.accentTint)
                            .frame(width: 30, height: 30)
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.t("insight.title"))
                            .font(.subheadline.weight(.semibold))
                        if let insight = library.selectedInsight {
                            Text(l.tf("insight.generatedBy", insight.model))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if library.selectedInsights.count > 1 {
                        HStack(spacing: 4) {
                            Button {
                                library.selectedInsightIndex = min(
                                    library.selectedInsights.count - 1,
                                    library.selectedInsightIndex + 1
                                )
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.caption2.weight(.semibold))
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .disabled(library.selectedInsightIndex >= library.selectedInsights.count - 1)

                            Text("\(library.selectedInsights.count - library.selectedInsightIndex)/\(library.selectedInsights.count)")
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                                .fixedSize()

                            Button {
                                library.selectedInsightIndex = max(0, library.selectedInsightIndex - 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .disabled(library.selectedInsightIndex <= 0)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Theme.subtleFill, in: Capsule())
                        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                        .fixedSize()
                    }
                }

                HStack(spacing: 8) {
                    if intelligence.state(for: .insight).isRunning {
                        ProgressView().controlSize(.small)
                    } else if library.selectedInsight == nil {
                        Button {
                            intelligence.generateInsight()
                        } label: {
                            Label(l.t("insight.generate"), systemImage: "wand.and.stars")
                                .lineLimit(1)
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .focusEffectDisabled()
                        .fixedSize()
                    } else {
                        Button {
                            intelligence.generateInsight()
                        } label: {
                            Label(l.t("insight.regenerate"), systemImage: "arrow.clockwise")
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .focusEffectDisabled()
                        .fixedSize()
                    }

                    if let insight = library.selectedInsight, !insight.todos.isEmpty {
                        Button {
                            intelligence.copyTodos()
                        } label: {
                            Label(l.t("action.copyTodos"), systemImage: "checklist")
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .focusEffectDisabled()
                        .fixedSize()
                    }
                    Spacer()
                }
            }

            Divider().opacity(0.55).padding(.vertical, 12)
            ScrollView {
                insightBody
            }
            .frame(maxHeight: .infinity)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var insightBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let insight = library.selectedInsight {
                Text(insight.summary)
                    .font(.body)
                    .lineSpacing(4)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                if !insight.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(insight.tags, id: \.self) { tag in
                                Text("# \(tag)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Theme.accentTint, in: Capsule())
                                    .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 0.8))
                            }
                        }
                    }
                }

                if !insight.todos.isEmpty || !insight.ideas.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if !insight.todos.isEmpty {
                            insightList(title: l.t("insight.todos"), items: insight.todos,
                                        systemImage: "checklist", itemIcon: "checkmark.square",
                                        iconColor: Theme.accent)
                        }
                        if !insight.ideas.isEmpty {
                            insightList(title: l.t("insight.ideas"), items: insight.ideas,
                                        systemImage: "lightbulb.fill", itemIcon: "sparkle",
                                        iconColor: .orange)
                        }
                    }
                }
            } else if intelligence.isConfigured {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars.inverse")
                        .foregroundStyle(Theme.accent)
                    Text(l.t("insight.prompt"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(l.t("insight.notConfigured"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = intelligence.state(for: .insight).errorMessage {
                Text(error).font(.callout).foregroundStyle(Theme.recordRed)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func insightList(
        title: String,
        items: [String],
        systemImage: String,
        itemIcon: String,
        iconColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(iconColor)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: itemIcon)
                        .font(.caption)
                        .foregroundStyle(iconColor)
                        .padding(.top, 3)
                    Text(item)
                        .font(.callout)
                        .lineSpacing(2)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(iconColor.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(iconColor.opacity(0.16), lineWidth: 1)
        )
    }
}

/// Dedicated Q&A card for asking questions grounded in the selected recording.
struct QACard: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.caption)
                        .foregroundStyle(Theme.memoAccent)
                    TextField(l.t("qa.placeholder"), text: $intelligence.qaQuestion)
                        .textFieldStyle(.plain)
                        .onSubmit { intelligence.askQuestion() }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                if intelligence.state(for: .questionAnswer).isRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        intelligence.askQuestion()
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(PrimaryPillButtonStyle(
                        tint: LinearGradient(
                            colors: [Theme.memoAccent, Theme.accent],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    ))
                    .help(l.t("qa.ask"))
                }
            }

            if let err = intelligence.state(for: .questionAnswer).errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Theme.recordRed)
            }

            if !library.selectedQAs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(library.selectedQAs) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "person.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(entry.question)
                                        .font(.callout.weight(.semibold))
                                    Spacer()
                                    Button {
                                        appState.copyText(entry.answer)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(l.t("qa.copyAnswer"))
                                }
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "quote.bubble.fill")
                                        .font(.caption)
                                        .foregroundStyle(Theme.memoAccent)
                                        .padding(.top, 2)
                                    Text(entry.answer)
                                        .font(.callout)
                                        .lineSpacing(3)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.memoAccent.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Theme.memoAccent.opacity(0.20), lineWidth: 1)
                            )
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SegmentRow: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var library: LibraryStore
    let segment: Segment

    private var l: L10n { settings.l10n }
    private var isActiveLine: Bool {
        library.activePlaybackSegmentID == segment.id
    }
        private var trackColor: Color {
        Theme.speakerColor(for: segment)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(trackColor.opacity(0.14))
                    .frame(width: 28, height: 28)
                Text(l.t(segment.track == .system
                         ? "track.systemShort" : "track.micShort"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(trackColor)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Button {
                        if !segment.isPartial {
                            appState.taggingSegment = segment
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(segment.speakerName ?? segment.track.displayName(l))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(trackColor)
                            if let role = segment.speakerRole, !role.isEmpty {
                                Text("· \(role)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(trackColor.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(segment.isPartial)

                    Text(segment.timeLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if isActiveLine {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.accent)
                    }
                }
                if settings.showOriginal {
                    originalTextView
                }
                if settings.showTranslation {
                    if let translation = segment.translation, !translation.isEmpty {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(trackColor.opacity(0.65))
                                .frame(width: 3)
                            if !session.isActive && library.playback.hasAudio {
                                if isActiveLine {
                                    KaraokeTextLine(
                                        text: translation,
                                        segment: segment,
                                        playback: library.playback,
                                        highlightColor: trackColor,
                                        textColor: .secondaryLabelColor,
                                        font: .systemFont(ofSize: 12),
                                        fillAlpha: 0.14,
                                        headAlpha: 0.26
                                    )
                                } else {
                                    InteractiveTranscriptText(
                                        text: translation,
                                        progress: 0,
                                        highlightColor: trackColor,
                                        textColor: .secondaryLabelColor,
                                        font: .systemFont(ofSize: 12),
                                        fillAlpha: 0.14,
                                        headAlpha: 0.26
                                    ) { utf16Offset in
                                        seekAndPlay(offset: utf16Offset, in: translation)
                                    }
                                }
                            } else {
                                Text(translation)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(2)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.subtleFill,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if let error = segment.translationError {
                        Text(l.tf("transcript.translationFailed", error))
                            .font(.caption).foregroundStyle(Theme.recordRed)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            isActiveLine ? Theme.accentTint : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isActiveLine ? Theme.accentBorder : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !session.isActive, !segment.isPartial,
                  library.playback.hasAudio else { return }
            library.playback.seek(to: segment.start)
            library.playback.play()
        }
    }

    @ViewBuilder
    private var originalTextView: some View {
        if segment.isPartial {
            HStack(spacing: 4) {
                Text(segment.text)
                    .font(.body.italic())
                    .foregroundStyle(.secondary)
                Text("…").foregroundStyle(.secondary)
            }
        } else if !session.isActive && library.playback.hasAudio {
            if isActiveLine {
                KaraokeTextLine(
                    text: segment.text,
                    segment: segment,
                    playback: library.playback,
                    highlightColor: trackColor,
                    textColor: .labelColor,
                    font: .systemFont(ofSize: NSFont.systemFontSize),
                    fillAlpha: 0.20,
                    headAlpha: 0.36
                )
            } else {
                InteractiveTranscriptText(
                    text: segment.text,
                    progress: 0,
                    highlightColor: trackColor,
                    textColor: .labelColor,
                    font: .systemFont(ofSize: NSFont.systemFontSize),
                    fillAlpha: 0.20,
                    headAlpha: 0.36
                ) { utf16Offset in
                    seekAndPlay(offset: utf16Offset, in: segment.text)
                }
            }
        } else {
            Text(segment.text)
                .font(.body)
                .lineSpacing(2)
        }
    }

    private func seekAndPlay(offset: Int, in text: String) {
        let fraction = TranscriptTiming.fraction(atUTF16Offset: offset, in: text)
        let span = max(segment.end - segment.start, 0.2)
        library.playback.seek(to: segment.start + fraction * span)
        library.playback.play()
    }
}

/// Only the single currently playing segment observes PlaybackController's
/// 12.5 Hz clock, keeping CPU usage near zero for all other rows.
private struct KaraokeTextLine: View {
    let text: String
    let segment: Segment
    @ObservedObject var playback: PlaybackController
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double

    var body: some View {
        let span = max(segment.end - segment.start, 0.2)
        let progress = min(max((playback.currentTime - segment.start) / span, 0), 1)
        InteractiveTranscriptText(
            text: text,
            progress: progress,
            highlightColor: highlightColor,
            textColor: textColor,
            font: font,
            fillAlpha: fillAlpha,
            headAlpha: headAlpha
        ) { utf16Offset in
            let fraction = TranscriptTiming.fraction(atUTF16Offset: utf16Offset, in: text)
            playback.seek(to: segment.start + fraction * span)
            playback.play()
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore

    private var l: L10n { settings.l10n }

    private var sections: [(id: String, title: String, icon: String)] {
        [
            ("general", l.t("settings.general"), "gearshape"),
            ("capture", l.t("settings.capture"), "waveform"),
            ("overlay", l.t("settings.overlay"), "captions.bubble"),
            ("ai", l.t("settings.ai"), "sparkles"),
            ("connectors", l.t("settings.connectors"), "point.3.connected.trianglepath.dotted"),
            ("engine", l.t("settings.engine"), "cpu"),
            ("about", l.t("settings.about"), "info.circle"),
        ]
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(sections, id: \.id) { section in
                    let selected = appState.settingsTab == section.id
                    Button {
                        appState.settingsTab = section.id
                    } label: {
                        Label(section.title, systemImage: section.icon)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Theme.accent : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Theme.accentTint : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 184)
            .background(Theme.subtleFill)

            Divider()

            Group {
                switch appState.settingsTab {
                case "capture": captureTab
                case "overlay": subtitleTab
                case "ai": aiTab
                case "connectors": connectorsTab
                case "engine": engineTab
                case "about": aboutTab
                default: generalTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 980,
               minHeight: 600, idealHeight: 650, maxHeight: 820)
        .background(SettingsWindowConfigurator())
        .preferredColorScheme(colorScheme)
        .transaction { $0.animation = nil }
    }

    private var topActionHeader: some View {
        HStack(spacing: 12) {
            if session.isActive && session.viewingLiveSession {
                HStack(spacing: 8) {
                    Circle()
                        .fill(session.isRecording ? Theme.recordRed : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(session.currentKind.displayName(l))
                        .font(.subheadline.weight(.semibold))
                    LiveElapsedText(meter: session.meter)
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            } else if let rec = library.selectedRecording {
                Button {
                    library.select(id: nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text(l.t("nav.workspace"))
                            .font(.callout.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Theme.subtleFill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(rec.title)
            } else {
                Text(l.t("app.tagline"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if session.isActive && session.viewingLiveSession {
                HStack(spacing: 8) {
                    Button {
                        session.togglePause()
                    } label: {
                        Label(session.isPaused ? l.t("session.resume") : l.t("session.pause"),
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
            } else {
                HStack(spacing: 10) {
                    HoverExpandToolbarButton(
                        title: l.t("import.button"),
                        systemImage: "square.and.arrow.down",
                        isPrimary: false,
                        accentColor: Theme.accent,
                        isDisabled: session.isImportingMedia || session.isFinalizing || !setup.engineReady
                    ) {
                        session.chooseAndImportMedia()
                    }
                    .help(l.t("import.help"))

                    HoverExpandToolbarButton(
                        title: l.t("session.memo"),
                        systemImage: "waveform.badge.mic",
                        isPrimary: false,
                        accentColor: Theme.memoAccent,
                        isDisabled: !setup.hasMicrophoneDevice || session.isFinalizing
                    ) {
                        session.toggleMemo()
                    }
                    .help(setup.hasMicrophoneDevice
                          ? l.t("session.startMemo")
                          : l.t("error.noMicDevice"))

                    HoverExpandToolbarButton(
                        title: l.t("session.startMeeting"),
                        systemImage: "mic.fill",
                        isPrimary: true,
                        isDisabled: session.isFinalizing
                    ) {
                        session.toggle()
                    }
                }
            }
        }
    }

    private var detailTitle: String {
        if session.isActive {
            return session.currentKind.displayName(l)
        }
        return library.selectedRecording == nil ? "Resona" : ""
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var generalTab: some View {
        Form {
            Section(l.t("settings.language")) {
                Picker(l.t("settings.language"), selection: $settings.languageMode) {
                    Text(l.t("settings.languageSystem")).tag("system")
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
                Picker(l.t("settings.appearance"), selection: $settings.appearanceMode) {
                    Text(l.t("settings.appearanceSystem")).tag("system")
                    Text(l.t("settings.appearanceLight")).tag("light")
                    Text(l.t("settings.appearanceDark")).tag("dark")
                }
                .pickerStyle(.segmented)
            }
            Section(l.t("settings.general")) {
                Toggle(l.t("settings.autoScroll"), isOn: $settings.autoScroll)
                Toggle(l.t("pet.show"), isOn: $settings.showOctopusPet)
                if settings.showOctopusPet {
                    Picker(l.t("pet.activity"), selection: $settings.petActivityLevel) {
                        Text(l.t("pet.activityQuiet")).tag("quiet")
                        Text(l.t("pet.activityLively")).tag("lively")
                    }
                    Text(l.t("pet.activityHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l.t("pet.autoPeek"), isOn: $settings.petAutoPeek)
                    Picker(l.t("pet.outfit"),
                           selection: $settings.petOutfitChoice) {
                        ForEach(PetOutfitChoice.allCases,
                                id: \.rawValue) { choice in
                            Text(l.t("pet.outfit"
                                + choice.rawValue.prefix(1).uppercased()
                                + choice.rawValue.dropFirst()))
                                .tag(choice.rawValue)
                        }
                    }
                    Picker(l.t("pet.birthdayMonth"),
                           selection: $settings.petBirthdayMonth) {
                        Text(l.t("pet.birthdayUnset")).tag(0)
                        ForEach(1...12, id: \.self) { m in
                            Text("\(m)").tag(m)
                        }
                    }
                    if settings.petBirthdayMonth != 0 {
                        Picker(l.t("pet.birthdayDay"),
                               selection: $settings.petBirthdayDay) {
                            ForEach(1...31, id: \.self) { d in
                                Text("\(d)").tag(d)
                            }
                        }
                    }
                    Text(l.t("pet.outfitHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l.t("settings.continuousWatching"),
                           isOn: $settings.continuousWatchingEnabled)
                        .onChange(
                            of: settings.continuousWatchingEnabled) {
                            if !settings.continuousWatchingEnabled {
                                appState.intelligence
                                    .replyWatchingInterrupted()
                            }
                        }
                    Toggle(l.t("settings.screenTextToLLM"),
                           isOn: $settings.screenTextToLLMEnabled)
                        .onChange(
                            of: settings.screenTextToLLMEnabled) {
                            if !settings.screenTextToLLMEnabled {
                                appState.intelligence
                                    .replyWatchingInterrupted()
                            }
                        }
                    Toggle(l.t("settings.replySprout"),
                           isOn: $settings.replySproutEnabled)
                        .onChange(of: settings.replySproutEnabled) {
                            appState.intelligence
                                .replySproutSettingChanged()
                        }
                    Text(l.t("settings.replySproutHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(l.t("settings.screenTextPrivacy"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button(l.t("settings.rerunOnboarding")) {
                    setup.rerunOnboarding()
                }
            }
            PetVoiceSettingsSection(settings: settings,
                                    voice: appState.voice,
                                    setup: setup)
            Section(l.t("settings.memoSection")) {
                Toggle(l.t("settings.memoHotKey"), isOn: $settings.memoHotKeyEnabled)
                HStack {
                    Text(l.t("hotkey.label"))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(settings.memoHotKeyTokens, id: \.self) { token in
                            Text(token)
                                .font(.caption.monospaced().weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Theme.subtleFill,
                                            in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    Button(appState.isRecordingHotKey
                           ? l.t("hotkey.recording")
                           : l.t("hotkey.record")) {
                        appState.toggleHotKeyRecording()
                    }
                    .controlSize(.small)
                    Button(l.t("hotkey.reset")) {
                        settings.resetMemoHotKey()
                    }
                    .controlSize(.small)
                }
                Text(l.t("settings.memoHotKeyHint"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(l.t("settings.data")) {
                Text(l.tf("settings.storageUsed",
                          RecordingStore.formatBytes(library.storageBytes)))
                    .font(.callout)
                Text(l.t("settings.dataPath"))
                    .font(.callout).foregroundStyle(.secondary)
                Button(l.t("settings.openDataFolder")) {
                    appState.openDataFolder()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { library.refresh() }
    }

    private var captureTab: some View {
        Form {
            Section(l.t("settings.captureSources")) {
                Toggle(l.t("settings.captureSystem"), isOn: $settings.captureSystem)
                Toggle(l.t("settings.captureMic"), isOn: $settings.captureMic)
                Text(l.t("settings.captureHint"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var subtitleTab: some View {
        Form {
            Section(l.t("settings.panel")) {
                Toggle(l.t("settings.showOverlay"), isOn: $settings.showOverlay)
                Toggle(l.t("settings.showFloatingBar"), isOn: $settings.showFloatingBar)
                Toggle(l.t("settings.showOriginal"), isOn: $settings.showOriginal)
                Toggle(l.t("settings.showTranslation"), isOn: $settings.showTranslation)
                Toggle(l.t("settings.edgeSnap"), isOn: $settings.overlayEdgeSnap)
            }
            Section(l.t("settings.style")) {
                HStack {
                    Text(l.t("settings.fontSize"))
                    Slider(value: $settings.subtitleFontSize, in: 14...28, step: 1)
                    Text("\(Int(settings.subtitleFontSize))")
                        .monospacedDigit().frame(width: 28)
                }
                HStack {
                    Text(l.t("settings.opacity"))
                    Slider(value: $settings.overlayOpacity, in: 0.35...0.95, step: 0.01)
                    Text("\(Int(settings.overlayOpacity * 100))%")
                        .monospacedDigit().frame(width: 40)
                }
                HStack {
                    Text(l.t("settings.overlayWidth"))
                    Slider(value: $settings.overlayWidth, in: 520...960, step: 10)
                    Text("\(Int(settings.overlayWidth))")
                        .monospacedDigit().frame(width: 36)
                }
                HStack {
                    Text(l.t("settings.overlayHeight"))
                    Slider(value: $settings.overlayMaxHeight, in: 160...420, step: 10)
                    Text("\(Int(settings.overlayMaxHeight))")
                        .monospacedDigit().frame(width: 36)
                }
            }
            Section(l.t("settings.preview")) {
                OverlayStylePreview(settings: settings)
                    .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }

    private var aiTab: some View {
        Form {
            Section(l.t("settings.provider")) {
                Picker(l.t("settings.translationService"),
                       selection: $settings.translationProvider) {
                    Text(l.t("settings.providerNone")).tag("none")
                    Text(l.t("settings.providerQwen")).tag("qwen")
                    Text(l.t("settings.providerDeepSeek")).tag("deepseek")
                    Text("OpenAI").tag("openai")
                    Text(l.t("settings.providerAnthropic")).tag("anthropic")
                    Text(l.t("settings.providerOllama")).tag("ollama")
                    Text(l.t("settings.providerCustom")).tag("custom")
                }
                .onChange(of: settings.translationProvider) {
                    settings.applyTranslationPreset(settings.translationProvider)
                }
                if settings.translationProvider == "custom" {
                    Picker(l.t("settings.apiProtocol"),
                           selection: $settings.translationAPIProtocol) {
                        Text("OpenAI").tag("openai")
                        Text("Anthropic").tag("anthropic")
                    }
                    .pickerStyle(.segmented)
                }
            }
            Section(l.t("settings.interface")) {
                TextField(l.t("settings.baseURL"), text: $settings.translationBaseURL,
                          prompt: Text("https://dashscope.aliyuncs.com/compatible-mode/v1"))
                TextField(l.t("settings.model"), text: $settings.translationModel,
                          prompt: Text("qwen-plus"))
                SecureField(l.t("settings.apiKey"), text: $settings.apiKeyInput)
                HStack(spacing: 10) {
                    Button(intelligence.aiTestRunning
                           ? l.t("ai.testing")
                           : l.t("ai.testButton")) {
                        intelligence.testAIConnection()
                    }
                    .disabled(intelligence.aiTestRunning || !settings.translationConfigured)
                    if intelligence.aiTestRunning {
                        ProgressView().controlSize(.small)
                    } else if let ok = intelligence.aiTestSuccess {
                        Label(intelligence.aiTestMessage,
                              systemImage: ok ? "checkmark.circle.fill"
                                              : "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                            .lineLimit(2)
                    }
                }
                Text(l.t("settings.aiHint"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(l.t("settings.aiAutomation")) {
                Toggle(l.t("settings.autoTranslateMeeting"), isOn: $settings.autoTranslateMeeting)
                    .onChange(of: settings.autoTranslateMeeting) { _, newValue in
                        if !session.isActive {
                            session.sessionTranslateEnabled = newValue
                        }
                    }
                Picker(l.t("settings.targetLanguage"), selection: $settings.translationTargetLanguage) {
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
                Toggle(l.t("settings.autoTitle"), isOn: $settings.autoTitleOnStop)
                Toggle(l.t("settings.autoSummary"), isOn: $settings.autoSummaryOnStop)
                Toggle(l.t("settings.autoMinutes"), isOn: $settings.autoMinutesOnStop)
                Text(l.t("settings.autoHint"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var connectorsTab: some View {
        Form {
            Section(l.t("connectors.scoutSection")) {
                Toggle(l.t("connectors.proactiveScout"), isOn: $settings.proactiveScoutEnabled)
                    .onChange(of: settings.proactiveScoutEnabled) {
                        intelligence.scoutSettingChanged()
                    }
                Toggle(l.t("connectors.historySource"), isOn: $settings.historySourceEnabled)
                Text(l.t("connectors.privacyNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(l.t("connectors.notionSection")) {
                Toggle(l.t("connectors.notionEnable"), isOn: $settings.notionEnabled)
                SecureField(l.t("connectors.notionToken"), text: $settings.notionToken)
                HStack {
                    Button(l.t("connectors.test")) {
                        intelligence.testConnector(id: "notion")
                    }
                    .disabled(settings.notionToken.isEmpty)
                    if let ok = intelligence.connectorTestSuccess, intelligence.connectorTestMessage.contains("Notion") || !ok {
                        Text(intelligence.connectorTestMessage)
                            .font(.caption)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                    }
                }
                Text(l.t("connectors.notionHint"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(l.t("connectors.feishuSection")) {
                Toggle(l.t("connectors.feishuEnable"), isOn: $settings.feishuEnabled)
                TextField(l.t("connectors.feishuAppID"), text: $settings.feishuAppID)
                SecureField(l.t("connectors.feishuAppSecret"), text: $settings.feishuAppSecret)
                HStack {
                    Button(l.t("connectors.test")) {
                        intelligence.testConnector(id: "feishu")
                    }
                    .disabled(settings.feishuAppID.isEmpty || settings.feishuAppSecret.isEmpty)
                    if let ok = intelligence.connectorTestSuccess, intelligence.connectorTestMessage.contains("Feishu") || !ok {
                        Text(intelligence.connectorTestMessage)
                            .font(.caption)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                    }
                }
                Text(l.t("connectors.feishuHint"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(l.t("connectors.customSection")) {
                Toggle(l.t("connectors.customEnable"), isOn: $settings.customConnectorEnabled)
                TextField(l.t("connectors.customName"), text: $settings.customConnectorName)
                TextField(l.t("connectors.customURL"), text: $settings.customConnectorURL,
                          prompt: Text("http://127.0.0.1:8787/search"))
                SecureField(l.t("connectors.customToken"), text: $settings.customConnectorToken)
                Text(l.t("connectors.customHint"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(l.t("connectors.test")) {
                        intelligence.testConnector(id: "custom-http")
                    }
                    .disabled(settings.customConnectorURL.isEmpty)
                    if let ok = intelligence.connectorTestSuccess, intelligence.connectorTestMessage.contains("Custom") || !ok {
                        Text(intelligence.connectorTestMessage)
                            .font(.caption)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var engineTab: some View {
        Form {
            Section(l.t("settings.engineStatus")) {
                if setup.engineReady {
                    Label(l.t("settings.engineReady"),
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label(l.t("settings.engineMissing"),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if setup.setupRunning || setup.setupProgress > 0 {
                    ProgressView(value: setup.setupProgress)
                    Text(setup.setupStatus)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button(setup.engineReady
                       ? l.t("settings.engineRepair")
                       : l.t("settings.engineInstall")) {
                    setup.runEngineSetup()
                }
                .disabled(setup.setupRunning)
            }
            Section(l.t("settings.engine")) {
                Picker(l.t("settings.asrModelFamily"), selection: $settings.asrModelFamily) {
                    Text(l.t("settings.modelSenseVoice")).tag("sensevoice")
                    Text(l.t("settings.modelWhisper")).tag("whisper")
                }
                .onChange(of: settings.asrModelFamily) { _, _ in
                    setup.refreshEngineReady()
                }
                if settings.asrModelFamily == "whisper" {
                    Picker(l.t("settings.asrLanguageHint"), selection: $settings.asrLanguageHint) {
                        Text(l.t("settings.asrLangAuto")).tag("auto")
                        Text("中文").tag("zh")
                        Text("English").tag("en")
                        Text("Español").tag("es")
                        Text("ภาษาไทย").tag("th")
                        Text("日本語").tag("ja")
                        Text("한국어").tag("ko")
                        Text("Français").tag("fr")
                        Text("Deutsch").tag("de")
                    }
                    HStack {
                        if setup.isWhisperInstalled {
                            Label(l.t("settings.whisperInstalled"), systemImage: "checkmark.circle.fill")
                                .font(.callout)
                                .foregroundStyle(.green)
                        } else {
                            Button(l.t("settings.whisperDownload")) {
                                setup.runWhisperSetup()
                            }
                            .disabled(setup.setupRunning)
                        }
                        Spacer()
                    }
                }
                Picker(l.t("settings.enginePicker"), selection: $settings.asrEngineMode) {
                    Text(l.t("settings.engineAuto")).tag("auto")
                    Text(l.t("settings.engineNative")).tag("native")
                    Text(l.t("settings.enginePython")).tag("python")
                }
                Text(l.tf("settings.engineCurrent", setup.currentEngineLabel))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(l.t("voiceprint.section")) {
                Toggle(l.t("voiceprint.enable"), isOn: $settings.voiceprintEnabled)
                HStack {
                    if setup.isVoiceprintModelInstalled {
                        Label(l.t("voiceprint.installed"), systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        Button(l.t("voiceprint.download")) {
                            setup.runVoiceprintSetup()
                        }
                        .disabled(setup.setupRunning)
                    }
                    Spacer()
                }
                if !voiceprints.profiles.isEmpty {
                    DisclosureGroup(l.tf("voiceprint.profiles", voiceprints.profiles.count)) {
                        ForEach(voiceprints.profiles) { profile in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name).font(.callout.weight(.semibold))
                                    if !profile.role.isEmpty || !profile.relationship.isEmpty {
                                        Text([profile.role, profile.relationship]
                                            .filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    voiceprints.deleteProfile(id: profile.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            Section(l.t("settings.advanced")) {
                TextField(l.t("settings.pythonPath"), text: $settings.pythonPath)
                TextField(l.t("settings.modelDir"), text: $settings.modelDir)
                TextField(l.t("settings.vadPath"), text: $settings.vadModelPath)
                TextField(l.t("settings.workerPath"), text: $settings.workerPath)
            }
        }
        .formStyle(.grouped)
        .onAppear { setup.refreshEngineReady() }
    }

    private var aboutTab: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Theme.accentGradient)
                            .frame(width: 76, height: 76)
                            .shadow(color: Theme.accent.opacity(0.32), radius: 12, y: 4)
                        ResonanceWave(level: 0.6, active: false, color: .white)
                            .frame(width: 52, height: 28)
                    }
                    Text("Resona").font(.title2.bold())
                    Text(l.tf("settings.version", UpdateService.currentVersion))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(l.t("settings.aboutBody"))
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 420)
                }

                // Software Update card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(l.t("update.section"), systemImage: "arrow.triangle.2.circlepath.circle")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        updateStatusBadge
                    }

                    Toggle(l.t("update.autoCheck"), isOn: $settings.autoCheckUpdates)
                        .toggleStyle(.switch)

                    HStack(spacing: 10) {
                        Button {
                            appState.checkForUpdates(manual: true)
                        } label: {
                            HStack(spacing: 6) {
                                if case .checking = updater.state {
                                    ProgressView().controlSize(.small)
                                }
                                Text(l.t("update.checkNow"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled({
                            if case .checking = updater.state { return true }
                            return false
                        }())

                        if updater.availableRelease != nil {
                            Button(l.t("update.downloadAndUpdate")) {
                                appState.showUpdateSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 460, alignment: .leading)
                .modifier(CardBackground())

                // Open Source card
                VStack(alignment: .leading, spacing: 10) {
                    Label(l.t("about.openSource"), systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.subheadline.weight(.semibold))
                    Divider()
                    aboutLinkRow(title: l.t("about.repository"),
                                 value: UpdateService.repoSlug,
                                 url: UpdateService.repoURL)
                    aboutLinkRow(title: l.t("about.releases"),
                                 value: "GitHub Releases",
                                 url: UpdateService.releasesPageURL)
                    aboutLinkRow(title: l.t("about.issues"),
                                 value: "GitHub Issues",
                                 url: UpdateService.issuesURL)
                    HStack {
                        Text(l.t("about.license"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("MIT License")
                            .font(.callout.monospaced())
                            .foregroundStyle(.primary)
                    }
                }
                .padding(16)
                .frame(maxWidth: 460, alignment: .leading)
                .modifier(CardBackground())

                Button(l.t("settings.rerunOnboarding")) {
                    setup.rerunOnboarding()
                }
                .buttonStyle(SoftButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            Text(l.t("update.checking"))
                .font(.caption).foregroundStyle(.secondary)
        case .upToDate:
            Label(l.t("update.upToDate"), systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .available(let info):
            Text(l.tf("update.badge", info.tagName))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
        case .downloading(_, let progress, _, _):
            Text("\(Int(progress * 100))%")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.accent)
        case .downloaded:
            Text(l.t("update.downloaded"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .preparing:
            Text(l.t("update.preparing"))
                .font(.caption).foregroundStyle(.secondary)
        case .readyToRestart:
            Text(l.t("update.restartNow"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
        case .installing:
            Text(l.t("update.installing"))
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let failure):
            Text(updateFailureText(failure, l))
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private func aboutLinkRow(title: String, value: String, url: URL) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                        .font(.callout.weight(.medium))
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption)
                }
                .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
    }
}

/// Toolbar update badge. Observes the update store directly so download
/// progress re-renders only this badge, not the whole main window
/// (blueprint §5.3 sample slice).
private struct UpdateToolbarBadge: View {
    @ObservedObject var updater: UpdateService
    let l: L10n
    let onTap: () -> Void

    var body: some View {
        if let release = updater.availableRelease {
            Button(action: onTap) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    if case .downloading(_, let progress, _, _) = updater.state {
                        Text("\(Int(progress * 100))%")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    } else {
                        Text(l.tf("update.badge", release.tagName))
                            .font(.caption2.weight(.semibold))
                    }
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.accentTint, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
    }
}

/// User-facing text for an update failure; integrity failures are
/// explained in the UI language, other errors keep their message.
private func updateFailureText(_ failure: UpdateFailure, _ l: L10n) -> String {
    switch failure {
    case .message(let msg):
        return msg
    case .integrityCheckFailed:
        return l.t("update.integrityFailed")
    }
}

private struct UpdateSheetView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @Environment(\.dismiss) private var dismiss

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let release = updater.availableRelease {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.accentGradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: "sparkles")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.tf("update.title", release.tagName))
                            .font(.title3.weight(.bold))
                        Text(l.tf("update.currentToNew", UpdateService.currentVersion, release.version))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let date = release.publishedAt {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                Text(l.t("update.releaseNotes"))
                    .font(.subheadline.weight(.semibold))

                ScrollView {
                    if release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(l.t("update.noNotes"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        RichMarkdownView(markdown: release.notes)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 160, maxHeight: 240)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                updateFooter(release: release)
            } else if case .failed(let failure) = updater.state {
                VStack(alignment: .leading, spacing: 12) {
                    Label(updateFailureText(failure, l), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    HStack {
                        Spacer()
                        Button(l.t("update.cancel")) { dismiss() }
                            .buttonStyle(SoftButtonStyle())
                        Button(l.t("update.retry")) { appState.checkForUpdates(manual: true) }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    @ViewBuilder
    private func updateFooter(release: AppReleaseInfo) -> some View {
        switch updater.state {
        case .downloading(_, let progress, let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(l.t("update.downloading"))
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(.callout.weight(.bold).monospacedDigit())
                        .foregroundStyle(Theme.accent)
                }
                ProgressView(value: progress)
                    .tint(Theme.accent)
                HStack {
                    Text(formatBytesPair(received: received, total: total))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.t("update.cancel")) {
                        updater.cancelDownload()
                    }
                    .buttonStyle(SoftButtonStyle())
                }
            }
        case .preparing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.t("update.preparing"))
                    .font(.callout.weight(.medium))
                Spacer()
            }
        case .readyToRestart(let info, _, _, _):
            VStack(alignment: .leading, spacing: 10) {
                Label(l.tf("update.readyToRestart", info.tagName),
                      systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
                HStack {
                    Button(l.t("update.later")) {
                        dismiss()
                    }
                    .buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(l.t("update.restartNow")) {
                        updater.confirmRestartAndApply()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        case .downloaded:
            VStack(alignment: .leading, spacing: 10) {
                Label(l.t("update.downloaded"), systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
                HStack {
                    Button(l.t("update.openInstaller")) {
                        updater.openDownloadedInstaller()
                    }
                    .buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(l.t("update.installAndRestart")) {
                        updater.installDownloadedUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        case .installing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.t("update.installing"))
                    .font(.callout.weight(.medium))
                Spacer()
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                if let name = release.assetName, release.assetSize > 0 {
                    Text("\(name) · \(ByteCountFormatter.string(fromByteCount: release.assetSize, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(l.t("update.skipVersion")) {
                        appState.skipAvailableUpdate()
                    }
                    .buttonStyle(SoftButtonStyle())

                    Button(l.t("update.openGitHub")) {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(SoftButtonStyle())

                    Spacer()

                    Button(l.t("update.downloadAndUpdate")) {
                        updater.downloadUpdate(release)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        }
    }

    private func formatBytesPair(received: Int64, total: Int64) -> String {
        let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if total > 0 {
            let all = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(got) / \(all)"
        }
        return got
    }
}

private struct LiveSproutPanel: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill")
                    .foregroundStyle(.green)
                Text(l.t("copilot.sproutsTitle"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if intelligence.state(for: .copilot).isRunning {
                    ProgressView().controlSize(.small)
                }
            }

            if intelligence.state(for: .copilot).isRunning {
                Text(l.t("copilot.thinking"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let notice = intelligence.scoutFailureNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(intelligence.liveSprouts)) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: item.isCopilotAnswer ? "sparkles" : "lightbulb.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(item.isCopilotAnswer ? Theme.accent : .orange)
                                Text(item.title)
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(2)
                            }
                            RichMarkdownView(markdown: item.answer)

                            if let failureNote = item.failureNote {
                                Label(failureNote, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }

                            if !item.sources.isEmpty {
                                FlowLayoutSources(hits: item.sources)
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(l.t("copilot.askPlaceholder"), text: $intelligence.copilotInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let q = intelligence.copilotInput
                        intelligence.copilotInput = ""
                        appState.askCopilot(q)
                    }
                Button {
                    let q = intelligence.copilotInput
                    intelligence.copilotInput = ""
                    appState.askCopilot(q)
                } label: {
                    Image(systemName: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(intelligence.copilotInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || intelligence.state(for: .copilot).isRunning)
            }
        }
        .padding(14)
        .modifier(CardBackground())
    }
}

private struct FlowLayoutSources: View {
    let hits: [SourceHit]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(hits) { hit in
                    Button {
                        if let url = hit.url {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(hit.sourceName)
                                .font(.caption2.weight(.semibold))
                            Text("· \(hit.title)")
                                .font(.caption2)
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.accentTint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(hit.url == nil)
                }
            }
        }
    }
}

private struct SpeakerTagSheet: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    let segment: Segment

    @State private var selectedProfileID: String = ""
    @State private var name: String = ""
    @State private var role: String = ""
    @State private var relationship: String = ""
    @State private var notes: String = ""

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l.t("voiceprint.tagTitle"))
                .font(.title3.weight(.bold))

            Text("“\(segment.text)”")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if !voiceprints.profiles.isEmpty {
                Picker(l.t("voiceprint.selectExisting"), selection: $selectedProfileID) {
                    Text(l.t("voiceprint.orCreate")).tag("")
                    ForEach(voiceprints.profiles) { p in
                        let suffix = p.role.isEmpty ? "" : " (\(p.role))"
                        Text("\(p.name)\(suffix)").tag(p.id)
                    }
                }
                .onChange(of: selectedProfileID) { _, newID in
                    if let p = voiceprints.profiles.first(where: { $0.id == newID }) {
                        name = p.name
                        role = p.role
                        relationship = p.relationship
                        notes = p.notes
                    }
                }
            }

            TextField(l.t("voiceprint.name"), text: $name)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.role"), text: $role)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.relationship"), text: $relationship)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.notes"), text: $notes)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button(l.t("action.cancel")) { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                Button(l.t("voiceprint.saveTag")) {
                    appState.tagSpeaker(
                        for: segment,
                        existingProfileID: selectedProfileID.isEmpty ? nil : selectedProfileID,
                        name: name,
                        role: role,
                        relationship: relationship,
                        notes: notes
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(selectedProfileID.isEmpty && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Clears initial keyboard focus ring on launch so the built-in sidebar
/// toggle button does not display an unsolicited circular focus outline.
private struct MainWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FocusClearView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class FocusClearView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // Stable identity so openMainWindow never mistakes
            // the Settings window (also non-panel, canBecomeMain)
            // for the main window.
            window.identifier =
                NSUserInterfaceItemIdentifier("resona-main")
            // Real floor so a restored/tiny frame can never
            // squeeze the workspace into clipping/deforming;
            // grow a too-small restored frame once, anchored
            // at its top-left.
            window.contentMinSize = NSSize(
                width: MainWindowLayoutPolicy.minWindowWidth,
                height: MainWindowLayoutPolicy.minWindowHeight)
            let minSize = window.contentMinSize
            if window.frame.width < minSize.width
                || window.frame.height < minSize.height {
                var frame = window.frame
                frame.origin.y += frame.height
                    - max(frame.height, minSize.height)
                frame.size.width = max(frame.width, minSize.width)
                frame.size.height = max(frame.height, minSize.height)
                window.setFrame(frame, display: true)
            }
            DispatchQueue.main.async {
                window.makeFirstResponder(nil)
            }
        }
    }
}

/// Hides the default "Resona Settings" titlebar text so the custom
/// left sidebar divider reaches the top cleanly without text overlap.
private struct SettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = ConfigView()
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ConfigView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.resizable)
            window.contentMinSize = NSSize(width: 720, height: 600)
            window.contentMaxSize = NSSize(width: 980, height: 820)
        }
    }
}

/// Shared weighted character + punctuation timing model used by both
/// word-by-word karaoke highlighting and click-to-seek positioning.
private enum TranscriptTiming {
    private static let pauses = Set("，。！？；：、,.!?;:")

    private static func buildWeights(for text: String) -> [(index: String.Index, cumulative: Double)] {
        var weights: [(index: String.Index, cumulative: Double)] = []
        var total = 0.0
        for idx in text.indices {
            let ch = text[idx]
            let w: Double
            if pauses.contains(ch) {
                w = 2.8
            } else if ch.isWhitespace {
                w = 0.4
            } else {
                w = 1.0
            }
            total += w
            weights.append((idx, total))
        }
        return weights
    }

    static func cutoff(
        forProgress progress: Double,
        in text: String
    ) -> (endIndex: String.Index, headStartIndex: String.Index?)? {
        let weights = buildWeights(for: text)
        guard let total = weights.last?.cumulative, total > 0 else { return nil }
        let target = progress * total
        let offset = weights.firstIndex { $0.cumulative >= target } ?? weights.count - 1
        let endIdx = progress >= 0.99
            ? text.endIndex
            : text.index(after: weights[offset].index)
        let headStart = (offset < weights.count && progress < 0.99)
            ? weights[offset].index : nil
        return (endIdx, headStart)
    }

    static func fraction(atUTF16Offset offset: Int, in text: String) -> Double {
        let weights = buildWeights(for: text)
        guard let total = weights.last?.cumulative, total > 0 else { return 0 }
        let clamped = max(0, min(offset, text.utf16.count))
        let targetIndex = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
        if let entry = weights.first(where: { $0.index >= targetIndex }) {
            return min(max((entry.cumulative - 0.5) / total, 0), 1)
        }
        return 1.0
    }
}

/// Lightweight read-only NSTextView wrapper that supports both:
/// - Click (mouse travel < 4pt) -> exact clicked character index -> audio seek
/// - Drag (mouse travel >= 4pt) -> native text selection for copying
/// Caches the rendered cutoff so inactive rows do zero layout work.
private struct InteractiveTranscriptText: NSViewRepresentable {
    let text: String
    let progress: Double
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double
    let onTapCharacter: (Int) -> Void

    func makeNSView(context: Context) -> ClickableTextView {
        let view = ClickableTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.onTapCharacter = onTapCharacter
        applyText(to: view)
        return view
    }

    func updateNSView(_ nsView: ClickableTextView, context: Context) {
        nsView.onTapCharacter = onTapCharacter
        let bucket = progress > 0 ? Int((progress * 100).rounded()) : 0
        if nsView.cachedText == text && nsView.cachedBucket == bucket {
            return
        }
        applyText(to: nsView, bucket: bucket)
    }

    private func applyText(to view: ClickableTextView, bucket: Int = 0) {
        view.cachedText = text
        view.cachedBucket = bucket
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let result = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )
        if !text.isEmpty, progress > 0,
           let cutoff = TranscriptTiming.cutoff(forProgress: progress, in: text) {
            let nsHighlight = NSColor(highlightColor)
            let endUTF16 = text.utf16.distance(from: text.startIndex, to: cutoff.endIndex)
            if endUTF16 > 0 {
                result.addAttribute(
                    .backgroundColor,
                    value: nsHighlight.withAlphaComponent(fillAlpha),
                    range: NSRange(location: 0, length: endUTF16)
                )
                if let headStart = cutoff.headStartIndex {
                    let headLoc = text.utf16.distance(from: text.startIndex, to: headStart)
                    let headLen = endUTF16 - headLoc
                    if headLen > 0 {
                        result.addAttribute(
                            .backgroundColor,
                            value: nsHighlight.withAlphaComponent(headAlpha),
                            range: NSRange(location: headLoc, length: headLen)
                        )
                    }
                }
            }
        }
        let selected = view.selectedRange()
        view.textStorage?.setAttributedString(result)
        if selected.length > 0, selected.location + selected.length <= result.length {
            view.setSelectedRange(selected)
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ClickableTextView,
        context: Context
    ) -> CGSize? {
        let width = max(proposal.width ?? 400, 60)
        guard let container = nsView.textContainer,
              let layoutManager = nsView.layoutManager else {
            return CGSize(width: width, height: 20)
        }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let rect = layoutManager.usedRect(for: container)
        return CGSize(width: width, height: ceil(max(rect.height, 16)))
    }

    final class ClickableTextView: NSTextView {
        var onTapCharacter: ((Int) -> Void)?
        var cachedText: String = ""
        var cachedBucket: Int = -1

        override func mouseDown(with event: NSEvent) {
            let downPt = event.locationInWindow
            super.mouseDown(with: event)
            let upPt = NSApp.currentEvent?.locationInWindow ?? downPt
            if hypot(upPt.x - downPt.x, upPt.y - downPt.y) < 4 {
                setSelectedRange(NSRange(location: 0, length: 0))
                let localPt = convert(downPt, from: nil)
                let idx = characterIndexForInsertion(at: localPt)
                onTapCharacter?(idx)
            }
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

/// Live & archived Markdown Smart Minutes view with rich formatting,
/// tables, callouts, checklists, and visual Mermaid flowchart cards.
private struct SmartMinutesView: View {
    let markdown: String
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore

    private var l: L10n { settings.l10n }

    /// Parsed 所见 timeline for the displayed document, resolved
    /// in init (cache hit on every revisit; one linear parse on
    /// first sight) so the first frame already shows the
    /// timeline — no initialization state, no plain-text
    /// prefix, no swap a beat later (Carlton, 2026-12-25).
    /// Resolved once per document change, never per body
    /// evaluation: comparing a hundreds-of-KB string on every
    /// @Published tick is its own freeze, so body only checks
    /// the O(1) character count and onChange does the exact
    /// refresh in the same update cycle.
    @State private var timeline: SeenTimeline?
    @State private var timelineCount: Int

    init(markdown: String) {
        self.markdown = markdown
        _timeline = State(initialValue:
            MinutesTimelineCache.shared.timeline(for: markdown))
        _timelineCount = State(initialValue: markdown.utf8.count)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                let md = markdown
                // No trimmingCharacters here: it copies the whole
                // (possibly hundreds-of-KB) document per body eval.
                if let timeline, timelineCount == md.utf8.count {
                    SeenTimelineView(timeline: timeline, l: l)
                } else if md.contains(where: { !$0.isWhitespace }) {
                    RichMarkdownView(markdown: md)
                } else if library.isLoadingSelection {
                    // First load of a large record (所见 loads
                    // off-main): an honest spinner, not the
                    // "generate minutes" empty state flashing
                    // before the content lands.
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 48)
                } else {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Theme.accentTint)
                                .frame(width: 54, height: 54)
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(Theme.accent)
                        }
                        Text(intelligence.isConfigured
                             ? l.t("minutes.prompt")
                             : l.t("insight.notConfigured"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }

                if let err = intelligence.state(for: .minutes).errorMessage {
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(Theme.recordRed)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .onChange(of: markdown) {
            timeline = MinutesTimelineCache.shared
                .timeline(for: markdown)
            timelineCount = markdown.utf8.count
        }
    }
}

/// 所见 as a structured timeline instead of one giant Markdown
/// document: the LLM summary (when the user generated one) on
/// top, then one card per OCR entry, newest first, rendered
/// lazily so a 300-entry day costs only the visible cards in
/// the first frame. Card faces show a collapsed preview; the
/// full OCR text expands in place. Storage is untouched —
/// this parses the existing 画面文字 section of minutes.md.
private struct SeenTimelineView: View {
    let timeline: SeenTimeline
    let l: L10n
    @State private var expanded: Set<Int> = []

    var body: some View {
        if !timeline.summaryMarkdown.isEmpty {
            RichMarkdownView(markdown: timeline.summaryMarkdown)
            Divider().opacity(0.6).padding(.vertical, 2)
        }
        HStack(spacing: 6) {
            Image(systemName: "eye.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accentSecondary)
            Text(headerText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        ForEach(timeline.entries.reversed()) { entry in
            entryCard(entry)
        }
    }

    private var headerText: String {
        let latest = timeline.entries.last?.timestamp ?? ""
        if timeline.distinctSources > 1 {
            return l.tf("seen.timelineHeaderSources",
                        timeline.entries.count,
                        timeline.distinctSources, latest)
        }
        return l.tf("seen.timelineHeader",
                    timeline.entries.count, latest)
    }

    private func entryCard(_ entry: SeenTimelineEntry) -> some View {
        let isExpanded = expanded.contains(entry.id)
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                Text(entry.timeLabel)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Theme.accentSecondary)
                Circle()
                    .fill(Theme.accentSecondary.opacity(0.55))
                    .frame(width: 6, height: 6)
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 44)
            VStack(alignment: .leading, spacing: 6) {
                if !entry.source.isEmpty {
                    Text(entry.source)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(isExpanded ? entry.text : entry.preview)
                    .font(.callout)
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry.hasMore {
                    Button {
                        if isExpanded {
                            expanded.remove(entry.id)
                        } else {
                            expanded.insert(entry.id)
                        }
                    } label: {
                        Text(l.t(isExpanded
                                 ? "seen.collapse" : "seen.expand"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface,
                        in: RoundedRectangle(cornerRadius: 10,
                                             style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10,
                                 style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

/// Lightweight block-level Markdown renderer tailored for Resona Smart Minutes:
/// renders headings, quote callouts, task lists, bullets, tables, code blocks,
/// and Mermaid flowcharts as styled visual cards.
struct RichMarkdownView: View {
    let markdown: String

    /// Parsed blocks, cached across body evaluations. Parsing used
    /// to run inline in `body` (and every block built an
    /// AttributedString) inside a non-lazy VStack: a daily 所见
    /// record is ~300 OCR entries / hundreds of KB, so any
    /// @Published change anywhere re-parsed and re-laid-out the
    /// whole document on the main thread — the page-switch freeze.
    /// Now: parse once per markdown change, off-main when large,
    /// render lazy — and the parse survives view recreation in a
    /// small shared cache, resolved in init, so switching back
    /// to a viewed document renders blocks in the first frame
    /// instead of flashing the plain-text prefix while an async
    /// re-parse runs (Carlton, 2026-12-25). 所见 documents take
    /// the SeenTimelineView path and never reach here whole.
    @State private var blocks: [Block]
    @State private var parsedMarkdown: String

    init(markdown: String) {
        self.markdown = markdown
        if let cached = Self.cachedBlocks(for: markdown) {
            _blocks = State(initialValue: cached)
            _parsedMarkdown = State(initialValue: markdown)
        } else if markdown.count < 20_000 {
            let parsed = Self.parseBlocks(markdown)
            Self.storeBlocks(parsed, for: markdown)
            _blocks = State(initialValue: parsed)
            _parsedMarkdown = State(initialValue: markdown)
        } else {
            _blocks = State(initialValue: [])
            _parsedMarkdown = State(initialValue: "")
        }
    }

    /// Last-few parsed documents. Exact-string keyed with a
    /// count pre-check, like MinutesTimelineCache; lock-guarded
    /// because view init is not main-actor annotated.
    private static let blockCacheLock = NSLock()
    private nonisolated(unsafe) static var blockCache:
        [(markdown: String, blocks: [Block])] = []

    private static func cachedBlocks(
        for markdown: String) -> [Block]? {
        blockCacheLock.lock()
        defer { blockCacheLock.unlock() }
        guard let hit = blockCache.firstIndex(where: {
            $0.markdown.utf8.count == markdown.utf8.count
                && $0.markdown.utf8.elementsEqual(markdown.utf8)
        }) else { return nil }
        let found = blockCache.remove(at: hit)
        blockCache.append(found)
        return found.blocks
    }

    private static func storeBlocks(
        _ blocks: [Block], for markdown: String) {
        blockCacheLock.lock()
        defer { blockCacheLock.unlock() }
        blockCache.removeAll {
            $0.markdown.utf8.count == markdown.utf8.count
                && $0.markdown.utf8.elementsEqual(markdown.utf8)
        }
        blockCache.append((markdown, blocks))
        while blockCache.count > 6 { blockCache.removeFirst() }
    }

    private enum Block: Identifiable, Sendable {
        case heading(id: Int, level: Int, text: String)
        case quote(id: Int, text: String)
        case todo(id: Int, checked: Bool, text: String)
        case bullet(id: Int, text: String)
        case paragraph(id: Int, text: String)
        case table(id: Int, headers: [String], rows: [[String]])
        case mermaid(id: Int, code: String)
        case code(id: Int, lang: String, code: String)
        case divider(id: Int)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                 .quote(let id, _),
                 .todo(let id, _, _),
                 .bullet(let id, _),
                 .paragraph(let id, _),
                 .table(let id, _, _),
                 .mermaid(let id, _),
                 .code(let id, _, _),
                 .divider(let id):
                return id
            }
        }
    }

    /// Parse once per markdown change. Deliberately not
    /// `.task(id:)`: SwiftUI cancels that task whenever the
    /// view identity churns (frequent @Published updates from
    /// the pet/session), which could leave blocks empty and
    /// the minutes page blank forever. Small documents parse
    /// synchronously; large ones off-main, landing only if
    /// still current.
    private func parseIfNeeded() {
        guard parsedMarkdown != markdown else { return }
        let source = markdown
        // Viewed before: swap in the same beat, no placeholder.
        if let cached = Self.cachedBlocks(for: source) {
            blocks = cached
            parsedMarkdown = source
            return
        }
        if source.count < 20_000 {
            blocks = Self.parseBlocks(source)
            parsedMarkdown = source
            Self.storeBlocks(blocks, for: source)
            return
        }
        // First sight of a large document: keep the previous
        // blocks on screen (or the plain-text prefix when there
        // are none) until the off-main parse lands in one beat.
        Task { @MainActor in
            let parsed = await Task.detached(
                priority: .userInitiated) {
                Self.parseBlocks(source)
            }.value
            Self.storeBlocks(parsed, for: source)
            guard markdown == source else { return }
            blocks = parsed
            parsedMarkdown = source
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            // Never blank: while a large document parses (or if
            // parsing ever yields nothing), show plain text.
            if blocks.isEmpty,
               markdown.contains(where: { !$0.isWhitespace }) {
                Text(String(markdown.prefix(4_000)))
                    .font(.callout)
                    .lineSpacing(3)
                    .textSelection(.enabled)
            }
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    VStack(alignment: .leading, spacing: 4) {
                        inlineMarkdown(text)
                            .font(level == 1 ? .title3.bold()
                                  : (level == 2 ? .headline : .subheadline.weight(.semibold)))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                    .padding(.top, level <= 2 ? 6 : 2)

                case .quote(_, let text):
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Theme.accent)
                            .frame(width: 3)
                        inlineMarkdown(text)
                            .font(.callout)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.accentTint,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                case .todo(_, let checked, let text):
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.callout)
                            .foregroundStyle(checked ? Theme.memoAccent : Theme.accent)
                            .padding(.top, 2)
                        inlineMarkdown(text)
                            .font(.callout)
                            .strikethrough(checked, color: .secondary)
                            .foregroundStyle(checked ? .secondary : .primary)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                    }

                case .bullet(_, let text):
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 5, height: 5)
                            .padding(.top, 6)
                        inlineMarkdown(text)
                            .font(.callout)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                    }

                case .paragraph(_, let text):
                    inlineMarkdown(text)
                        .font(.callout)
                        .lineSpacing(3)
                        .textSelection(.enabled)

                case .table(_, let headers, let rows):
                    tableView(headers: headers, rows: rows)

                case .mermaid(_, let code):
                    mermaidFlowCard(code: code)

                case .code(_, let lang, let code):
                    VStack(alignment: .leading, spacing: 4) {
                        if !lang.isEmpty {
                            Text(lang.uppercased())
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(code)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                case .divider:
                    Divider().opacity(0.6).padding(.vertical, 4)
                }
            }
        }
        .onAppear { parseIfNeeded() }
        .onChange(of: markdown) { parseIfNeeded() }
    }

    /// Inline-markdown results cached by text: the same lines
    /// re-render on every scroll/state change, and
    /// AttributedString(markdown:) is a full parse per line.
    private static let inlineCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 2000
        return cache
    }()

    private func inlineMarkdown(_ text: String) -> Text {
        if let cached = Self.inlineCache.object(forKey: text as NSString) {
            return Text(AttributedString(cached))
        }
        if let attr = try? AttributedString(markdown: text) {
            Self.inlineCache.setObject(
                NSAttributedString(attr), forKey: text as NSString)
            return Text(attr)
        }
        return Text(text)
    }

    private func tableView(headers: [String], rows: [[String]]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                    inlineMarkdown(header)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Theme.accentTint)

            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                Divider().opacity(0.45)
                HStack(spacing: 0) {
                    ForEach(0..<headers.count, id: \.self) { cIdx in
                        let cell = cIdx < row.count ? row[cIdx] : ""
                        inlineMarkdown(cell)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(rIdx % 2 == 1 ? Theme.subtleFill : Color.clear)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private func mermaidFlowCard(code: String) -> some View {
        let steps = parseMermaidSteps(code)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text("Flowchart")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }

            if !steps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { idx, label in
                            Text(label)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(Theme.surface,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Theme.accentBorder, lineWidth: 1)
                                )
                            if idx < steps.count - 1 {
                                Image(systemName: "arrow.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                Text(code)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.subtleAccentGradient,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.accentBorder, lineWidth: 1)
        )
    }

    private func parseMermaidSteps(_ code: String) -> [String] {
        var nodes: [String] = []
        var labels: [String: String] = [:]
        for rawLine in code.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("flowchart") || line.hasPrefix("graph") || line.hasPrefix("%%") {
                continue
            }
            let parts = line.components(separatedBy: "-->")
            if parts.count > 1 {
                for rawPart in parts {
                    let clean = cleanMermaidNode(rawPart, labels: &labels)
                    if !clean.isEmpty, !nodes.contains(clean) {
                        nodes.append(clean)
                    }
                }
            }
        }
        return nodes
    }

    private func cleanMermaidNode(_ raw: String, labels: inout [String: String]) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if let pipe = s.range(of: "|") {
            let afterPipe = String(s[pipe.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let secondPipe = afterPipe.range(of: "|") {
                s = String(afterPipe[secondPipe.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        for (open, close) in [("[", "]"), ("(", ")"), ("{", "}")] {
            if let o = s.firstIndex(of: Character(open)),
               let c = s.lastIndex(of: Character(close)), o < c {
                let id = String(s[..<o]).trimmingCharacters(in: .whitespaces)
                let label = String(s[s.index(after: o)..<c])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' [](){}"))
                if !id.isEmpty && !label.isEmpty { labels[id] = label }
                return label.isEmpty ? id : label
            }
        }
        return labels[s] ?? s
    }

    // Pure text parsing, run in a detached task: nonisolated
    // so the Swift 6 language mode accepts the call.
    private nonisolated static func parseBlocks(
        _ md: String) -> [Block] {
        let lines = md.components(separatedBy: "\n")
        var blocks: [Block] = []
        var i = 0
        var nextID = 0
        func allocID() -> Int { defer { nextID += 1 }; return nextID }

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            // Fenced code / mermaid block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1
                let code = codeLines.joined(separator: "\n")
                if lang == "mermaid" {
                    blocks.append(.mermaid(id: allocID(), code: code))
                } else {
                    blocks.append(.code(id: allocID(), lang: lang, code: code))
                }
                continue
            }

            // Divider
            if trimmed == "---" || trimmed == "***" {
                blocks.append(.divider(id: allocID()))
                i += 1
                continue
            }

            // Headings
            if trimmed.hasPrefix("### ") {
                blocks.append(.heading(id: allocID(), level: 3, text: String(trimmed.dropFirst(4))))
                i += 1; continue
            }
            if trimmed.hasPrefix("## ") {
                blocks.append(.heading(id: allocID(), level: 2, text: String(trimmed.dropFirst(3))))
                i += 1; continue
            }
            if trimmed.hasPrefix("# ") {
                blocks.append(.heading(id: allocID(), level: 1, text: String(trimmed.dropFirst(2))))
                i += 1; continue
            }

            // Blockquote
            if trimmed.hasPrefix("> ") {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("> ") {
                    quoteLines.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst(2)))
                    i += 1
                }
                blocks.append(.quote(id: allocID(), text: quoteLines.joined(separator: "\n")))
                continue
            }

            // Markdown table
            if trimmed.hasPrefix("|") && i + 1 < lines.count && lines[i + 1].contains("---") {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(splitTableRow(lines[i]))
                    i += 1
                }
                blocks.append(.table(id: allocID(), headers: headers, rows: rows))
                continue
            }

            // Checklist
            if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                let checked = !trimmed.hasPrefix("- [ ] ")
                blocks.append(.todo(id: allocID(), checked: checked, text: String(trimmed.dropFirst(6))))
                i += 1; continue
            }

            // Bullet
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                blocks.append(.bullet(id: allocID(), text: String(trimmed.dropFirst(2))))
                i += 1; continue
            }

            blocks.append(.paragraph(id: allocID(), text: trimmed))
            i += 1
        }
        return blocks
    }

    private nonisolated static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

extension AppState {
    var translationStatus: String {
        let l = settings.l10n
        return settings.translationConfigured
            ? l.tf("session.translation", settings.translationModel)
            : l.t("session.translationOff")
    }
}
