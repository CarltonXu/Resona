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
    private static let compactWidth: CGFloat = 760
    private static let expandedWidth: CGFloat = 960
    private static let expandedHeight: CGFloat = 500

    private var targetWidth: CGFloat {
        (appState?.overlayExpanded == true && appState?.overlayCollapsed == false)
            ? Self.expandedWidth : Self.compactWidth
    }

    func show(appState: AppState) {
        self.appState = appState
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: Self.compactWidth, height: 230),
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
    /// bottom edge and clamped inside the visible screen so expanding never clips.
    private func resizeToFit() {
        guard let panel, let hosting else { return }
        let isExpanded = (appState?.overlayExpanded == true && appState?.overlayCollapsed == false)
        let width = targetWidth
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let height = isExpanded ? Self.expandedHeight : max(min(fitting.height, 420), 64)
        guard abs(height - panel.frame.height) > 0.5 || abs(width - panel.frame.width) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.origin.x += (frame.width - width) / 2
        frame.size = NSSize(width: width, height: height)
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, visible.minX + 12), visible.maxX - width - 12)
            frame.origin.y = min(max(frame.origin.y, visible.minY + 12), visible.maxY - height - 12)
        }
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
            return NSPoint(x: frame.midX - Self.compactWidth / 2,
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
                    .frame(width: 740)
            } else if appState.overlayExpanded {
                expandedSplitOverlay
                    .frame(width: 944, height: 484)
            } else {
                unifiedCompactOverlay
                    .frame(width: 740)
            }
        }
        .preferredColorScheme(colorScheme)
        .animation(.spring(response: 0.32, dampingFraction: 0.86),
                   value: appState.overlayCollapsed)
        .animation(.spring(response: 0.32, dampingFraction: 0.86),
                   value: appState.overlayExpanded)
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

    /// Unified Feishu-style rectangular overlay: live subtitles on top fused
    /// seamlessly with the bottom control toolbar inside one glass container.
    private var unifiedCompactOverlay: some View {
        VStack(spacing: 0) {
            gripStrip
            if settings.showOverlay {
                subtitleScrollList(maxHeight: 220, items: appState.recentSegments)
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

    /// Expanded two-column split overlay modeled after a clean native meeting
    /// workspace: left column has title/controls + live transcript + bottom
    /// waveform & pause/stop pills; right column shows Live Summary / Smart Minutes.
    private var expandedSplitOverlay: some View {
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
                        Text(appState.currentKind.displayName(l))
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

                    if appState.currentKind == .meeting {
                        HStack(spacing: 8) {
                            if appState.insightConfigured {
                                Button {
                                    appState.sessionTranslateEnabled.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: appState.sessionTranslateEnabled
                                              ? "character.bubble.fill" : "character.bubble")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(l.t("session.liveTranslate"))
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(appState.sessionTranslateEnabled ? Theme.accent : .secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        appState.sessionTranslateEnabled ? Theme.accentTint : Theme.subtleFill,
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)

                                if appState.sessionTranslateEnabled {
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

                splitTranscriptScrollList(items: appState.liveSegments)

                VStack(spacing: 12) {
                    LiveResonanceWave(
                        meter: appState.meter,
                        active: appState.isRecording,
                        color: appState.isRecording ? Theme.accent : .secondary
                    )
                    .frame(height: 24)
                    .padding(.horizontal, 20)

                    HStack(spacing: 14) {
                        LiveElapsedText(meter: appState.meter)
                            .font(.callout.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(minWidth: 52, alignment: .leading)

                        Spacer()

                        Button {
                            appState.togglePause()
                        } label: {
                            Image(systemName: appState.isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 62, height: 34)
                                .background(Theme.accentTint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(appState.isPaused ? l.t("session.resume") : l.t("session.pause"))

                        Button {
                            appState.stop()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 54, height: 34)
                                .background(Theme.subtleFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(l.t("session.stopMeeting"))
                    }
                    .padding(.horizontal, 22)
                }
                .padding(.vertical, 14)
                .background(Theme.surface.opacity(0.5))
            }
            .frame(width: 380)
            .frame(maxHeight: .infinity)
            .background(Theme.window)

            Divider()

            // Right column: Live Summary / Smart Minutes
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    WindowDragHandle()
                        .frame(maxWidth: .infinity, maxHeight: 28)
                        .overlay(alignment: .leading) {
                            Text(l.t("detail.tabMinutes"))
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                    if appState.minutesRunning {
                        ProgressView().controlSize(.small)
                    } else if appState.insightConfigured && !appState.segments.isEmpty {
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
                    if appState.liveMinutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
                        .frame(maxWidth: .infinity, minHeight: 340)
                        .padding(24)
                    } else {
                        RichMarkdownView(markdown: appState.liveMinutesMarkdown)
                            .padding(20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.window)
        }
        .background(Theme.window)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 22, y: 10)
        .padding(8)
    }

    private func splitTranscriptScrollList(items: [Segment]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        Text(appState.isPaused ? l.t("overlay.paused") : l.t("overlay.listening"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                    }
                    ForEach(items) { segment in
                        HStack(alignment: .top, spacing: 8) {
                            Text(l.t(segment.track == .system ? "track.systemShort" : "track.micShort"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(
                                    segment.track == .system ? Theme.accent : Theme.memoAccent,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 3) {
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
            .onChange(of: items.last?.text) {
                if let last = items.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func overlayContainerBackground(cornerRadius: CGFloat) -> some View {
        ZStack {
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(max(settings.overlayOpacity * 0.72, 0.45)))
            WindowDragHandle()
        }
    }

    /// Collapsed: living wave, timer, and quick expand/stop.
    private var collapsedCapsule: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(appState.isRecording ? Theme.recordRed : Color.orange)
                .frame(width: 8, height: 8)
            LiveResonanceWave(
                meter: appState.meter,
                active: appState.isRecording,
                color: .white
            )
            .frame(width: 76, height: 22)
            LiveElapsedText(meter: appState.meter)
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

    private func subtitleScrollList(maxHeight: CGFloat, items: [Segment]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        HStack(spacing: 10) {
                            LiveResonanceWave(
                                meter: appState.meter,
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
                    ForEach(items) { segment in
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
                .padding(.vertical, 12)
            }
            .frame(maxHeight: maxHeight)
            .onChange(of: items.last?.text) {
                if let last = items.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func controlBar(embedded: Bool = false) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(appState.isRecording ? Theme.recordRed : Color.orange)
                    .frame(width: 8, height: 8)
                LiveElapsedText(meter: appState.meter)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
            }

            LiveResonanceWave(
                meter: appState.meter,
                active: appState.isRecording,
                color: .white
            )
            .frame(width: 68, height: 20)

            Spacer(minLength: 4)

            barButton(
                systemImage: appState.isPaused ? "play.fill" : "pause.fill",
                help: appState.isPaused ? l.t("session.resume") : l.t("session.pause")
            ) { appState.togglePause() }

            barButton(systemImage: "stop.fill", destructive: true,
                      help: l.t("session.stopMeeting")) {
                appState.stop()
            }

            if !appState.overlayExpanded {
                barButton(
                    systemImage: settings.showOverlay
                        ? "captions.bubble.fill" : "captions.bubble",
                    active: settings.showOverlay,
                    help: l.t("overlay.subtitleToggle")
                ) { settings.showOverlay.toggle() }
            }

            if appState.currentKind == .meeting {
                barButton(
                    systemImage: settings.showTranslation
                        ? "character.bubble.fill" : "character.bubble",
                    active: settings.showTranslation,
                    help: l.t("overlay.translationToggle")
                ) { settings.showTranslation.toggle() }
            }

            barButton(
                systemImage: appState.overlayExpanded
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                active: appState.overlayExpanded,
                help: appState.overlayExpanded
                    ? l.t("overlay.restoreSplit") : l.t("overlay.expandSplit")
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
