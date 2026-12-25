import AppKit
import Combine
import SwiftUI

/// Floating subtitle panel for meetings and memos: draggable anywhere,
/// collapsible to a capsule, expandable to a resizable two-column live
/// transcript + Smart Minutes workspace, remembers its position & size,
/// and optionally snaps to screen edges.
@MainActor
final class SubtitleOverlayController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var hosting: NSView?
    private weak var appState: AppState?
    private var snapWork: DispatchWorkItem?
    private var resizeCancellable: AnyCancellable?
    private var settingsCancellable: AnyCancellable?
    private var visibilityCancellable: AnyCancellable?
    private var visibilitySettingsCancellable: AnyCancellable?
    private var isProgrammaticFrameUpdate = false
    private var wasExpanded = false
    private var lastLayout: Layout?
    private var panelShouldBeVisible = false
    private var screenObserver: NSObjectProtocol?

    /// Only these values can change the panel geometry. Transcript updates and
    /// transport controls must never resize or reposition the native window.
    private struct Layout: Equatable {
        let collapsed: Bool
        let expanded: Bool
        let width: CGFloat
        let subtitleHeight: CGFloat
        let showSubtitles: Bool
        let showControls: Bool

        var compactHeight: CGFloat {
            if collapsed { return 64 }
            // Grip (14), outer padding (16), controls (30 + 18), divider (1).
            return max(64, 30 + (showSubtitles ? subtitleHeight : 0)
                       + (showControls || !showSubtitles ? 48 : 0)
                       + (showSubtitles && showControls ? 1 : 0))
        }
    }

    private static let originKey = "overlayOrigin"
    private static let expandedSizeKey = "overlayExpandedSize"
    private static let defaultExpandedSize = NSSize(width: 960, height: 520)

    private var compactWidth: CGFloat {
        CGFloat(appState?.settings.overlayWidth ?? 720)
    }

    /// Keep panel visibility alive independently of the main window's SwiftUI
    /// lifecycle. Closing the main window must not leave a stopped session's
    /// floating panel orphaned on screen.
    func bind(appState: AppState) {
        self.appState = appState
        guard visibilityCancellable == nil else { return }

        visibilityCancellable = appState.session.$state
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncVisibility() }

        // objectWillChange fires in willSet; receiving on the main
        // queue defers the read until the new value has landed
        // (PR #7 review — same for the resize subscription below).
        visibilitySettingsCancellable = appState.settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncVisibility() }

        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.reclampToScreens() }
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.syncVisibility()
        }
    }

    func show(appState: AppState) {
        bind(appState: appState)
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: compactWidth, height: 230),
                styleMask: [.nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isMovable = true
            // Only explicit drag handles move the panel, never control clicks.
            panel.isMovableByWindowBackground = false
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.minSize = NSSize(width: 520, height: 64)
            panel.maxSize = NSSize(width: 1600, height: 1100)
            panel.delegate = self

            let hosting = NSHostingView(
                rootView: FloatingPanelView(settings: appState.settings)
                    .environmentObject(appState)
                    .environmentObject(appState.session)
                    .environmentObject(appState.intelligence)
            )
            // Prevent SwiftUI intrinsic size changes from shifting NSPanel origin/width.
            hosting.sizingOptions = []
            // Autoresizing only, no Auto Layout participation: a
            // graph change must never post a constraint update for
            // this window (layout-recursion crash class, 2026-12-24).
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.wantsLayer = true
            hosting.layer?.masksToBounds = true
            panel.contentView = hosting
            self.hosting = hosting
            panel.setFrameOrigin(restoredOrigin(width: compactWidth))
            self.panel = panel

            // Only the two layout flags can resize the panel; subscribing
            // to all of AppState resized on every transcript update.
            resizeCancellable = appState.$overlayCollapsed
                .combineLatest(appState.$overlayExpanded)
                .sink { [weak self] _ in
                    DispatchQueue.main.async { self?.resizeToFit() }
                }
            settingsCancellable = appState.settings.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    // Defer out of the publishing/layout cycle:
                    // resizing the panel synchronously inside a
                    // SwiftUI graph change can re-enter AppKit's
                    // constraint update pass.
                    DispatchQueue.main.async { self?.resizeToFit() }
                }
        }
        if let panel {
            // Never re-show off-screen (dragged away / display gone).
            let clamped = clampToScreen(panel.frame, on: panel.screen)
            if clamped.origin != panel.frame.origin {
                applyFrame(clamped, to: panel)
                saveOrigin(clamped.origin)
            }
        }
        panel?.orderFrontRegardless()
        panelShouldBeVisible = true
        resizeToFit()
    }

    func hide() {
        snapWork?.cancel()
        snapWork = nil
        if let panel {
            saveOrigin(panel.frame.origin)
        }
        panel?.orderOut(nil)
        panelShouldBeVisible = false
    }

    private func syncVisibility() {
        guard let appState else {
            hide()
            return
        }
        let shouldShow = appState.session.isActive
            && (appState.settings.showOverlay || appState.settings.showFloatingBar)
        guard shouldShow != panelShouldBeVisible else { return }
        if shouldShow {
            show(appState: appState)
        } else {
            hide()
        }
    }

    /// Resize the panel cleanly without causing horizontal drift.
    /// In expanded split mode, enable `.titled + .resizable` (with hidden chrome)
    /// so macOS natively allows dragging any corner or edge to resize.
    private func resizeToFit() {
        guard let panel, let hosting, let appState else { return }
        let layout = Layout(
            collapsed: appState.overlayCollapsed,
            expanded: appState.overlayExpanded && !appState.overlayCollapsed,
            width: compactWidth,
            subtitleHeight: CGFloat(appState.settings.overlayMaxHeight),
            showSubtitles: appState.settings.showOverlay,
            showControls: appState.settings.showFloatingBar
        )
        guard layout != lastLayout else { return }
        lastLayout = layout
        snapWork?.cancel()
        snapWork = nil
        let isExpanded = layout.expanded
        // Capture before changing styleMask: AppKit may adjust the native frame.
        let previousFrame = panel.frame

        if isExpanded != wasExpanded {
            wasExpanded = isExpanded
            if isExpanded {
                isProgrammaticFrameUpdate = true
                panel.styleMask.insert([.titled, .resizable])
                panel.titleVisibility = .hidden
                panel.titlebarAppearsTransparent = true
                panel.standardWindowButton(.closeButton)?.isHidden = true
                panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
                panel.standardWindowButton(.zoomButton)?.isHidden = true
                panel.hasShadow = true
                panel.minSize = NSSize(width: 680, height: 380)
                hosting.layer?.cornerRadius = 16
                let saved = restoredExpandedSize()
                var frame = previousFrame
                frame.origin.y += frame.height - saved.height
                frame.size = saved
                panel.setFrame(clampToScreen(frame, on: panel.screen ?? NSScreen.main), display: true)
                isProgrammaticFrameUpdate = false
            } else {
                saveExpandedSize(panel.frame.size)
                isProgrammaticFrameUpdate = true
                panel.styleMask.remove([.titled, .resizable])
                panel.hasShadow = false
                panel.minSize = NSSize(width: 520, height: 64)
                hosting.layer?.cornerRadius = 0
                let width = layout.width
                let height = layout.compactHeight
                var frame = previousFrame
                frame.origin.y += frame.height - height
                frame.size = NSSize(width: width, height: height)
                panel.setFrame(clampToScreen(frame, on: panel.screen ?? NSScreen.main), display: true)
                isProgrammaticFrameUpdate = false
            }
            return
        }

        // In expanded split mode, respect the user's manual window size.
        if isExpanded { return }

        // A ScrollView's fittingSize is not its content height. Use an explicit
        // viewport so incoming text cannot collapse the subtitle area or create
        // a feedback loop between SwiftUI layout and NSWindow frame changes.
        let width = layout.width
        let height = layout.compactHeight

        let heightDelta = abs(height - panel.frame.height)
        let widthDelta = abs(width - panel.frame.width)
        guard heightDelta > 0.5 || widthDelta > 0.5 else { return }

        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: width, height: height)
        applyFrame(clampToScreen(frame, on: panel.screen ?? NSScreen.main), to: panel)
    }

    private func applyFrame(_ frame: NSRect, to panel: NSPanel) {
        isProgrammaticFrameUpdate = true
        panel.setFrame(frame, display: true)
        isProgrammaticFrameUpdate = false
    }

    /// Clamp into the visible frame of the screen the panel overlaps most
    /// (nearest screen when it overlaps none, e.g. after a display is
    /// unplugged) — PresentationCore owns the rule, this only bridges types.
    private func clampToScreen(_ frame: NSRect, on screen: NSScreen?) -> NSRect {
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        let clamped = PresentationGeometry.clamp(frame: frame.petRect, into: screens)
        return NSRect(x: clamped.origin.x, y: clamped.origin.y,
                      width: frame.width, height: frame.height)
    }

    /// Display set changed: pull the panel back on-screen if needed.
    func reclampToScreens() {
        guard let panel, panel.isVisible else { return }
        let clamped = clampToScreen(panel.frame, on: panel.screen)
        if clamped.origin != panel.frame.origin {
            applyFrame(clamped, to: panel)
            saveOrigin(clamped.origin)
        }
    }

    // MARK: - Position & size memory + edge snap

    private func restoredOrigin(width: CGFloat) -> NSPoint {
        if let stored = UserDefaults.standard.string(forKey: Self.originKey) {
            let parts = stored.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                // Restored origins are clamped against the *current* screen
                // set: a position saved on a since-unplugged display must
                // not restore off-screen.
                let frame = NSRect(x: parts[0], y: parts[1], width: width, height: 230)
                return clampToScreen(frame, on: NSScreen.main).origin
            }
        }
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            return NSPoint(x: frame.midX - width / 2, y: frame.minY + 28)
        }
        return NSPoint(x: 100, y: 100)
    }

    private func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set("\(origin.x),\(origin.y)", forKey: Self.originKey)
    }

    private func restoredExpandedSize() -> NSSize {
        if let stored = UserDefaults.standard.string(forKey: Self.expandedSizeKey) {
            let parts = stored.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                return NSSize(
                    width: max(parts[0], 680),
                    height: max(parts[1], 380)
                )
            }
        }
        return Self.defaultExpandedSize
    }

    private func saveExpandedSize(_ size: NSSize) {
        guard size.width >= 680, size.height >= 380 else { return }
        UserDefaults.standard.set("\(size.width),\(size.height)", forKey: Self.expandedSizeKey)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate, let panel, wasExpanded else { return }
        saveExpandedSize(panel.frame.size)
        saveOrigin(panel.frame.origin)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate, let panel,
              NSEvent.pressedMouseButtons & 1 != 0 else { return }
        saveOrigin(panel.frame.origin)
        // Always settle after a drag (clamp back on-screen), not
        // only when edge snap is enabled: a manual drag must not
        // be able to lose the panel off-screen (PR #7 review).
        snapWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.settleAfterDrag() }
        }
        snapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func settleAfterDrag() {
        guard let panel, panel.isVisible else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.settleAfterDrag() }
            }
            snapWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            return
        }
        reclampToScreens()
        snapToEdge()
    }

    private func snapToEdge() {
        guard let panel, panel.isVisible,
              appState?.settings.overlayEdgeSnap == true,
              let screen = panel.screen ?? NSScreen.main else { return }
        // Keep following an actual drag, but snap only after the mouse is up.
        if NSEvent.pressedMouseButtons & 1 != 0 {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.snapToEdge() }
            }
            snapWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            return
        }
        let visible = screen.visibleFrame
        var frame = panel.frame
        let margin: CGFloat = 16
        let threshold: CGFloat = 42
        if abs(frame.minX - visible.minX) < threshold {
            frame.origin.x = visible.minX + margin
        } else if abs(frame.maxX - visible.maxX) < threshold {
            frame.origin.x = visible.maxX - frame.width - margin
        }
        if abs(frame.minY - visible.minY) < threshold {
            frame.origin.y = visible.minY + margin
        } else if abs(frame.maxY - visible.maxY) < threshold {
            frame.origin.y = visible.maxY - frame.height - margin
        }
        if frame.origin != panel.frame.origin {
            applyFrame(frame, to: panel)
            saveOrigin(frame.origin)
        }
    }
}


