import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Floating 2.5D Octopus desktop pet ("Resona Assistant"):
/// - Smoothly draggable anywhere on screen with zero forced edge-snapping
/// - Sticker-style 2.5D illustration with crisp outline, expressive blinking/gazing
///   eyes, squash-and-stretch breathing, and 8 tapered organic tentacles
/// - Single-click opens the quick action menu; double-click toggles recording;
///   drag-and-drop audio/video files onto the octopus to transcribe immediately.
@MainActor
final class OctopusPetController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = OctopusPetController()

    private var panel: NSPanel?
    private weak var appState: AppState?

    @Published var isHovered = false
    @Published var isDragging = false
    @Published var isMenuOpen = false
    @Published var isDropTargeted = false
    @Published var gazeOffset: CGSize = .zero
    @Published var dismissedSproutID: UUID?

    private static let originKey = "octopusPetOriginV2"
    private static let panelWidth: CGFloat = 240
    private static let panelHeight: CGFloat = 310

    func updateVisibility(appState: AppState) {
        self.appState = appState
        let shouldShow = appState.settings.showOctopusPet && appState.settings.hasCompletedOnboarding
        if shouldShow {
            show(appState: appState)
        } else {
            hide()
        }
    }

    func show(appState: AppState) {
        self.appState = appState
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight),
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
            panel.isMovable = false // Handled smoothly by PetMouseCatcherView
            panel.delegate = self

            let hosting = NSHostingView(
                rootView: OctopusPetContainerView(controller: self, settings: appState.settings, updater: appState.updater, setup: appState.setup)
                    .environmentObject(appState)
                    .environmentObject(appState.intelligence)
            )
            hosting.sizingOptions = []
            panel.contentView = hosting
            panel.setFrameOrigin(restoredOrigin())
            self.panel = panel
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        isMenuOpen = false
        if let panel {
            saveOrigin(panel.frame.origin)
        }
        panel?.orderOut(nil)
    }

    func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
        }
    }

    func saveCurrentOrigin() {
        guard let panel else { return }
        saveOrigin(panel.frame.origin)
    }

    private func restoredOrigin() -> NSPoint {
        if let stored = UserDefaults.standard.string(forKey: Self.originKey) {
            let parts = stored.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                return clampOrigin(NSPoint(x: parts[0], y: parts[1]))
            }
        }
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            return NSPoint(
                x: visible.maxX - Self.panelWidth - 16,
                y: visible.minY + 18
            )
        }
        return NSPoint(x: 800, y: 80)
    }

    private func clampOrigin(_ origin: NSPoint) -> NSPoint {
        guard let visible = NSScreen.main?.visibleFrame else { return origin }
        return NSPoint(
            x: min(max(origin.x, visible.minX - 40), visible.maxX - Self.panelWidth + 40),
            y: min(max(origin.y, visible.minY - 10), visible.maxY - Self.panelHeight + 40)
        )
    }

    private func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set("\(origin.x),\(origin.y)", forKey: Self.originKey)
    }
}

/// AppKit mouse-event overlay placed directly over the pet sprite so dragging
/// moves the NSPanel 1:1 with zero gesture-recognizer conflicts, while clean
/// single-clicks open the menu and double-clicks toggle recording.
private struct PetMouseCatcher: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.controller = controller
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.controller = controller
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }

    final class CatcherView: NSView {
        weak var controller: OctopusPetController?
        var onSingleClick: (() -> Void)?
        var onDoubleClick: (() -> Void)?

        private var dragStartMouse: NSPoint = .zero
        private var dragStartOrigin: NSPoint = .zero
        private var didDrag = false
        private var trackingArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            Task { @MainActor [weak controller] in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                    controller?.isHovered = true
                }
            }
        }

        override func mouseExited(with event: NSEvent) {
            Task { @MainActor [weak controller] in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                    controller?.isHovered = false
                    controller?.gazeOffset = .zero
                }
            }
        }

        override func mouseMoved(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            let nx = max(-1, min(1, (pt.x / max(bounds.width, 1) - 0.5) * 2))
            let ny = max(-1, min(1, (0.5 - pt.y / max(bounds.height, 1)) * 2))
            Task { @MainActor [weak controller] in
                controller?.gazeOffset = CGSize(width: nx * 3.0, height: ny * 2.2)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = window.frame.origin
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartMouse.x
            let dy = current.y - dragStartMouse.y
            if !didDrag && hypot(dx, dy) > 3.5 {
                didDrag = true
                Task { @MainActor [weak controller] in
                    controller?.isDragging = true
                }
            }
            if didDrag {
                window.setFrameOrigin(NSPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy))
            }
        }

        override func mouseUp(with event: NSEvent) {
            if didDrag {
                Task { @MainActor [weak controller] in
                    controller?.isDragging = false
                    controller?.saveCurrentOrigin()
                }
                return
            }
            if event.clickCount == 2 {
                onDoubleClick?()
            } else if event.clickCount == 1 {
                onSingleClick?()
            }
        }

        override func rightMouseUp(with event: NSEvent) {
            onSingleClick?()
        }
    }
}

