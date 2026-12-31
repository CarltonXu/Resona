import SwiftUI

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
    @Environment(\.openWindow) var openWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var wasNarrowWindow: Bool?
    @State var speakerFilterKey: String?
    @State var focusPromptExpanded = false
    @State var focusPromptDraft = ""
    @State var focusPromptLoadedPath = ""
    @State var detailSearchExpanded = false
    @State var detailSearchQuery = ""
    @State var detailSearchTargetID: UUID?
    @State var detailSearchResult: TranscriptDetailSearchResult?
    @State var detailSearchJump: (query: String, observedJumpToken: Int)?
    @State var pendingTranscriptJumpToken: Int?
    @FocusState var detailSearchFocused: Bool
    @State var transcriptDetailCache = TranscriptDetailCache()
    @State var transcriptSpeakerProfiles: [SpeakerProfile] = []
    @State var showRegeneratePopover = false
    @State var showTranslatePopover = false
    @State var showProofreadPopover = false
    @State var retranslateAllExisting = false
    @State var isPushingMinutes = false
    @State var pushNotice: (ok: Bool, text: String, url: URL?)? = nil
    @State private var isDropTargeted = false
    @StateObject private var spaceKeyMonitor = PlaybackSpaceKeyMonitor()

    var l: L10n { settings.l10n }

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
        .background(MainWindowConfigurator().allowsHitTesting(false))
        .onReceive(session.$segments) { _ in transcriptDetailCache.invalidateLive() }
        .onReceive(library.$selectedEmbeddings) { _ in transcriptDetailCache.invalidateHistorySpeakers() }
        .onReceive(appState.voiceprints.$profiles) { transcriptSpeakerProfiles = $0 }
        .onChange(of: detailSearchFocused, initial: true) { spaceKeyMonitor.searchIsFocused = detailSearchFocused }
        .onAppear {
            spaceKeyMonitor.install(
                canToggle: { [weak session, weak library, weak appState, weak setup] in
                    guard let session, let library, let appState, let setup else { return false }
                    return !setup.showOnboarding
                        && !session.isActive
                        && !session.isImportingMedia
                        && !library.isLoadingSelection
                        && library.selectedRecording != nil
                        && library.playback.hasAudio
                        && appState.taggingSegment == nil
                        && !appState.showUpdateSheet
                        && library.renamingRecordingID == nil
                        && library.deletingRecording == nil
                },
                onToggle: { [weak library] in
                    library?.playback.toggle()
                }
            )
        }
        .onDisappear {
            spaceKeyMonitor.remove()
        }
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
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            session.handleDroppedMediaProviders(providers)
        }
        .overlay {
            if isDropTargeted {
                ImportDropOverlayView(l: l)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onChange(of: library.selectedRecordingID) {
            speakerFilterKey = nil
            detailSearchTargetID = nil
            detailSearchJump = nil
        }
        .onChange(of: session.isActive) {
            speakerFilterKey = nil
            library.playback.setSpeakerFilter(nil)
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
        .sheet(item: $appState.retranscribeTargetRecording) { rec in
            RetranscribeOptionsSheet(
                recording: rec,
                settings: settings,
                l: l
            ) { overrides in
                appState.confirmRetranscribe(rec, overrides: overrides)
            }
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
        .environment(\.openURL, OpenURLAction { url in
            if let link = TimestampCitationPolicy.parseDeepLink(url) {
                appState.handleResonaDeepLink(link)
                return .handled
            }
            return .systemAction
        })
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
            if (session.isActive || session.isFinalizing) && session.viewingLiveSession {
                let showSprouts = appState.isLiveCopilotVisible
                let placement = MainWindowLayoutPolicy.panelPlacement(
                    detailWidth: width, panelWidth: 330)
                ZStack(alignment: .trailing) {
                HStack(spacing: 14) {
                    VStack(spacing: 14) {
                        StatusCard(settings: settings, setup: setup)
                        if let error = appState.lastError {
                            errorBanner(error)
                        }
                        if session.isRecording && session.currentKind == .meeting
                            && settings.recordingCompliancePromptEnabled
                            && !appState.complianceNoticeDismissedThisSession {
                            complianceNoticeBanner
                        }
                        transcriptCard
                        if let notice = session.deviceNotice {
                            deviceNoticeBanner(notice)
                        }
                        if let notice = session.echoNotice {
                            echoNoticeBanner(notice)
                        }
                        if let notice = session.silenceNotice {
                            silenceNoticeBanner(notice)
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
                        if let error = appState.lastError {
                            errorBanner(error)
                        }
                        if let recovery = appState.recoveredSessionsNotice {
                            recoveredSessionsBanner(recovery)
                        }
                        if let meetingApp = appState.detectedMeetingApp {
                            meetingAlertBanner(meetingApp)
                        }
                        if session.isImportingMedia {
                            importProgressBanner
                        }
                        PlaybackBar(
                            recording: recording,
                            player: library.playback,
                            filteredSpeakerName: activeSpeakerFilterName,
                            onClearSpeakerFilter: { speakerFilterKey = nil }
                        )
                        transcriptCard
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
                        if let recovery = appState.recoveredSessionsNotice {
                            recoveredSessionsBanner(recovery)
                        }
                        if let meetingApp = appState.detectedMeetingApp {
                            meetingAlertBanner(meetingApp)
                        }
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
            if (session.isActive || session.isFinalizing) && !session.viewingLiveSession {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        session.returnToLiveSession()
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(session.isRecording ? Theme.recordRed : Color.orange)
                                .frame(width: 7, height: 7)
                            LiveElapsedText(meter: session.meter)
                                .font(Theme.TypeScale.metaMono)
                            Text(l.t("recording.returnToLive"))
                                .font(Theme.TypeScale.metaCaptionSemibold)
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
                    appState.settingsTab = "recording"
                    openWindow(id: "settings")
                } label: {
                    Image(systemName: setup.hasMicrophoneDevice
                          ? "mic.fill" : "mic.slash.fill")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(setup.hasMicrophoneDevice
                                         ? Theme.memoAccent : Color.orange)
                        .frame(width: 26, height: 26, alignment: .center)
                        .background(
                            (setup.hasMicrophoneDevice
                             ? Theme.memoAccent : Color.orange).opacity(0.14),
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(setup.hasMicrophoneDevice
                      ? (setup.micDeviceName.isEmpty
                         ? l.t("session.mic") : setup.micDeviceName)
                      : l.t("status.noMicBanner"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appState.settingsTab = "ai"
                    openWindow(id: "settings")
                } label: {
                    Image(systemName: "sparkles")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(intelligence.isConfigured
                                         ? Theme.accent : Theme.accent.opacity(0.45))
                        .frame(width: 26, height: 26, alignment: .center)
                        .background(Theme.accentTint, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(appState.translationStatus)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openWindow(id: "settings")
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(Theme.TypeScale.toolbarActionSemibold)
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
                        .font(Theme.TypeScale.uiControlSemibold)
                    LiveElapsedText(meter: session.meter)
                        .font(Theme.TypeScale.uiControlMono)
                        .foregroundStyle(.secondary)
                }
            } else if let rec = library.selectedRecording {
                Button {
                    library.select(id: nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(Theme.TypeScale.toolbarActionSemibold)
                        Text(l.t("nav.workspace"))
                            .font(Theme.TypeScale.uiControlMedium)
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
                    .font(Theme.TypeScale.uiControlMedium)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if session.isActive {
                HStack(spacing: 8) {
                    if !session.viewingLiveSession {
                        Button {
                            session.returnToLiveSession()
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(session.isRecording ? Theme.recordRed : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(l.t("recording.returnToLive"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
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

    private var activeSpeakerFilterName: String? {
        guard let key = speakerFilterKey else { return nil }
        return transcriptDetailCache.historySnapshot(segments: library.selectedSegments)
            .speakers(
                embeddings: library.selectedEmbeddings,
                profiles: transcriptSpeakerProfiles,
                isChinese: l.isChinese
            )
            .first { $0.id == key }?.displayName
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

    static let rowDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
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
            let initialResponder = window.firstResponder
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, self?.window === window,
                      window.firstResponder === initialResponder,
                      !(initialResponder is NSTextView), !(initialResponder is NSTextField)
                else { return }
                window.makeFirstResponder(nil)
            }
        }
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

/// Intercepts the Space key on the main window to toggle audio playback while
/// leaving text inputs (search box, inline editors, Q&A fields) untouched.
/// Implemented without an NSViewRepresentable so MainView avoids adding an extra
/// NSViewResponder to SwiftUI's hover/hit-test chain.
private final class PlaybackSpaceKeyMonitor: ObservableObject {
    var canToggle: () -> Bool = { false }
    var onToggle: () -> Void = {}
    var searchIsFocused = false
    private var monitor: Any?

    func install(
        canToggle: @escaping () -> Bool,
        onToggle: @escaping () -> Void
    ) {
        self.canToggle = canToggle
        self.onToggle = onToggle
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.keyCode == 49 else { return event }
            let blockedMods: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
            guard event.modifierFlags.intersection(blockedMods).isEmpty else { return event }
            guard let window = event.window ?? NSApp.keyWindow,
                  window.identifier == NSUserInterfaceItemIdentifier("resona-main"),
                  window === NSApp.keyWindow,
                  window.attachedSheet == nil
            else { return event }
            if let responder = window.firstResponder {
                if let textView = responder as? NSTextView, textView.isEditable || textView.isFieldEditor {
                    return event
                }
                if let textField = responder as? NSTextField, textField.isEditable {
                    return event
                }
            }
            guard !self.searchIsFocused, self.canToggle() else { return event }
            if !event.isARepeat { self.onToggle() }
            return nil
        }
    }

    func remove() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        remove()
    }
}

// MARK: - Drop Overlay, Recovery Banner, Compliance Notice & Per-Job Retranscribe Sheet

extension MainView {
    func recoveredSessionsBanner(_ info: (count: Int, latestTitle: String, latestID: String?)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.counterclockwise.circle.fill")
            Text(l.tf("recovery.bannerText", info.count, info.latestTitle))
                .font(Theme.TypeScale.uiControl)
            Spacer()
            if let id = info.latestID {
                Button(l.t("recovery.openLatest")) {
                    library.select(id: id)
                    appState.dismissRecoveredSessionsNotice()
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .controlSize(.small)
            }
            Button {
                appState.dismissRecoveredSessionsNotice()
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
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.accentBorder, lineWidth: 1)
        )
    }

    var complianceNoticeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
            Text(l.t("compliance.bannerText"))
                .font(Theme.TypeScale.uiControl)
            Spacer()
            Button(l.t("compliance.confirm")) {
                appState.complianceNoticeDismissedThisSession = true
            }
            .buttonStyle(SoftButtonStyle())
            .controlSize(.small)
            Button(l.t("compliance.dontShowAgain")) {
                settings.recordingCompliancePromptEnabled = false
                appState.complianceNoticeDismissedThisSession = true
            }
            .buttonStyle(.plain)
            .font(Theme.TypeScale.toolbarActionRegular)
            .foregroundStyle(.secondary)
        }
        .foregroundStyle(Theme.accent)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accentTint,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ImportDropOverlayView: View {
    let l: L10n

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
            VStack(spacing: 12) {
                Image(systemName: "square.and.arrow.down.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(l.t("import.dropTitle"))
                    .font(Theme.TypeScale.docH1)
                Text(l.t("import.dropSubtitle"))
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            )
        }
    }
}

private struct RetranscribeOptionsSheet: View {
    let recording: Recording
    let settings: AppSettings
    let l: L10n
    let onStart: (ASRRunOverrides) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedModelFamily: String = ""
    @State private var selectedLanguageHint: String = "auto"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(l.t("retranscribe.confirmTitle"))
                .font(Theme.TypeScale.pageTitle)
            Text(l.tf("retranscribe.sheetSubtitle", recording.title))
                .font(Theme.TypeScale.uiControl)
                .foregroundStyle(.secondary)

            SettingsControlRow(title: l.t("settings.asrModelFamily")) {
                Picker("", selection: $selectedModelFamily) {
                    Text(l.t("retranscribe.followGlobal")).tag("")
                    Text(l.t("settings.modelSenseVoice")).tag("sensevoice")
                    Text(l.t("settings.modelWhisper")).tag("whisper")
                }
                .labelsHidden()
                .frame(maxWidth: 230, alignment: .trailing)
            }

            if (selectedModelFamily.isEmpty ? settings.asrModelFamily : selectedModelFamily) == "whisper" {
                SettingsControlRow(title: l.t("settings.asrLanguageHint")) {
                    Picker("", selection: $selectedLanguageHint) {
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
                    .labelsHidden()
                    .frame(maxWidth: 200, alignment: .trailing)
                }
            }

            HStack {
                Spacer()
                Button(l.t("action.cancel")) { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                Button(l.t("retranscribe.confirmAction")) {
                    let overrides = ASRRunOverrides(
                        modelFamily: selectedModelFamily.isEmpty ? nil : selectedModelFamily,
                        languageHint: selectedLanguageHint == "auto" ? nil : selectedLanguageHint
                    )
                    dismiss()
                    onStart(overrides)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            selectedModelFamily = ""
            selectedLanguageHint = settings.asrLanguageHint
        }
    }
}