// MARK: - Scroll-follow container
//
// Wraps a transcript ScrollView with the PresentationCore policy: follow
// new content only while pinned to the bottom; scrolling up to re-read
// pauses following, returning to the bottom resumes it. Distance from the
// bottom is measured with a sentinel at the content's end. Content growth
// briefly inflates that distance before the follow-scroll lands, so
// distance *increases* are ignored for a short grace window after each
// content change (decreases — the reader returning — always count), and
// the last distance is re-observed after the window so a reader who
// scrolled up during it is still honoured.

private struct ScrollBottomDistanceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct FollowScrollView<Content: View>: View {
    let showsIndicators: Bool
    let autoScrollEnabled: Bool
    /// Changes whenever content grows/changes (last id + text lengths).
    let contentTrigger: String
    let lastItemID: UUID?
    @ViewBuilder let content: () -> Content

    @State private var follow = ScrollFollowState()
    @State private var viewportHeight: CGFloat = 0
    @State private var lastDistance: CGFloat = 0
    @State private var grace = ScrollGraceWindow()
    @State private var reobserveWork: DispatchWorkItem?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: showsIndicators) {
                content()
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: ScrollBottomDistanceKey.self,
                                value: geo.frame(in: .named("followScroll")).maxY)
                        }
                    )
            }
            .coordinateSpace(name: "followScroll")
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { viewportHeight = geo.size.height }
                        .onChange(of: geo.size.height) { viewportHeight = geo.size.height }
                }
            )
            .onPreferenceChange(ScrollBottomDistanceKey.self) { contentBottom in
                guard viewportHeight > 0 else { return }
                let distance = contentBottom - viewportHeight
                lastDistance = distance
                if distance <= CGFloat(ScrollFollowState.pinThreshold)
                    || !grace.isActive(now: Date().timeIntervalSinceReferenceDate) {
                    follow.observe(distanceFromBottom: Double(distance))
                }
            }
            .onAppear {
                follow.reset()
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: contentTrigger) {
                // Grace is anchored, not renewed: continuous partial
                // updates must not starve the re-observation that
                // honours a reader who scrolled up (PR #7 review).
                let opened = grace.contentChanged(
                    now: Date().timeIntervalSinceReferenceDate)
                if follow.shouldAutoScroll(autoScrollEnabled: autoScrollEnabled) {
                    scrollToBottom(proxy, animated: true)
                }
                if opened {
                    reobserveWork?.cancel()
                    let work = DispatchWorkItem {
                        follow.observe(distanceFromBottom: Double(lastDistance))
                    }
                    reobserveWork = work
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + ScrollGraceWindow.duration + 0.05,
                        execute: work)
                }
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let lastItemID else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(lastItemID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(lastItemID, anchor: .bottom)
        }
    }
}

