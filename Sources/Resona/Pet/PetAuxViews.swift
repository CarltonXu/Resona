import AppKit
import Combine
import QuartzCore
import SwiftUI

/// What the auxiliary panel shows, in priority order. The
/// quick menu and confirm-stop are native NSMenus now.
enum PetAuxKind: Equatable {
    case none, chipPreview, chipNotice, chipWatching, bubble
    case replyBubble, voiceBubble
}

/// Aux hosting view: the transparent shadow ring around the
/// card must not swallow clicks meant for the window beneath.
final class PetAuxHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let inset = CGFloat(PetAuxGeometry.shadowMargin)
        let card = bounds.insetBy(dx: inset, dy: inset)
        guard card.contains(local) else { return nil }
        return super.hitTest(point)
    }
}

/// AppKit mouse surface over the sprite: drags move the panel 1:1 (with
/// velocity tracking for throws), a clean click pokes, double-click
/// goes through PetDoubleClickPolicy, and right-click (or
/// Control-click, via menu(for:)) opens the native NSMenu. The menu
/// is deliberately *not* on left click: a modal menu on the first
/// click would swallow the second click of the double-click
/// start/confirm gesture. Hit-testing rejects transparent sprite
/// corners so they never swallow clicks.
private struct PetMouseCatcher: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.controller = controller
        controller.catcherView = view
        view.onDoubleClick = onDoubleClick
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CatcherView,
                      context: Context) -> CGSize? {
        CGSize(width: OctopusPetController.spriteWidth,
               height: OctopusPetController.spriteHeight)
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.controller = controller
        controller.catcherView = nsView
        nsView.onDoubleClick = onDoubleClick
    }

    final class CatcherView: NSView {
        weak var controller: OctopusPetController?
        var onDoubleClick: (() -> Void)?

        /// Native context menu: AppKit pops it for right-click
        /// and Control-click, placed fully on-screen at any
        /// screen edge, in the system appearance.
        override func menu(for event: NSEvent) -> NSMenu? {
            controller?.makePetMenu()
        }

        private var dragStartMouse: NSPoint = .zero
        private var dragStartOrigin: NSPoint = .zero
        private var didDrag = false
        /// Long-press (click-voice): arms visually at 0.12 s and fires
        /// at 0.45 s with no drag; the release click is suppressed.
        private var armWork: DispatchWorkItem?
        private var longPressWork: DispatchWorkItem?
        private var didLongPress = false
        private var samples: [(time: TimeInterval, point: NSPoint)] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            var nx = Double(local.x / max(bounds.width, 1))
            var ny = 1 - Double(local.y / max(bounds.height, 1))
            if controller?.petChatSeated == true {
                let scale = PetDesktopChatPlacement.seatScale
                nx = (nx - 0.5) / scale + 0.5
                ny = (ny - 0.5) / scale + 0.5
            }
            return PetHitTest.isOnBody(normalizedX: nx, normalizedY: ny)
                ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = window.frame.origin
            didDrag = false
            didLongPress = false
            samples = [(event.timestamp, dragStartMouse)]
            armWork?.cancel()
            longPressWork?.cancel()
            let arm = DispatchWorkItem { [weak self] in
                guard let self, !self.didDrag else { return }
                Task { @MainActor [weak controller] in
                    controller?.setLongPressArming(true)
                }
            }
            armWork = arm
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: arm)

            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.didDrag else { return }
                self.didLongPress = true
                Task { @MainActor [weak controller] in
                    controller?.longPressPet()
                }
            }
            longPressWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.45, execute: work)
        }

        override func mouseDragged(with event: NSEvent) {
            guard window != nil else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartMouse.x
            let dy = current.y - dragStartMouse.y
            if !didDrag && hypot(dx, dy) > 3.5 {
                didDrag = true
                armWork?.cancel()
                longPressWork?.cancel()
                Task { @MainActor [weak controller] in
                    controller?.setLongPressArming(false)
                    controller?.beginDrag()
                }
            }
            if didDrag {
                let target = NSPoint(x: dragStartOrigin.x + dx,
                                     y: dragStartOrigin.y + dy)
                samples.append((event.timestamp, current))
                samples.removeAll { event.timestamp - $0.time > 0.14 }
                let velocity = currentVelocity()
                Task { @MainActor [weak controller] in
                    controller?.dragUpdated(origin: target, velocity: velocity)
                }
            }
        }

        override func mouseUp(with event: NSEvent) {
            armWork?.cancel()
            longPressWork?.cancel()
            Task { @MainActor [weak controller] in
                controller?.setLongPressArming(false)
            }
            if didLongPress {
                didLongPress = false
                return
            }
            if didDrag {
                samples.append((event.timestamp, NSEvent.mouseLocation))
                let velocity = currentVelocity()
                Task { @MainActor [weak controller] in
                    controller?.dragMoved(velocity: velocity)
                    controller?.endDrag()
                }
                return
            }
            if event.clickCount == 2 {
                onDoubleClick?()
            } else if event.clickCount == 1 {
                Task { @MainActor [weak controller] in
                    controller?.pressPet()
                }
            }
        }

        private func currentVelocity() -> PetPoint {
            guard let first = samples.first, let last = samples.last,
                  last.time > first.time else { return .zero }
            let dt = last.time - first.time
            return PetPoint(x: (last.point.x - first.point.x) / dt,
                            y: (last.point.y - first.point.y) / dt)
        }
    }
}

