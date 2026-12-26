import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: - Pet chat panel ("问问它" — Tako PanelPlace + Windows.placeSide + MakeRoom)

    func toggleChat(appState: AppState) {
        if chatOpen {
            closeChat()
        } else {
            openChat(appState: appState)
        }
    }

    func openChat(appState: AppState) {
        if chatPanel == nil { makeChatPanel(appState: appState) }
        guard let chatPanel, let panel else { return }

        let contextKey = appState.perception.attached?.sourceLabel ?? ""
        appState.intelligence.syncPetChatContext(contextKey)

        chatOpen = true
        appState.intelligence.petChatOpen = true
        standingPlatform = nil
        crawlTargetX = nil
        machine.landed()
        motion.behaviour = machine.state

        if appState.perception.isAttached {
            petChatSeated = true
            configureChatPanelMask(chatPanel, attached: true)
            applyMakeRoomForAttached(appState: appState)
            applyPanelLevels(appState: appState)
            positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
            if let winID = appState.perception.attachedWindowIDValue {
                chatPanel.order(.above, relativeTo: Int(winID))
            }
            chatPanel.makeKeyAndOrderFront(nil)
            ensurePetAboveChatPanel()
            stackCheckForced = true
        } else {
            makeRoom.moveBack()
            petChatSeated = true
            configureChatPanelMask(chatPanel, attached: false)
            let visibleScreens = NSScreen.screens.map { $0.visibleFrame.petRect }
            let cardRect = PetDesktopChatPlacement.desktopFrame(
                nearPetPanelOrigin: panel.frame.petRect.origin,
                size: desktopChatSize,
                rememberedOrigin: desktopChatOrigin,
                screens: visibleScreens
            )
            let panelRect = NSRect(
                x: cardRect.origin.x,
                y: cardRect.origin.y,
                width: cardRect.size.width,
                height: cardRect.size.height
            )
            isProgrammaticChatMove = true
            chatPanel.setFrame(panelRect, display: true)
            isProgrammaticChatMove = false
            desktopChatOrigin = cardRect.origin
            desktopChatSize = cardRect.size

            applyPanelLevels(appState: appState)
            chatPanel.makeKeyAndOrderFront(nil)
            chatPanel.orderFrontRegardless()
            ensurePetAboveChatPanel()
        }

        // Smooth glide into the top-left header seat (`k ~ 300`, Tako `PanelPlace.seat`).
        let seat = seatOriginForChatPanel(chatPanel)
        latchFrom = panel.frame.origin
        latchTo = seat
        latchStart = Date()
        physics.position = PetPoint(x: seat.x, y: seat.y)
        physics.velocity = .zero
        physics.isResting = true
        motion.pokeCount += 1

        chatCardRevealed = false
        withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
            chatCardRevealed = true
        }

        focusChatInput()
        ensureTickRate()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.chatOpen, let chatPanel = self.chatPanel else { return }
            chatPanel.makeKeyAndOrderFront(nil)
            self.ensurePetAboveChatPanel()
            self.focusChatInput()
        }
    }

    func closeChat() {
        guard chatOpen else { return }
        if let chatPanel, appState?.perception.isAttached != true {
            saveDesktopChatGeometry(chatPanel)
        }
        let wasSeated = petChatSeated
        chatOpen = false
        petChatSeated = false
        chatUserOffset = nil
        appState?.intelligence.petChatOpen = false
        withAnimation(.easeIn(duration: 0.16)) {
            chatCardRevealed = false
        }
        motion.pokeCount += 1
        makeRoom.moveBack()

        if let appState {
            let action = appState.perception.refreshAttachedGeometryNow(
                spriteSize: PetSize(width: Double(Self.spriteWidth), height: Double(Self.spriteHeight)),
                screens: petScreens()
            )
            if wasSeated, appState.perception.isAttached,
               case .follow(let spriteOrigin) = action,
               let petPanel = panel {
                let edgeOrigin = panelOrigin(forSpriteOrigin: spriteOrigin)
                latchFrom = petPanel.frame.origin
                latchTo = edgeOrigin
                latchStart = Date()
                physics.position = PetPoint(x: edgeOrigin.x, y: edgeOrigin.y)
            }
            applyPanelLevels(appState: appState)
            stackCheckForced = true
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.chatOpen else { return }
            self.chatPanel?.orderOut(nil)
        }
    }

    func ensurePetAboveChatPanel() {
        guard chatOpen, let chatPanel, chatPanel.isVisible else { return }
        if appState?.perception.isAttached == true {
            if borderPanel?.isVisible == true {
                borderPanel?.order(.above, relativeTo: chatPanel.windowNumber)
            }
            if petChatSeated, !isDragging, let petPanel = panel {
                let under = borderPanel?.isVisible == true
                    ? borderPanel!.windowNumber
                    : chatPanel.windowNumber
                petPanel.order(.above, relativeTo: under)
            }
        } else if petChatSeated, !isDragging, let petPanel = panel {
            petPanel.order(.above, relativeTo: chatPanel.windowNumber)
        }
    }

    func resetChatOffset() {
        chatUserOffset = nil
        if let panel {
            positionChatPanel(panel: panel)
        }
    }

    func recallPetToChatSeat() {
        guard chatOpen, let appState, let chatPanel, let panel else { return }
        petChatSeated = true
        standingPlatform = nil
        crawlTargetX = nil
        machine.landed()
        motion.behaviour = machine.state
        applyPanelLevels(appState: appState)
        let seat = seatOriginForChatPanel(chatPanel)
        latchFrom = panel.frame.origin
        latchTo = seat
        latchStart = Date()
        physics.position = PetPoint(x: seat.x, y: seat.y)
        ensurePetAboveChatPanel()
        ensureTickRate()
    }

    func focusChatInput() {
        chatFocusSeq += 1
    }

    /// Drag handler invoked by the header drag view: moves desktop chat AND
    /// the seated octopus synchronously inside one runloop turn, or adjusts attached offset.
    func dragChatBy(dx: Double, dy: Double) {
        guard let chatPanel, chatOpen else { return }
        let rawOrigin = NSPoint(
            x: chatPanel.frame.origin.x + dx,
            y: chatPanel.frame.origin.y + dy
        )
        let cardRect = PetRect(
            origin: PetPoint(x: Double(rawOrigin.x), y: Double(rawOrigin.y)),
            size: PetSize(width: Double(chatPanel.frame.width), height: Double(chatPanel.frame.height))
        )
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        let clampedCard = PresentationGeometry.clamp(
            frame: cardRect, into: screens, margin: PetDesktopChatPlacement.screenMargin
        )
        let clampedOrigin = NSPoint(x: clampedCard.origin.x, y: clampedCard.origin.y)

        isProgrammaticChatMove = true
        chatPanel.setFrameOrigin(clampedOrigin)
        isProgrammaticChatMove = false

        if appState?.perception.isAttached == true {
            if let base = attachedSideCardFrame() {
                chatUserOffset = CGSize(
                    width: clampedCard.origin.x - base.origin.x,
                    height: clampedCard.origin.y - base.origin.y
                )
            }
        } else {
            saveDesktopChatGeometry(chatPanel)
        }
        if petChatSeated, let petPanel = panel, !isDragging {
            latchFrom = nil; latchTo = nil; latchStart = nil
            let seat = seatOriginForChatPanel(chatPanel)
            petPanel.setFrameOrigin(seat)
            physics.position = PetPoint(x: seat.x, y: seat.y)
            ensurePetAboveChatPanel()
        }
    }

    /// Dragging the right edge grip in attached mode updates preferred drawer width
    /// and lets MakeRoom share space dynamically (`SidePanel.swift` / `MakeRoom.swift`).
    func dragAttachedChatWidthBy(deltaX: Double) {
        guard chatOpen, let appState, appState.perception.isAttached, let chatPanel else { return }
        let next = min(
            Double(PetDesktopChatPlacement.maxSize.width),
            max(PetDesktopChatPlacement.attachedMinWidth, attachedChatWidth + deltaX)
        )
        guard abs(next - attachedChatWidth) > 0.5 else { return }
        attachedChatWidth = next
        applyMakeRoomForAttached(appState: appState)
        positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
        ensurePetAboveChatPanel()
    }

    func handleAttachChangedWhileChatOpen(appState: AppState) {
        guard chatOpen, let chatPanel, let panel else { return }
        let contextKey = appState.perception.attached?.sourceLabel ?? ""
        appState.intelligence.syncPetChatContext(contextKey)
        chatUserOffset = nil

        if appState.perception.isAttached {
            petChatSeated = true
            configureChatPanelMask(chatPanel, attached: true)
            applyMakeRoomForAttached(appState: appState)
            applyPanelLevels(appState: appState)
            positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
            stackCheckForced = true
        } else {
            makeRoom.moveBack()
            petChatSeated = true
            configureChatPanelMask(chatPanel, attached: false)
            let visibleScreens = NSScreen.screens.map { $0.visibleFrame.petRect }
            let cardRect = PetDesktopChatPlacement.desktopFrame(
                nearPetPanelOrigin: panel.frame.petRect.origin,
                size: desktopChatSize,
                rememberedOrigin: desktopChatOrigin,
                screens: visibleScreens
            )
            isProgrammaticChatMove = true
            chatPanel.setFrame(
                NSRect(x: cardRect.origin.x, y: cardRect.origin.y,
                       width: cardRect.size.width, height: cardRect.size.height),
                display: true
            )
            isProgrammaticChatMove = false
            saveDesktopChatGeometry(chatPanel)
            applyPanelLevels(appState: appState)
        }
        let seat = seatOriginForChatPanel(chatPanel)
        latchFrom = panel.frame.origin
        latchTo = seat
        latchStart = Date()
        ensurePetAboveChatPanel()
    }

    private func makeChatPanel(appState: AppState) {
        let initialSize = NSSize(
            width: CGFloat(PetDesktopChatPlacement.defaultSize.width),
            height: CGFloat(PetDesktopChatPlacement.defaultSize.height)
        )
        let panel = PetChatPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.level = .normal
        panel.collectionBehavior = Self.collectionBehavior(joinsAllSpaces: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.minSize = NSSize(
            width: CGFloat(PetDesktopChatPlacement.minSize.width),
            height: 200
        )
        panel.maxSize = NSSize(
            width: CGFloat(PetDesktopChatPlacement.maxSize.width),
            height: CGFloat(PetDesktopChatPlacement.maxSize.height)
        )
        panel.delegate = self
        panel.onBecameKeyOrClicked = { [weak self] in
            self?.ensurePetAboveChatPanel()
        }
        let hosting = NSHostingView(
            rootView: PetChatContainerView(
                controller: self, settings: appState.settings,
                perception: appState.perception,
                voice: appState.voice)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.intelligence))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(origin: .zero, size: initialSize)
        panel.contentView = hosting
        chatPanel = panel
    }

    private func configureChatPanelMask(_ chatPanel: NSPanel, attached: Bool) {
        if attached {
            chatPanel.minSize = NSSize(width: CGFloat(PetDesktopChatPlacement.attachedMinWidth), height: 200)
            chatPanel.maxSize = NSSize(width: CGFloat(PetDesktopChatPlacement.maxSize.width), height: 4000)
        } else {
            chatPanel.minSize = NSSize(
                width: CGFloat(PetDesktopChatPlacement.minSize.width),
                height: CGFloat(PetDesktopChatPlacement.minSize.height)
            )
            chatPanel.maxSize = NSSize(
                width: CGFloat(PetDesktopChatPlacement.maxSize.width),
                height: CGFloat(PetDesktopChatPlacement.maxSize.height)
            )
        }
    }

    private func applyMakeRoomForAttached(appState: AppState) {
        guard let attached = appState.perception.attached,
              let pid = appState.perception.attachedPID,
              let winFrame = appState.perception.attachedWindowFrame
        else { return }
        let targetAppKit = CGRect(
            x: winFrame.origin.x, y: winFrame.origin.y,
            width: winFrame.size.width, height: winFrame.size.height
        )
        let screenVisible = (NSScreen.screens.first { $0.frame.intersects(targetAppKit) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let moved = makeRoom.makeRoom(
            attached: attached,
            attachedPID: pid,
            attachedFrameAppKit: targetAppKit,
            screenVisibleAppKit: screenVisible,
            preferredChatWidth: attachedChatWidth
        )
        if moved {
            _ = appState.perception.refreshAttachedGeometryNow(
                spriteSize: PetSize(width: Double(Self.spriteWidth), height: Double(Self.spriteHeight)),
                screens: petScreens()
            )
            updateBorderPanel(appState: appState)
        }
    }

    private func attachedSideCardFrame() -> PetRect? {
        guard let winFrame = appState?.perception.attachedWindowFrame else { return nil }
        let winAppKit = CGRect(
            x: winFrame.origin.x, y: winFrame.origin.y,
            width: winFrame.size.width, height: winFrame.size.height
        )
        let visible = (NSScreen.screens.first { $0.frame.intersects(winAppKit) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return PetDesktopChatPlacement.sideAttachedFrame(
            windowFrame: winFrame,
            visibleScreen: visible.petRect,
            preferredWidth: attachedChatWidth
        )
    }

    private func positionAttachedChatPanel(appState: AppState, chatPanel: NSPanel) {
        guard var cardRect = attachedSideCardFrame() else { return }
        if let offset = chatUserOffset {
            cardRect.origin.x += offset.width
            cardRect.origin.y += offset.height
            let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
            cardRect = PresentationGeometry.clamp(
                frame: cardRect, into: screens, margin: 0
            )
        }
        let targetPanelFrame = NSRect(
            x: cardRect.origin.x,
            y: cardRect.origin.y,
            width: cardRect.size.width,
            height: cardRect.size.height
        )
        if abs(chatPanel.frame.origin.x - targetPanelFrame.origin.x) > 0.5
            || abs(chatPanel.frame.origin.y - targetPanelFrame.origin.y) > 0.5
            || abs(chatPanel.frame.width - targetPanelFrame.width) > 0.5
            || abs(chatPanel.frame.height - targetPanelFrame.height) > 0.5 {
            isProgrammaticChatMove = true
            chatPanel.setFrame(targetPanelFrame, display: true)
            isProgrammaticChatMove = false
        }
    }

    private func positionChatPanel(panel: NSPanel) {
        guard let chatPanel, let appState else { return }
        if appState.perception.isAttached {
            positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
        }
    }

    func seatOriginForChatPanel(_ chatPanel: NSPanel) -> NSPoint {
        let cardFrame = PetRect(
            origin: PetPoint(x: Double(chatPanel.frame.origin.x), y: Double(chatPanel.frame.origin.y)),
            size: PetSize(width: Double(chatPanel.frame.width), height: Double(chatPanel.frame.height))
        )
        let raw = PetDesktopChatPlacement.seatOrigin(forChatFrame: cardFrame)
        return NSPoint(x: raw.x, y: raw.y)
    }

    private func saveDesktopChatGeometry(_ chatPanel: NSPanel) {
        let w = Double(chatPanel.frame.width)
        let h = Double(chatPanel.frame.height)
        guard w >= PetDesktopChatPlacement.minSize.width - 1,
              h >= PetDesktopChatPlacement.minSize.height - 1 else { return }
        desktopChatOrigin = PetPoint(x: Double(chatPanel.frame.origin.x), y: Double(chatPanel.frame.origin.y))
        desktopChatSize = PetSize(width: w, height: h)
    }

    func updateChatPanel(panel: NSPanel) {
        guard chatOpen, let chatPanel, chatPanel.isVisible,
              let appState,
              !appState.perception.attachedOffSpace,
              !appState.perception.followHeld else {
            return
        }
        if appState.perception.isAttached {
            positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
        }
        if petChatSeated && !isDragging && latchTo == nil {
            let seat = seatOriginForChatPanel(chatPanel)
            if abs(panel.frame.origin.x - seat.x) > 0.5 || abs(panel.frame.origin.y - seat.y) > 0.5 {
                panel.setFrameOrigin(seat)
                physics.position = PetPoint(x: seat.x, y: seat.y)
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard let moved = notification.object as? NSPanel,
              moved === chatPanel,
              chatOpen,
              appState?.perception.isAttached != true
        else { return }
        saveDesktopChatGeometry(moved)
        if petChatSeated, let petPanel = panel, !isDragging, latchTo == nil {
            let seat = seatOriginForChatPanel(moved)
            petPanel.setFrameOrigin(seat)
            physics.position = PetPoint(x: seat.x, y: seat.y)
            ensurePetAboveChatPanel()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let keyWin = notification.object as? NSPanel,
              keyWin === chatPanel,
              chatOpen
        else { return }
        ensurePetAboveChatPanel()
    }
}