extension NSRect {
    var petRect: PetRect {
        PetRect(origin: PetPoint(x: origin.x, y: origin.y),
                size: PetSize(width: width, height: height))
    }
}

/// Invisible AppKit drag surface: mouse-down anywhere on it drags the
/// window.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

struct FloatingPanelView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings

    private var l: L10n { settings.l10n }

    /// Panel width minus the content's own 8pt padding on both sides.
    /// Framing content at the full panel width and then padding it made
    /// the content 16pt wider than the window, clipping both edges.
    private var contentWidth: CGFloat {
        CGFloat(PresentationGeometry.overlayContentWidth(
            panelWidth: settings.overlayWidth))
    }

    var body: some View {
        Group {
            if appState.overlayCollapsed {
                collapsedCapsule
                    .frame(width: contentWidth)
            } else if appState.overlayExpanded {
                expandedSplitOverlay
                    .frame(minWidth: 680, maxWidth: .infinity,
                           minHeight: 380, maxHeight: .infinity)
            } else {
                unifiedCompactOverlay
                    .frame(width: contentWidth)
            }
        }
        .preferredColorScheme(colorScheme)
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var gripStrip: some View {
        ZStack {
            WindowDragHandle()
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 36, height: 4)
        }
        .frame(height: 14)
        .contentShape(Rectangle())
    }

    /// Unified Feishu-style rectangular overlay: live subtitles on top fused
    /// seamlessly with the bottom control toolbar inside one glass container.
    private var unifiedCompactOverlay: some View {
        VStack(spacing: 0) {
            gripStrip
            if settings.showOverlay {
                subtitleScrollList(
                    maxHeight: CGFloat(settings.overlayMaxHeight),
                    items: session.recentSegments
                )
                if settings.showFloatingBar {
                    Divider().overlay(Color.white.opacity(0.12))
                }
            }
            if settings.showFloatingBar || !settings.showOverlay {
                controlBar(embedded: true)
            }
        }
        .background(overlayContainerBackground(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
        .padding(8)
    }

    /// Expanded resizable two-column split overlay with draggable divider,
    /// rounded outer corners, left transcript + bottom controls, right Live Summary.
    private var expandedSplitOverlay: some View {
        GeometryReader { geo in
            let minLeft: CGFloat = 300
            let minRight: CGFloat = 320
            let totalWidth = max(geo.size.width, minLeft + minRight + 1)
            let maxLeft = max(minLeft, totalWidth - minRight - 1)
            let leftWidth = min(max(CGFloat(settings.overlaySplitLeftWidth), minLeft), maxLeft)

            HStack(spacing: 0) {
                // Left column: header + live transcript + bottom transport
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            WindowDragHandle()
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Image(systemName: "line.3.horizontal")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                )
                            Text(session.currentKind.displayName(l))
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                appState.overlayExpanded = false
                            } label: {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                                    .background(Theme.subtleFill, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help(l.t("overlay.restoreSplit"))

                            Button {
                                appState.overlayExpanded = false
                                appState.overlayCollapsed = true
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                                    .background(Theme.subtleFill, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help(l.t("overlay.collapse"))
                        }

                        if session.currentKind == .meeting {
                            HStack(spacing: 8) {
                                if intelligence.isConfigured {
                                    Button {
                                        session.sessionTranslateEnabled.toggle()
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: session.sessionTranslateEnabled
                                                  ? "character.bubble.fill" : "character.bubble")
                                                .font(.system(size: 10, weight: .semibold))
                                            Text(l.t("session.liveTranslate"))
                                                .font(.caption.weight(.medium))
                                        }
                                        .foregroundStyle(session.sessionTranslateEnabled ? Theme.accent : .secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(
                                            session.sessionTranslateEnabled ? Theme.accentTint : Theme.subtleFill,
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    if session.sessionTranslateEnabled {
                                        Picker("", selection: $settings.translationTargetLanguage) {
                                            Text(l.t("lang.auto")).tag("auto")
                                            Text("简体中文").tag("zh")
                                            Text("English").tag("en")
                                            Text("日本語").tag("ja")
                                            Text("한국어").tag("ko")
                                            Text("Español").tag("es")
                                            Text("ภาษาไทย").tag("th")
                                        }
                                        .labelsHidden()
                                        .controlSize(.small)
                                        .frame(maxWidth: 140)
                                    }
                                }
                                Spacer()
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 10)

                    Divider().opacity(0.6)

                    splitTranscriptScrollList(items: session.liveSegments)

                    VStack(spacing: 12) {
                        LiveResonanceWave(
                            meter: session.meter,
                            active: session.isRecording,
                            color: session.isRecording ? Theme.accent : .secondary
                        )
                        .frame(height: 22)
                        .padding(.horizontal, 20)

                        HStack(spacing: 10) {
                            LiveElapsedText(meter: session.meter)
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.primary)

                            Spacer()

                            Button {
                                session.togglePause()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(session.isPaused ? l.t("session.resume") : l.t("session.pause"))
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background(Theme.accentTint, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                session.stop()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "stop.fill")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(l.t("session.stop"))
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(Theme.recordRed)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background(Theme.recordRed.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 18)
                    }
                    .padding(.vertical, 14)
                    .background(Theme.surface.opacity(0.5))
                }
                .frame(width: leftWidth)
                .frame(maxHeight: .infinity)
                .background(Theme.window)

                // Draggable split divider
                SplitResizeDivider(
                    currentWidth: leftWidth,
                    minWidth: minLeft,
                    maxWidth: maxLeft
                ) { newWidth in
                    settings.overlaySplitLeftWidth = Double(newWidth)
                }

                // Right column: Live Summary / Smart Minutes
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        WindowDragHandle()
                            .frame(maxWidth: .infinity, maxHeight: 28)
                            .overlay(alignment: .leading) {
                                Text(l.t("tab.minutes"))
                                    .font(.headline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                        if intelligence.state(for: .minutes).isRunning {
                            ProgressView().controlSize(.small)
                        } else if intelligence.isConfigured && !session.segments.isEmpty {
                            Button {
                                appState.generateMinutes()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26)
                                    .background(Theme.subtleFill, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                    Divider().opacity(0.6)

                    ScrollView {
                        if intelligence.liveMinutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            VStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(Theme.accentTint)
                                        .frame(width: 64, height: 64)
                                    Image(systemName: "doc.text.magnifyingglass")
                                        .font(.system(size: 26, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                }
                                Text(l.t("overlay.minutesEmpty"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 300)
                            }
                            .frame(maxWidth: .infinity, minHeight: 300)
                            .padding(24)
                        } else {
                            RichMarkdownView(markdown: intelligence.liveMinutesMarkdown)
                                .padding(20)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.window)
            }
            .background(Theme.window)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
        }
        .ignoresSafeArea()
    }

    private func splitTranscriptScrollList(items: [Segment]) -> some View {
        FollowScrollView(
            showsIndicators: true,
            autoScrollEnabled: settings.autoScroll,
            contentTrigger: scrollTrigger(items),
            lastItemID: items.last?.id
        ) {
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        Text(session.micTrackInterrupted ? l.t("session.micInterrupted")
                             : session.isPaused ? l.t("overlay.paused") : l.t("overlay.listening"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                    }
                    ForEach(items) { segment in
                        let speakerColor = Theme.speakerColor(for: segment)
                        let badgeText = SpeakerAvatarFormatter.badgeText(
                            speakerName: segment.speakerName,
                            speakerID: segment.speakerID,
                            track: segment.track,
                            isChinese: l.isChinese
                        )
                        HStack(alignment: .top, spacing: 8) {
                            Text(badgeText)
                                .font(badgeText.count > 1
                                      ? .system(size: 9, weight: .bold)
                                      : .caption2.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(
                                    speakerColor,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 3) {
                                if let name = segment.speakerName, !name.isEmpty,
                                   SpeakerAvatarFormatter.isNamedSpeaker(
                                    speakerName: name, speakerID: segment.speakerID
                                   ) {
                                    Text(name)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(speakerColor)
                                }
                                Text(segment.text)
                                    .font(.callout)
                                    .foregroundStyle(segment.isPartial ? .secondary : .primary)
                                    .italic(segment.isPartial)
                                if settings.showTranslation,
                                   let translation = segment.translation,
                                   !translation.isEmpty {
                                    Text(translation)
                                        .font(.caption)
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                        }
                        .id(segment.id)
                    }
                }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func scrollTrigger(_ items: [Segment]) -> String {
        guard let last = items.last else { return "empty" }
        return "\(items.count)|\(last.id)|\(last.text.count)|\(last.translation?.count ?? 0)"
    }

    private func overlayContainerBackground(cornerRadius: CGFloat) -> some View {
        ZStack {
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(max(settings.overlayOpacity * 0.72, 0.45)))
            WindowDragHandle()
        }
    }

    private var collapsedCapsule: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(session.isRecording ? Theme.recordRed : Color.orange)
                .frame(width: 8, height: 8)
            LiveResonanceWave(
                meter: session.meter,
                active: session.isRecording,
                color: .white
            )
            .frame(width: 76, height: 22)
            LiveElapsedText(meter: session.meter)
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
            barButton(systemImage: "chevron.up", help: l.t("overlay.expand")) {
                appState.overlayCollapsed = false
            }
            barButton(systemImage: "arrow.up.left.and.arrow.down.right",
                      help: l.t("overlay.expandSplit")) {
                appState.overlayCollapsed = false
                appState.overlayExpanded = true
            }
            barButton(systemImage: "stop.fill", destructive: true,
                      help: l.t("session.stopMeeting")) {
                session.stop()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            ZStack {
                VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                Capsule().fill(Color.black.opacity(settings.overlayOpacity * 0.65))
                WindowDragHandle()
            }
            .clipShape(Capsule())
        )
        .overlay(
            Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(10)
    }

    private func subtitleScrollList(maxHeight: CGFloat, items: [Segment]) -> some View {
        FollowScrollView(
            showsIndicators: false,
            autoScrollEnabled: settings.autoScroll,
            contentTrigger: scrollTrigger(items),
            lastItemID: items.last?.id
        ) {
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        HStack(spacing: 10) {
                            LiveResonanceWave(
                                meter: session.meter,
                                active: session.isRecording,
                                color: .white
                            )
                            .frame(width: 68, height: 20)
                            Text(session.micTrackInterrupted ? l.t("session.micInterrupted")
                                                   : session.isPaused ? l.t("overlay.paused")
                                                   : l.t("overlay.listening"))
                                .font(.system(size: settings.subtitleFontSize - 2,
                                              weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    ForEach(items) { segment in
                        let speakerColor = Theme.speakerColor(for: segment)
                        let badgeText = SpeakerAvatarFormatter.badgeText(
                            speakerName: segment.speakerName,
                            speakerID: segment.speakerID,
                            track: segment.track,
                            isChinese: l.isChinese
                        )
                        HStack(alignment: .top, spacing: 10) {
                            Text(badgeText)
                                .font(badgeText.count > 1
                                      ? .system(size: 9, weight: .bold)
                                      : .caption2.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(
                                    speakerColor.opacity(0.88),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .padding(.top, 3)

                            VStack(alignment: .leading, spacing: 3) {
                                if let name = segment.speakerName, !name.isEmpty,
                                   SpeakerAvatarFormatter.isNamedSpeaker(
                                    speakerName: name, speakerID: segment.speakerID
                                   ) {
                                    Text(name)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.72))
                                }
                                if settings.showOriginal {
                                    Text(segment.text)
                                        .font(.system(size: settings.subtitleFontSize,
                                                      weight: .semibold))
                                        .foregroundStyle(
                                            segment.isPartial
                                                ? .white.opacity(0.65) : .white)
                                        .italic(segment.isPartial)
                                }
                                if settings.showTranslation,
                                   let translation = segment.translation,
                                   !translation.isEmpty {
                                    Text(translation)
                                        .font(.system(size: settings.subtitleFontSize - 2))
                                        .foregroundStyle(Color(red: 0.85, green: 0.82, blue: 1.0))
                                }
                            }
                        }
                        .id(segment.id)
                    }
                }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(height: maxHeight)
    }

    private func controlBar(embedded: Bool = false) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(session.isRecording ? Theme.recordRed : Color.orange)
                    .frame(width: 8, height: 8)
                LiveElapsedText(meter: session.meter)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
            }

            LiveResonanceWave(
                meter: session.meter,
                active: session.isRecording,
                color: .white
            )
            .frame(width: 68, height: 20)

            Spacer(minLength: 4)

            barButton(
                systemImage: session.isPaused ? "play.fill" : "pause.fill",
                help: session.isPaused ? l.t("session.resume") : l.t("session.pause")
            ) { session.togglePause() }

            barButton(systemImage: "stop.fill", destructive: true,
                      help: l.t("session.stopMeeting")) {
                session.stop()
            }

            barButton(
                systemImage: settings.showOverlay
                    ? "captions.bubble.fill" : "captions.bubble",
                active: settings.showOverlay,
                help: l.t("overlay.subtitleToggle")
            ) { settings.showOverlay.toggle() }

            if session.currentKind == .meeting {
                barButton(
                    systemImage: settings.showTranslation
                        ? "character.bubble.fill" : "character.bubble",
                    active: settings.showTranslation,
                    help: l.t("overlay.translationToggle")
                ) { settings.showTranslation.toggle() }
            }

            barButton(
                systemImage: "arrow.up.left.and.arrow.down.right",
                active: appState.overlayExpanded,
                help: l.t("overlay.expandSplit")
            ) {
                appState.overlayExpanded.toggle()
            }

            barButton(systemImage: "chevron.down", help: l.t("overlay.collapse")) {
                appState.overlayExpanded = false
                appState.overlayCollapsed = true
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, embedded ? 9 : 8)
    }

    private func barButton(
        systemImage: String,
        active: Bool = false,
        destructive: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(destructive ? Theme.recordRed : .white)
                .frame(width: 30, height: 30)
                .background(
                    destructive
                        ? Theme.recordRed.opacity(0.2)
                        : (active ? Theme.accent.opacity(0.45) : Color.white.opacity(0.14)),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct SplitResizeDivider: View {
    let currentWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onChange: (CGFloat) -> Void

    @State private var dragStartWidth: CGFloat?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1)
            Rectangle()
                .fill(Color.clear)
                .frame(width: 8)
                .contentShape(Rectangle())
        }
        .frame(width: 8)
        .onHover { hovering in
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let base = dragStartWidth ?? currentWidth
                    if dragStartWidth == nil { dragStartWidth = currentWidth }
                    let proposed = min(max(base + value.translation.width, minWidth), maxWidth)
                    onChange(proposed)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                }
        )
    }
}

/// Live style preview shown in Settings -> Subtitles & Overlay so users can
/// tune font size, opacity, width, and toggles with immediate visual feedback.
struct OverlayStylePreview: View {
    @ObservedObject var settings: AppSettings

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                if settings.showOverlay {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(l.t("track.systemShort"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Theme.accent.opacity(0.85),
                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 3) {
                                if settings.showOriginal {
                                    Text(l.t("overlay.previewSample"))
                                        .font(.system(size: settings.subtitleFontSize,
                                                      weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                }
                                if settings.showTranslation {
                                    Text(l.t("overlay.previewTrans"))
                                        .font(.system(size: settings.subtitleFontSize - 2))
                                        .foregroundStyle(Color(red: 0.85, green: 0.82, blue: 1.0))
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: min(CGFloat(settings.overlayMaxHeight) * 0.38, 110),
                           alignment: .center)

                    if settings.showFloatingBar {
                        Divider().overlay(Color.white.opacity(0.12))
                    }
                }
                if settings.showFloatingBar || !settings.showOverlay {
                    HStack(spacing: 10) {
                        Circle().fill(Theme.recordRed).frame(width: 7, height: 7)
                        Text("01:24")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                        ResonanceWave(level: 0.55, active: false, color: .white)
                            .frame(width: 50, height: 16)
                        Spacer()
                        Image(systemName: "pause.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.15), in: Circle())
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.recordRed)
                            .frame(width: 22, height: 22)
                            .background(Theme.recordRed.opacity(0.22), in: Circle())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
            }
            .frame(maxWidth: CGFloat(settings.overlayWidth) * 0.65)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(max(settings.overlayOpacity * 0.72, 0.45)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