/// Pet panel content: the sprite and its mouse catcher only.
/// Fixed 240x168, sprite centred — menu/bubble/chip render in
/// the auxiliary panel so this panel never carries a
/// transparent slab above the body.
struct OctopusPetContainerView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore
    @ObservedObject var perception: PerceptionStore

    private var shouldPeek: Bool { controller.peekActive && !controller.petChatSeated }
    private var seatScale: CGFloat {
        controller.petChatSeated ? CGFloat(PetDesktopChatPlacement.seatScale) : 1.0
    }

    var body: some View {
        ZStack {
            ZStack {
                OctopusSpriteView(
                    meter: session.meter,
                    motion: controller.motion,
                    isRecording: session.isRecording,
                    isPaused: session.isPaused,
                    isThinking: session.isImportingMedia || intelligence.state(for: .minutes).isRunning || intelligence.state(for: .copilot).isRunning || intelligence.state(for: .petChat).isRunning,
                    isWhispering: session.isWhisperListening,
                    hasSprout: !intelligence.liveSprouts.isEmpty || intelligence.replySuggestion != nil,
                    isHovered: controller.isHovered,
                    isDropTargeted: controller.isDropTargeted,
                    hasUpdate: updater.availableRelease != nil,
                    isWatching: perception.isAttached,
                    isChatSeated: controller.petChatSeated,
                    attachedEdge: perception.attachedEdge,
                    controller: controller,
                    perception: perception,
                    outfit: controller.resolvedOutfit(for: settings),
                    charGrabSeq: perception.charGrabSeq,
                    charGrabSample: perception.charGrabSample,
                    activityLively: PetActivityLevel.from(
                        rawValue: settings.petActivityLevel) == .lively
                )
                .frame(width: OctopusPetController.spriteWidth,
                       height: OctopusPetController.spriteHeight)

                PetMouseCatcher(
                    controller: controller,
                    onDoubleClick: {
                        // PetDoubleClickPolicy: idle starts; active asks
                        // first (no more accidental stops); finalizing
                        // ignores.
                        switch PetDoubleClickPolicy.decide(
                            isActive: session.isActive,
                            isFinalizing: session.isFinalizing) {
                        case .startRecording:
                            if setup.hasMicrophoneDevice {
                                session.toggleMemo()
                            } else {
                                session.toggle()
                            }
                        case .confirmStop:
                            controller.requestConfirmStop()
                            controller.showConfirmStopMenu()
                        case .ignore:
                            break
                        }
                    }
                )
                .frame(width: OctopusPetController.spriteWidth,
                       height: OctopusPetController.spriteHeight)
            }
            .scaleEffect(seatScale, anchor: .center)
            .offset(x: shouldPeek
                    ? CGFloat(PetPanelGeometry.peekOffset) : 0)
            .opacity(shouldPeek ? 0.88 : 1.0)
            .animation(.spring(response: 0.34, dampingFraction: 0.78),
                       value: controller.petChatSeated)

            if !controller.petChatSeated {
                PetStatusMicroPill(controller: controller, session: session, settings: settings)
                    .offset(x: shouldPeek ? CGFloat(PetPanelGeometry.peekOffset) : 0)
            }
        }
        .frame(width: OctopusPetController.panelWidth,
               height: OctopusPetController.panelHeight)
        .onDrop(of: [.fileURL], isTargeted: $controller.isDropTargeted) { providers in
            controller.reactToDrop()
            return session.handleDroppedMediaProviders(providers)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8),
                   value: shouldPeek)
    }
}

