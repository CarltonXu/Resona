import AppKit
import Combine
import SwiftUI

/// Floating subtitle panel for meetings and memos: draggable anywhere
/// (grip strip + any empty area), collapsible to a capsule, remembers
/// its position, optionally snaps to screen edges. The panel height is
/// driven by the SwiftUI content's fitting size, so larger subtitle
/// fonts grow the panel instead of clipping the control bar.
/// Non-activating so it never steals focus from the meeting app.
@MainActor
final class SubtitleOverlayController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var hosting: NSView?
    private weak var appState: AppState?
    private var snapWork: DispatchWorkItem?
    private var resizeCancellable: AnyCancellable?

    private static let originKey = "overlayOrigin"
    private static let panelWidth: CGFloat = 760

    func show(appState: AppState) {
        self.appState = appState
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 230),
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
            panel.isMovableByWindowBackground = true
            panel.delegate = self
            let hosting = NSHostingView(
                rootView: FloatingPanelView(settings: appState.settings)
                    .environmentObject(appState)
            )
            panel.contentView = hosting
            self.hosting = hosting
            panel.setFrameOrigin(restoredOrigin(for: panel))
            self.panel = panel

            // Content-driven height: any state/settings change may alter
            // the fitting size (font size, segment count, collapse).
            // Debounce one runloop turn so SwiftUI has laid out first.
            resizeCancellable = appState.objectWillChange
                .sink { [weak self] _ in
                    DispatchQueue.main.async { self?.resizeToFit() }
                }
        }
        panel?.orderFrontRegardless()
        resizeToFit()
    }

    func hide() {
        if let panel {
            saveOrigin(panel.frame.origin)
        }
        panel?.orderOut(nil)
    }

    /// Resize the panel to the content's fitting height, anchored at the
    /// bottom edge so the control bar never jumps or clips.
    private func resizeToFit() {
        guard let panel, let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let height = max(min(fitting.height, 560), 64)
        guard abs(height - panel.frame.height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: Self.panelWidth, height: height)
        panel.setFrame(frame, display: true)
    }

    // MARK: - Position memory + edge snap

    private func restoredOrigin(for panel: NSPanel) -> NSPoint {
        if let stored = UserDefaults.standard.string(forKey: Self.originKey) {
            let parts = stored.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                return NSPoint(x: parts[0], y: parts[1])
            }
        }
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            return NSPoint(x: frame.midX - Self.panelWidth / 2,
                           y: frame.minY + 28)
        }
        return NSPoint(x: 100, y: 100)
    }

    private func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set("\(origin.x),\(origin.y)", forKey: Self.originKey)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel else { return }
        saveOrigin(panel.frame.origin)
        guard appState?.settings.overlayEdgeSnap == true else { return }
        // Snap after the drag settles, not while the user is holding it.
        snapWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.snapToEdge() }
        }
        snapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func snapToEdge() {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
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
            panel.setFrame(frame, display: true, animate: true)
            saveOrigin(frame.origin)
        }
    }
}

/// Invisible AppKit drag surface: mouse-down anywhere on it drags the
/// window. SwiftUI text/buttons otherwise swallow the drag, which made
/// isMovableByWindowBackground unreliable.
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
    @ObservedObject var settings: AppSettings

    private var l: L10n { settings.l10n }

    var body: some View {
        Group {
            if appState.overlayCollapsed {
                collapsedCapsule
            } else {
                VStack(spacing: 10) {
                    gripStrip
                    if settings.showOverlay {
                        subtitleArea
                    }
                    if settings.showFloatingBar {
                        controlBar
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .frame(width: 740)
        .preferredColorScheme(colorScheme)
        .animation(.spring(response: 0.35, dampingFraction: 0.85),
                   value: appState.overlayCollapsed)
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Always-visible drag grip: subtle pill at the top of the panel.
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

    /// Collapsed: living wave, timer, and quick expand/stop.
    private var collapsedCapsule: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(appState.isRecording ? Theme.recordRed : Color.orange)
                .frame(width: 8, height: 8)
            ResonanceWave(
                level: max(appState.systemLevel, appState.micLevel),
                active: appState.isRecording,
                color: .white
            )
            .frame(width: 76, height: 22)
            Text(appState.elapsedLabel)
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
            barButton(systemImage: "chevron.up", help: l.t("overlay.expand")) {
                appState.overlayCollapsed = false
            }
            barButton(systemImage: "stop.fill", destructive: true,
                      help: l.t("session.stopMeeting")) {
                appState.stop()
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

    private var subtitleArea: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    if appState.recentSegments.isEmpty {
                        HStack(spacing: 10) {
                            ResonanceWave(
                                level: max(appState.systemLevel, appState.micLevel),
                                active: appState.isRecording,
                                color: .white
                            )
                            .frame(width: 68, height: 20)
                            Text(appState.isPaused ? l.t("overlay.paused")
                                                   : l.t("overlay.listening"))
                                .font(.system(size: settings.subtitleFontSize - 2,
                                              weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    ForEach(appState.recentSegments) { segment in
                        HStack(alignment: .top, spacing: 10) {
                            Text(l.t(segment.track == .system
                                     ? "track.systemShort" : "track.micShort"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(
                                    (segment.track == .system ? Theme.accent : Theme.memoAccent)
                                        .opacity(0.85),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .padding(.top, 3)

                            VStack(alignment: .leading, spacing: 3) {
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
                .padding(.vertical, 14)
            }
            .frame(maxHeight: 240)
            .onChange(of: appState.recentSegments.last?.text) {
                if let last = appState.recentSegments.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        // Soft top fade instead of a hard cut.
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.25), location: 0),
                    .init(color: .black, location: 0.16),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        )
        .background(
            ZStack {
                VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(settings.overlayOpacity * 0.65))
                WindowDragHandle()
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
    }

    private var controlBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(appState.isRecording ? Theme.recordRed : Color.orange)
                    .frame(width: 8, height: 8)
                Text(appState.elapsedLabel)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
            }

            ResonanceWave(
                level: max(appState.systemLevel, appState.micLevel),
                active: appState.isRecording,
                color: .white
            )
            .frame(width: 70, height: 20)

            Divider().frame(height: 16).overlay(Color.white.opacity(0.22))

            barButton(
                systemImage: appState.isPaused ? "play.fill" : "pause.fill",
                help: appState.isPaused ? l.t("session.resume") : l.t("session.pause")
            ) { appState.togglePause() }

            barButton(systemImage: "stop.fill", destructive: true,
                      help: l.t("session.stopMeeting")) {
                appState.stop()
            }

            barButton(
                systemImage: settings.showOverlay
                    ? "captions.bubble.fill" : "captions.bubble",
                active: settings.showOverlay,
                help: l.t("overlay.subtitleToggle")
            ) { settings.showOverlay.toggle() }

            if appState.currentKind == .meeting {
                barButton(
                    systemImage: settings.showTranslation
                        ? "character.bubble.fill" : "character.bubble",
                    active: settings.showTranslation,
                    help: l.t("overlay.translationToggle")
                ) { settings.showTranslation.toggle() }
            }

            barButton(systemImage: "chevron.down", help: l.t("overlay.collapse")) {
                appState.overlayCollapsed = true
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
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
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
