import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: - Pet chat panel ("问问它" — Tako PanelPlace + MakeRoom)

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

        if appState.perception.isAttached {
            petSeatedOnDesktopChat = false
            applyMakeRoomForAttached(appState: appState)
            applyPanelLevels(appState: appState)
            positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
            chatPanel.makeKeyAndOrderFront(nil)
            stackCheckForced = true
        } else {
            makeRoom.moveBack()
            let margin = PetAuxGeometry.shadowMargin
            let visibleScreens = NSScreen.screens.map { $0.visibleFrame.petRect }
            let cardRect = PetDesktopChatPlacement.desktopFrame(
                nearPetPanelOrigin: panel.frame.petRect.origin,
                size: desktopChatSize,
                rememberedOrigin: desktopChatOrigin,
                screens: visibleScreens
            )
            let panelRect = NSRect(
                x: cardRect.origin.x - margin,
                y: cardRect.origin.y - margin,
                width: cardRect.size.width + margin * 2,
                height: cardRect.size.height + margin * 2
            )
            isProgrammaticChatMove = true
            chatPanel.setFrame(panelRect, display: true)
            isProgrammaticChatMove = false
            desktopChatOrigin = cardRect.origin
            desktopChatSize = cardRect.size

            petSeatedOnDesktopChat = true
            standingPlatform = nil
            crawlTargetX = nil
            machine.landed()
            motion.behaviour = machine.state
            applyPanelLevels(appState: appState)

            let seat = seatOriginForDesktopChat(chatPanel)
            latchFrom = panel.frame.origin
            latchTo = seat
            latchStart = Date()
            physics.position = PetPoint(x: seat.x, y: seat.y)
            physics.velocity = .zero
            physics.isResting = true

            chatPanel.makeKeyAndOrderFront(nil)
            panel.order(.above, relativeTo: chatPanel.windowNumber)
        }

        focusChatInput()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.chatOpen, let chatPanel = self.chatPanel else { return }
            chatPanel.makeKeyAndOrderFront(nil)
            if self.petSeatedOnDesktopChat, let petPanel = self.panel {
                petPanel.order(.above, relativeTo: chatPanel.windowNumber)
            }
            self.focusChatInput()
        }
    }

    func closeChat() {
        if let chatPanel, appState?.perception.isAttached != true {
            saveDesktopChatGeometry(chatPanel)
        }
        chatOpen = false
        petSeatedOnDesktopChat = false
        chatUserOffset = nil
        appState?.intelligence.petChatOpen = false
        chatPanel?.orderOut(nil)
        makeRoom.moveBack()
        if let appState {
            _ = appState.perception.refreshAttachedGeometryNow(
                spriteSize: PetSize(width: Double(Self.spriteWidth), height: Double(Self.spriteHeight)),
                screens: petScreens()
            )
            applyPanelLevels(appState: appState)
        }
    }

    func resetChatOffset() {
        chatUserOffset = nil
        if let panel {
            positionChatPanel(panel: panel)
        }
    }

    func recallPetToChatSeat() {
        guard chatOpen,
              let appState, !appState.perception.isAttached,
              let chatPanel, let panel
        else { return }
        petSeatedOnDesktopChat = true
        standingPlatform = nil
        crawlTargetX = nil
        machine.landed()
        motion.behaviour = machine.state
        applyPanelLevels(appState: appState)
        let seat = seatOriginForDesktopChat(chatPanel)
        latchFrom = panel.frame.origin
        latchTo = seat
        latchStart = Date()
        physics.position = PetPoint(x: seat.x, y: seat.y)
        panel.order(.above, relativeTo: chatPanel.windowNumber)
        ensureTickRate()
    }

    func focusChatInput() {
        chatFocusSeq += 1
    }

    /// Drag handler invoked by the custom header drag view: moves desktop chat AND
    /// the seated octopus synchronously inside one runloop turn, or adjusts attached offset.
    func dragChatBy(dx: Double, dy: Double) {
        guard let chatPanel, chatOpen else { return }
        let margin = PetAuxGeometry.shadowMargin
        let rawOrigin = NSPoint(
            x: chatPanel.frame.origin.x + dx,
            y: chatPanel.frame.origin.y + dy
        )
        let cardRect = PetRect(
            origin: PetPoint(x: Double(rawOrigin.x) + margin, y: Double(rawOrigin.y) + margin),
            size: PetSize(
                width: Double(chatPanel.frame.width) - margin * 2,
                height: Double(chatPanel.frame.height) - margin * 2
            )
        )
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        let clampedCard = PresentationGeometry.clamp(
            frame: cardRect, into: screens, margin: PetAuxGeometry.screenMargin
        )
        let clampedOrigin = NSPoint(
            x: clampedCard.origin.x - margin,
            y: clampedCard.origin.y - margin
        )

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
            if petSeatedOnDesktopChat, let petPanel = panel, !isDragging {
                latchFrom = nil; latchTo = nil; latchStart = nil
                let seat = seatOriginForDesktopChat(chatPanel)
                petPanel.setFrameOrigin(seat)
                physics.position = PetPoint(x: seat.x, y: seat.y)
                petPanel.order(.above, relativeTo: chatPanel.windowNumber)
            }
        }
    }

    func handleAttachChangedWhileChatOpen(appState: AppState) {
        guard chatOpen, let chatPanel, let panel else { return }
        let contextKey = appState.perception.attached?.sourceLabel ?? ""
        appState.intelligence.syncPetChatContext(contextKey)
        chatUserOffset = nil

        if appState.perception.isAttached {
            petSeatedOnDesktopChat = false
            applyMakeRoomForAttached(appState: appState)
            applyPanelLevels(appState: appState)
            positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
            stackCheckForced = true
        } else {
            makeRoom.moveBack()
            let margin = PetAuxGeometry.shadowMargin
            let visibleScreens = NSScreen.screens.map { $0.visibleFrame.petRect }
            let cardRect = PetDesktopChatPlacement.desktopFrame(
                nearPetPanelOrigin: panel.frame.petRect.origin,
                size: desktopChatSize,
                rememberedOrigin: desktopChatOrigin,
                screens: visibleScreens
            )
            let panelRect = NSRect(
                x: cardRect.origin.x - margin,
                y: cardRect.origin.y - margin,
                width: cardRect.size.width + margin * 2,
                height: cardRect.size.height + margin * 2
            )
            isProgrammaticChatMove = true
            chatPanel.setFrame(panelRect, display: true)
            isProgrammaticChatMove = false
            saveDesktopChatGeometry(chatPanel)
            applyPanelLevels(appState: appState)
        }
    }

    private func makeChatPanel(appState: AppState) {
        let margin = PetAuxGeometry.shadowMargin
        let initialSize = NSSize(
            width: CGFloat(PetDesktopChatPlacement.defaultSize.width + margin * 2),
            height: CGFloat(PetDesktopChatPlacement.defaultSize.height + margin * 2)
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
        panel.hasShadow = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.minSize = NSSize(
            width: CGFloat(PetDesktopChatPlacement.minSize.width + margin * 2),
            height: CGFloat(PetDesktopChatPlacement.minSize.height + margin * 2)
        )
        panel.maxSize = NSSize(
            width: CGFloat(PetDesktopChatPlacement.maxSize.width + margin * 2),
            height: CGFloat(PetDesktopChatPlacement.maxSize.height + margin * 2)
        )
        panel.delegate = self
        let hosting = PetAuxHostingView(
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
            screenVisibleAppKit: screenVisible
        )
        if moved {
            let action = appState.perception.refreshAttachedGeometryNow(
                spriteSize: PetSize(width: Double(Self.spriteWidth), height: Double(Self.spriteHeight)),
                screens: petScreens()
            )
            if case .follow(let spriteOrigin) = action,
               let petPanel = panel, !isDragging, latchTo == nil {
                let origin = panelOrigin(forSpriteOrigin: spriteOrigin)
                petPanel.setFrameOrigin(origin)
                physics.position = PetPoint(x: origin.x, y: origin.y)
            }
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
            visibleScreen: visible.petRect
        )
    }

    private func positionAttachedChatPanel(appState: AppState, chatPanel: NSPanel) {
        guard var cardRect = attachedSideCardFrame() else {
            if let petPanel = panel { positionChatPanel(panel: petPanel) }
            return
        }
        let margin = PetAuxGeometry.shadowMargin
        if let offset = chatUserOffset {
            cardRect.origin.x += offset.width
            cardRect.origin.y += offset.height
            let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
            cardRect = PresentationGeometry.clamp(
                frame: cardRect, into: screens, margin: PetAuxGeometry.screenMargin
            )
        }
        let targetPanelFrame = NSRect(
            x: cardRect.origin.x - margin,
            y: cardRect.origin.y - margin,
            width: cardRect.size.width + margin * 2,
            height: cardRect.size.height + margin * 2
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

    private func seatOriginForDesktopChat(_ chatPanel: NSPanel) -> NSPoint {
        let margin = PetAuxGeometry.shadowMargin
        let visualCard = PetRect(
            origin: PetPoint(
                x: Double(chatPanel.frame.origin.x) + margin,
                y: Double(chatPanel.frame.origin.y) + margin
            ),
            size: PetSize(
                width: Double(chatPanel.frame.width) - margin * 2,
                height: Double(chatPanel.frame.height) - margin * 2
            )
        )
        let raw = PetDesktopChatPlacement.seatOrigin(forChatFrame: visualCard)
        return clampedOrigin(NSPoint(x: raw.x, y: raw.y))
    }

    private func saveDesktopChatGeometry(_ chatPanel: NSPanel) {
        let margin = PetAuxGeometry.shadowMargin
        let w = Double(chatPanel.frame.width) - margin * 2
        let h = Double(chatPanel.frame.height) - margin * 2
        guard w >= PetDesktopChatPlacement.minSize.width - 1,
              h >= PetDesktopChatPlacement.minSize.height - 1 else { return }
        desktopChatOrigin = PetPoint(
            x: Double(chatPanel.frame.origin.x) + margin,
            y: Double(chatPanel.frame.origin.y) + margin
        )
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
        } else if petSeatedOnDesktopChat && !isDragging && latchTo == nil {
            let seat = seatOriginForDesktopChat(chatPanel)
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
        if petSeatedOnDesktopChat, let petPanel = panel, !isDragging, latchTo == nil {
            let seat = seatOriginForDesktopChat(moved)
            petPanel.setFrameOrigin(seat)
            physics.position = PetPoint(x: seat.x, y: seat.y)
            petPanel.order(.above, relativeTo: moved.windowNumber)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let keyWin = notification.object as? NSPanel,
              keyWin === chatPanel,
              chatOpen,
              petSeatedOnDesktopChat,
              appState?.perception.isAttached != true,
              let petPanel = panel
        else { return }
        petPanel.order(.above, relativeTo: keyWin.windowNumber)
    }
}
