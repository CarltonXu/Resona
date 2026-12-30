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
            if collapsed { return 72 }
            // Grip (14), outer vertical margin (8+12=20), controls (30 + 18), divider (1).
            return max(72, 34 + (showSubtitles ? subtitleHeight : 0)
                       + (showControls || !showSubtitles ? 48 : 0)
                       + (showSubtitles && showControls ? 1 : 0))
        }
    }

    private static let originKey = "overlayOrigin"
    private static let expandedSizeKey = "overlayExpandedSize"
    private static let expandedMinSize = NSSize(width: 780, height: 480)
    private static let defaultExpandedSize = NSSize(width: 960, height: 520)

    private var compactWidth: CGFloat {
        CGFloat(appState?.settings.overlayWidth ?? 720) + 4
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
                    .environmentObject(appState.settings)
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
            hosting.layer?.masksToBounds = false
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
                panel.minSize = Self.expandedMinSize
                panel.contentMinSize = Self.expandedMinSize
                hosting.layer?.masksToBounds = true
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
                let compactMin = NSSize(width: 520, height: 72)
                panel.minSize = compactMin
                panel.contentMinSize = compactMin
                hosting.layer?.masksToBounds = false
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
                    width: max(parts[0], Self.expandedMinSize.width),
                    height: max(parts[1], Self.expandedMinSize.height)
                )
            }
        }
        return Self.defaultExpandedSize
    }

    private func saveExpandedSize(_ size: NSSize) {
        guard size.width >= Self.expandedMinSize.width,
              size.height >= Self.expandedMinSize.height else { return }
        UserDefaults.standard.set("\(size.width),\(size.height)", forKey: Self.expandedSizeKey)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard wasExpanded else { return frameSize }
        return NSSize(
            width: max(frameSize.width, Self.expandedMinSize.width),
            height: max(frameSize.height, Self.expandedMinSize.height)
        )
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