/// Auxiliary panel content: sprout bubble / attach chip (the
/// quick menu and confirm-stop are native NSMenus). Fixed
/// sizes from PetAuxContentSize, so the fixed-size panel the
/// controller places always contains the whole card.
struct PetAuxContainerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var voice: PetVoiceStore

    private var l: L10n { settings.l10n }
    private var cardWidth: CGFloat {
        CGFloat(PetAuxContentSize.cardWidth)
    }

    /// Watching chip carries the last-update time once content
    /// has been seen, so a quiet screen reads as "updated
    /// 14:32", not as a stuck promise.
    private static let seenTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var watchingChipText: String {
        guard let attached = perception.attached else { return "" }
        if perception.watchingPaused {
            return l.tf("attach.pausedWatching",
                        attached.sourceLabel)
        }
        if !perception.canWatchScreenContent {
            return l.tf("attach.watchingNoPermission",
                        attached.sourceLabel)
        }
        if let at = perception.latestScreenTextAt {
            return l.tf("attach.statusSeen", attached.sourceLabel,
                        Self.seenTimeFormatter.string(from: at))
        }
        return l.tf("attach.watching", attached.sourceLabel)
    }

    var body: some View {
        Group {
            if controller.auxScrollable {
                ScrollView(.vertical, showsIndicators: true) { card }
            } else {
                card
            }
        }
        .frame(width: controller.auxSize.width,
               height: controller.auxSize.height)
    }

    @ViewBuilder
    private var card: some View {
        switch controller.auxKind {
        case .chipPreview:
            attachChip(icon: "pin.fill",
                       text: perception.previewLabel ?? "")
        case .chipNotice:
            attachChip(
                icon: perception.isAttached ? "eye.fill" : "info.circle",
                text: perception.notice ?? "")
        case .chipWatching:
            let needsAuth = !perception.screenCaptureAuthorized
                || !perception.accessibilityTrusted
            attachChip(
                icon: perception.watchingPaused
                    || !perception.canWatchScreenContent
                    ? "eye.slash.fill" : "eye.fill",
                text: watchingChipText,
                actionTitle: needsAuth ? l.t("attach.authorizeNow") : nil,
                onAction: needsAuth ? { perception.requestMissingPermission() } : nil)
        case .bubble:
            if let latest = intelligence.liveSprouts.first {
                sproutBubble(latest)
            }
        case .replyBubble:
            if let suggestion = intelligence.replySuggestion {
                replyBubble(suggestion)
            }
        case .voiceBubble:
            PetVoiceBubbleView(voice: voice, settings: settings)
        case .none:
            Color.clear
        }
    }

    private func attachChip(
        icon: String,
        text: String,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(Theme.TypeScale.microBadgeBold)
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(Theme.accent, in: Circle())
            Text(text)
                .font(Theme.TypeScale.metaCaptionMedium)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.mini)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(width: cardWidth, height: 44)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
    }

    /// Reply-sprout bubble: "要我帮你拟回复吗？可以这样回：…"
    /// Copy-only by design — no fill, no send, ever. Dismiss
    /// snoozes (ReplySproutPolicy); alternatives copy on tap.
    private func replyBubble(
        _ suggestion: ReplySuggestion) -> some View {
        let expanded = controller.replyBubbleExpanded
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble.fill")
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(Theme.accent)
                Text(l.t("reply.bubbleTitle"))
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    controller.replyBubbleExpanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(Theme.TypeScale.microBadgeBold)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(l.t(expanded ? "seen.collapse" : "seen.expand"))
                Button {
                    controller.dismissedSproutID = suggestion.id
                    intelligence.dismissReplySuggestion()
                } label: {
                    Image(systemName: "xmark")
                        .font(Theme.TypeScale.microBadgeBold)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(l.t("reply.dismissHint"))
            }
            if expanded {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        RichMarkdownView(
                            markdown: suggestion.reply,
                            style: .compact()
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(suggestion.alternatives, id: \.self) { alt in
                            Button {
                                intelligence.copyReplySuggestion(alt)
                            } label: {
                                HStack(alignment: .top, spacing: 4) {
                                    Image(systemName:
                                        intelligence.replyCopiedText == alt
                                            ? "checkmark" : "doc.on.doc")
                                        .font(Theme.TypeScale.microBadgeBold)
                                        .padding(.top, 2)
                                    RichMarkdownView.inlineText(alt)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                RichMarkdownView.inlineText(suggestion.reply)
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(suggestion.alternatives, id: \.self) { alt in
                    Button {
                        intelligence.copyReplySuggestion(alt)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName:
                                intelligence.replyCopiedText == alt
                                    ? "checkmark" : "doc.on.doc")
                                .font(Theme.TypeScale.microBadgeBold)
                            RichMarkdownView.inlineText(alt).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                Button {
                    intelligence.copyReplySuggestion(suggestion.reply)
                } label: {
                    Label(
                        intelligence.replyCopiedText
                            == suggestion.reply
                            ? l.t("reply.copied")
                            : l.t("reply.copy"),
                        systemImage:
                            intelligence.replyCopiedText
                                == suggestion.reply
                                ? "checkmark" : "doc.on.doc")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                if perception.isAttached {
                    Button {
                        Task {
                            _ = await appState
                                .fillReplyIntoAttachedWindow(suggestion.reply)
                        }
                    } label: {
                        Label(
                            intelligence.replyFilledText == suggestion.reply
                                ? l.t("reply.filled")
                                : l.t("reply.fillInput"),
                            systemImage: intelligence.replyFilledText == suggestion.reply
                                ? "checkmark" : "square.and.pencil")
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
                Spacer(minLength: 0)
            }
            Text(l.t(perception.isAttached
                     ? "reply.draftOnlyShort"
                     : "reply.copyOnlyShort"))
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: cardWidth, height: expanded ? 290 : 182, alignment: .topLeading)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Theme.accentBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
    }

    private func sproutBubble(_ item: LiveSproutItem) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: item.isCopilotAnswer ? "sparkles" : "leaf.fill")
                .font(Theme.TypeScale.metaCaptionSemibold)
                .foregroundStyle(item.isCopilotAnswer ? Theme.accent : .green)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                RichMarkdownView(
                    markdown: item.answer,
                    style: .compact(
                        primaryText: .secondary,
                        secondaryText: .secondary,
                        accent: item.isCopilotAnswer ? Theme.accent : .green
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: 44, alignment: .topLeading)
                .clipped()
            }
            Spacer(minLength: 0)
            Button {
                controller.dismissedSproutID = item.id
            } label: {
                Image(systemName: "xmark")
                    .font(Theme.TypeScale.microBadgeBold)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: cardWidth, height: 84, alignment: .topLeading)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Theme.accentBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
        .onTapGesture {
            controller.dismissedSproutID = item.id
            controller.openMainWindow()
            session.returnToLiveSession()
        }
    }
}

/// Compact non-interactive status pill at the pet's feet showing
/// long-press voice arming or live elapsed recording time / mic error.
private struct PetStatusMicroPill: View {
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var session: SessionStore
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack {
            Spacer()
            if controller.isLongPressArming {
                HStack(spacing: 4) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 8, weight: .bold))
                    Text(settings.l10n.t("pet.holdVoiceArming"))
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accent.opacity(0.92), in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                .padding(.bottom, 4)
            } else if session.isActive {
                HStack(spacing: 4) {
                    if session.micTrackInterrupted {
                        Image(systemName: "mic.slash.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.orange)
                    } else {
                        Circle()
                            .fill(session.isRecording ? Theme.recordRed : Color.orange)
                            .frame(width: 5, height: 5)
                    }
                    LiveElapsedText(meter: session.meter)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(.regularMaterial, in: Capsule())
                .overlay(
                    Capsule().stroke(
                        session.micTrackInterrupted ? Color.orange.opacity(0.55) : Theme.hairline,
                        lineWidth: 0.8
                    )
                )
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .padding(.bottom, 4)
            }
        }
        .frame(width: OctopusPetController.panelWidth, height: OctopusPetController.panelHeight)
        .allowsHitTesting(false)
    }
}