private struct OctopusPetContainerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore

    private var l: L10n { settings.l10n }

    private var shouldPeek: Bool {
        settings.petAutoPeek
            && !controller.isHovered
            && !controller.isDragging
            && !controller.isMenuOpen
            && !controller.isDropTargeted
            && !appState.isActive
            && !appState.isImportingMedia
    }

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            Spacer(minLength: 0)

            if controller.isMenuOpen {
                quickMenu
                    .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
            } else if let latestSprout = intelligence.liveSprouts.first,
                      controller.dismissedSproutID != latestSprout.id {
                sproutBubble(latestSprout)
                    .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }

            ZStack {
                OctopusSpriteView(
                    meter: appState.meter,
                    isRecording: appState.isRecording,
                    isPaused: appState.isPaused,
                    isThinking: appState.isImportingMedia || intelligence.state(for: .minutes).isRunning || intelligence.state(for: .copilot).isRunning,
                    isHovered: controller.isHovered || controller.isDropTargeted,
                    isDragging: controller.isDragging,
                    hasUpdate: updater.availableRelease != nil || !intelligence.liveSprouts.isEmpty,
                    gazeOffset: controller.gazeOffset
                )
                .frame(width: 144, height: 128)
                .scaleEffect(controller.isDragging ? 1.08 : (controller.isHovered ? 1.04 : 1.0))
                .offset(x: shouldPeek ? 46 : 0)
                .opacity(shouldPeek ? 0.88 : 1.0)

                PetMouseCatcher(
                    controller: controller,
                    onSingleClick: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                            controller.isMenuOpen.toggle()
                        }
                    },
                    onDoubleClick: {
                        controller.isMenuOpen = false
                        if appState.isActive {
                            appState.stop()
                        } else if setup.hasMicrophoneDevice {
                            appState.toggleMemo()
                        } else {
                            appState.toggle()
                        }
                    }
                )
                .frame(width: 144, height: 128)
            }
            .onDrop(of: [.fileURL], isTargeted: $controller.isDropTargeted) { providers in
                appState.handleDroppedMediaProviders(providers)
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: controller.isMenuOpen)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: shouldPeek)
    }

    private func sproutBubble(_ item: LiveSproutItem) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: item.isCopilotAnswer ? "sparkles" : "leaf.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(item.isCopilotAnswer ? Theme.accent : .green)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.answer)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Button {
                controller.dismissedSproutID = item.id
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 210, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.accentBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .onTapGesture {
            controller.dismissedSproutID = item.id
            controller.openMainWindow()
            appState.returnToLiveSession()
        }
    }

    private var quickMenu: some View {
        VStack(spacing: 5) {
            if appState.isActive {
                HStack(spacing: 8) {
                    Circle()
                        .fill(appState.isRecording ? Theme.recordRed : Color.orange)
                        .frame(width: 7, height: 7)
                    LiveElapsedText(meter: appState.meter)
                        .font(.caption.monospacedDigit().weight(.semibold))
                    Spacer()
                    Button {
                        appState.togglePause()
                    } label: {
                        Image(systemName: appState.isPaused ? "play.fill" : "pause.fill")
                            .font(.caption.weight(.semibold))
                            .frame(width: 24, height: 24)
                            .background(Theme.accentTint, in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        appState.stop()
                        controller.isMenuOpen = false
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.recordRed)
                            .frame(width: 24, height: 24)
                            .background(Theme.recordRed.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                if setup.hasMicrophoneDevice && intelligence.isConfigured {
                    petMenuRow(
                        title: appState.isWhisperListening ? l.t("copilot.listening") : l.t("copilot.whisper"),
                        icon: appState.isWhisperListening ? "waveform.circle.fill" : "sparkles",
                        color: appState.isWhisperListening ? Theme.memoAccent : Theme.accent
                    ) {
                        appState.toggleWhisperCopilot()
                    }
                }
            } else {
                petMenuRow(
                    title: l.t("session.startMeeting"),
                    icon: "mic.fill",
                    color: Theme.accent,
                    disabled: appState.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    appState.toggle()
                }
                petMenuRow(
                    title: l.t("session.startMemo"),
                    icon: "waveform.badge.mic",
                    color: Theme.memoAccent,
                    disabled: !setup.hasMicrophoneDevice || appState.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    appState.toggleMemo()
                }
                petMenuRow(
                    title: l.t("import.button"),
                    icon: "square.and.arrow.down",
                    color: Theme.accentSecondary,
                    disabled: !setup.engineReady || appState.isImportingMedia || appState.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    controller.openMainWindow()
                    appState.chooseAndImportMedia()
                }
            }

            Divider().opacity(0.5)

            petMenuRow(
                title: l.t("pet.openMain"),
                icon: "macwindow",
                color: .secondary
            ) {
                controller.isMenuOpen = false
                controller.openMainWindow()
            }
        }
        .padding(8)
        .frame(width: 196)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
    }

    private func petMenuRow(
        title: String,
        icon: String,
        color: Color,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 22, height: 22)
                    .background(color.opacity(0.12), in: Circle())
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

/// 2.5D sticker-style illustrated Octopus (KuroCat-inspired crisp dark ink
/// outline + white die-cut sticker border, plump 3D-shaded dome, expressive
/// boba eyes that follow the cursor, rosy cheeks, tiny desk mic prop, and 8
/// organic tapered tentacles that dance with live audio levels).
private struct OctopusSpriteView: View {
    @ObservedObject var meter: LiveMeterState
    let isRecording: Bool
    let isPaused: Bool
    let isThinking: Bool
    let isHovered: Bool
    let isDragging: Bool
    let hasUpdate: Bool
    let gazeOffset: CGSize

    var body: some View {
        let interval = (isRecording || isThinking || isHovered || isDragging)
            ? (1.0 / 24.0) : (1.0 / 12.0)
        TimelineView(.animation(minimumInterval: interval)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let level = isRecording ? max(meter.systemLevel, meter.micLevel) : 0
            Canvas { ctx, size in
                let cx = size.width / 2
                let squash = isDragging ? 0.94 : (1.0 + sin(t * (isRecording ? 4.0 : 2.2)) * 0.03)
                let stretch = 2.0 - squash
                let bob = sin(t * (isRecording ? 3.4 : 2.0)) * (isDragging ? 1.0 : 2.4)
                let center = CGPoint(x: cx, y: size.height * 0.46 + bob)
                let bodyW: CGFloat = 68 * stretch
                let bodyH: CGFloat = 60 * squash

                let inkColor = Color(red: 0.14, green: 0.12, blue: 0.24)
                let bodyTop = isRecording
                    ? Color(red: 0.56, green: 0.44, blue: 1.0)
                    : Color(red: 0.44, green: 0.40, blue: 0.98)
                let bodyBottom = isRecording
                    ? Color(red: 0.72, green: 0.36, blue: 0.98)
                    : Color(red: 0.62, green: 0.36, blue: 0.96)

                // Ground contact shadow
                let shadowRect = CGRect(x: cx - 36, y: size.height * 0.80, width: 72, height: 12)
                ctx.fill(
                    Path(ellipseIn: shadowRect),
                    with: .radialGradient(
                        Gradient(colors: [.black.opacity(isDragging ? 0.12 : 0.24), .clear]),
                        center: CGPoint(x: shadowRect.midX, y: shadowRect.midY),
                        startRadius: 4,
                        endRadius: 38
                    )
                )

                // Helper to build tapered organic tentacle path
                func tentaclePath(index: Int) -> Path {
                    let angles: [Double] = [-0.95, -0.68, -0.40, -0.14, 0.14, 0.40, 0.68, 0.95]
                    let a = angles[index]
                    let rootX = center.x + CGFloat(a) * bodyW * 0.42
                    let rootY = center.y + bodyH * 0.32
                    let freq = isRecording ? 4.8 : (isThinking ? 3.8 : 2.3)
                    let amp = isRecording
                        ? (4.5 + CGFloat(level) * 8.5)
                        : (isDragging ? 6.0 : (isHovered ? 4.0 : 2.4))
                    let phase = Double(index) * 0.8
                    let sway = sin(t * freq + phase) * amp
                    let curl = cos(t * freq * 0.8 + phase) * amp * 0.7

                    let tipX = rootX + CGFloat(a) * 24 + sway
                    let tipY = rootY + (index == 0 || index == 7 ? 20 : 26) + abs(CGFloat(a)) * -4 + curl * 0.4

                    var p = Path()
                    p.move(to: CGPoint(x: rootX - 5.5, y: rootY))
                    p.addCurve(
                        to: CGPoint(x: tipX, y: tipY),
                        control1: CGPoint(x: rootX - 5 + CGFloat(a) * 10 + sway * 0.4, y: rootY + 12),
                        control2: CGPoint(x: tipX - 3.5, y: tipY - 4)
                    )
                    p.addArc(
                        center: CGPoint(x: tipX, y: tipY),
                        radius: 3.4,
                        startAngle: .degrees(180),
                        endAngle: .degrees(0),
                        clockwise: true
                    )
                    p.addCurve(
                        to: CGPoint(x: rootX + 5.5, y: rootY),
                        control1: CGPoint(x: tipX + 3.5, y: tipY - 4),
                        control2: CGPoint(x: rootX + 5 + CGFloat(a) * 10 + sway * 0.4, y: rootY + 12)
                    )
                    p.closeSubpath()
                    return p
                }

                let headRect = CGRect(
                    x: center.x - bodyW / 2,
                    y: center.y - bodyH / 2,
                    width: bodyW,
                    height: bodyH
                )
                let headPath = Path(roundedRect: headRect, cornerRadius: bodyH * 0.46)

                // White sticker die-cut outer outline
                for i in 0..<8 {
                    ctx.stroke(tentaclePath(index: i), with: .color(.white.opacity(0.95)),
                               style: StrokeStyle(lineWidth: 6.5, lineJoin: .round))
                }
                ctx.stroke(headPath, with: .color(.white.opacity(0.95)),
                           style: StrokeStyle(lineWidth: 6.5, lineJoin: .round))

                // Crisp dark ink outline + colored fill for tentacles
                for i in 0..<8 {
                    let tp = tentaclePath(index: i)
                    ctx.stroke(tp, with: .color(inkColor),
                               style: StrokeStyle(lineWidth: 3.2, lineJoin: .round))
                    ctx.fill(
                        tp,
                        with: .linearGradient(
                            Gradient(colors: [bodyTop, bodyBottom]),
                            startPoint: CGPoint(x: center.x, y: center.y),
                            endPoint: CGPoint(x: center.x, y: center.y + 52)
                        )
                    )
                }

                // Crisp ink outline + volumetric gradient fill for head
                ctx.stroke(headPath, with: .color(inkColor),
                           style: StrokeStyle(lineWidth: 3.4, lineJoin: .round))
                ctx.fill(
                    headPath,
                    with: .linearGradient(
                        Gradient(colors: [bodyTop, bodyBottom]),
                        startPoint: CGPoint(x: headRect.minX, y: headRect.minY),
                        endPoint: CGPoint(x: headRect.maxX, y: headRect.maxY)
                    )
                )

                // Soft underbelly glow
                let bellyRect = CGRect(
                    x: center.x - bodyW * 0.34,
                    y: center.y + bodyH * 0.08,
                    width: bodyW * 0.68,
                    height: bodyH * 0.34
                )
                ctx.fill(Path(ellipseIn: bellyRect), with: .color(.white.opacity(0.14)))

                // Forehead gloss
                let glossRect = CGRect(
                    x: center.x - bodyW * 0.28,
                    y: center.y - bodyH * 0.38,
                    width: bodyW * 0.32,
                    height: bodyH * 0.16
                )
                ctx.fill(Path(ellipseIn: glossRect), with: .color(.white.opacity(0.32)))

                // Expressive boba eyes with cursor tracking + periodic blink
                let blinkCycle = t.truncatingRemainder(dividingBy: 3.8)
                let isBlinking = blinkCycle > 3.64
                let eyeY = center.y + 1.0
                for sign in [-1.0, 1.0] {
                    let ex = center.x + CGFloat(sign) * 14.0 + gazeOffset.width * 0.5
                    let ey = eyeY + gazeOffset.height * 0.5
                    if isBlinking {
                        var lid = Path()
                        lid.move(to: CGPoint(x: ex - 5.5, y: ey))
                        lid.addQuadCurve(
                            to: CGPoint(x: ex + 5.5, y: ey),
                            control: CGPoint(x: ex, y: ey + 4.5)
                        )
                        ctx.stroke(lid, with: .color(inkColor), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    } else {
                        let ew: CGFloat = isHovered || isRecording ? 11.5 : 10.5
                        let eh: CGFloat = isHovered || isRecording ? 12.5 : 11.2
                        let eyeRect = CGRect(x: ex - ew / 2, y: ey - eh / 2, width: ew, height: eh)
                        ctx.fill(Path(ellipseIn: eyeRect), with: .color(inkColor))
                        // Big sparkling boba catchlight
                        let bigGlint = CGRect(
                            x: ex - 2.6 + gazeOffset.width * 0.35,
                            y: ey - 3.4 + gazeOffset.height * 0.35,
                            width: 4.2,
                            height: 4.2
                        )
                        ctx.fill(Path(ellipseIn: bigGlint), with: .color(.white))
                        let smallGlint = CGRect(x: ex + 1.6, y: ey + 1.4, width: 2.0, height: 2.0)
                        ctx.fill(Path(ellipseIn: smallGlint), with: .color(.white.opacity(0.85)))
                    }

                    // Rosy cheeks
                    let cheekRect = CGRect(x: ex + CGFloat(sign) * 6.5 - 5, y: ey + 7.5, width: 10, height: 5.5)
                    ctx.fill(Path(ellipseIn: cheekRect), with: .color(Color(red: 1.0, green: 0.45, blue: 0.62).opacity(0.55)))
                }

                // Cute cat-like "w" / smile mouth
                var mouth = Path()
                mouth.move(to: CGPoint(x: center.x - 4.5 + gazeOffset.width * 0.3, y: eyeY + 8.5))
                mouth.addQuadCurve(
                    to: CGPoint(x: center.x + gazeOffset.width * 0.3, y: eyeY + 10.2),
                    control: CGPoint(x: center.x - 2.2 + gazeOffset.width * 0.3, y: eyeY + 12.2)
                )
                mouth.addQuadCurve(
                    to: CGPoint(x: center.x + 4.5 + gazeOffset.width * 0.3, y: eyeY + 8.5),
                    control: CGPoint(x: center.x + 2.2 + gazeOffset.width * 0.3, y: eyeY + 12.2)
                )
                ctx.stroke(mouth, with: .color(inkColor), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

                // Tiny desk microphone badge on the right when recording
                if isRecording {
                    let badgeCenter = CGPoint(x: center.x + bodyW * 0.42, y: center.y - bodyH * 0.36)
                    let badgeRect = CGRect(x: badgeCenter.x - 9, y: badgeCenter.y - 9, width: 18, height: 18)
                    ctx.fill(Path(ellipseIn: badgeRect), with: .color(Theme.recordRed))
                    ctx.stroke(Path(ellipseIn: badgeRect), with: .color(.white), lineWidth: 2.2)
                } else if hasUpdate {
                    let badgeCenter = CGPoint(x: center.x + bodyW * 0.42, y: center.y - bodyH * 0.36)
                    let badgeRect = CGRect(x: badgeCenter.x - 7, y: badgeCenter.y - 7, width: 14, height: 14)
                    ctx.fill(Path(ellipseIn: badgeRect), with: .color(.green))
                    ctx.stroke(Path(ellipseIn: badgeRect), with: .color(.white), lineWidth: 2.0)
                }
            }
        }
    }
}
