import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: - Pet chat panel ("问问它")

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
        applyPanelLevels(appState: appState)
        chatOpen = true
        appState.intelligence.petChatOpen = true
        positionChatPanel(panel: panel)
        chatPanel.makeKeyAndOrderFront(nil)
        focusChatInput()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.chatOpen else { return }
            self.chatPanel?.makeKeyAndOrderFront(nil)
            self.focusChatInput()
        }
    }

    func closeChat() {
        chatOpen = false
        chatUserOffset = nil
        appState?.intelligence.petChatOpen = false
        chatPanel?.orderOut(nil)
    }

    func resetChatOffset() {
        chatUserOffset = nil
        if let panel {
            positionChatPanel(panel: panel)
        }
    }

    func focusChatInput() {
        chatFocusSeq += 1
    }

    private func makeChatPanel(appState: AppState) {
        let size = NSSize(
            width: CGFloat(PetAuxContentSize.chat.width),
            height: CGFloat(PetAuxContentSize.chat.height))
        let panel = PetChatPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.level = .floating
        panel.collectionBehavior = Self.collectionBehavior(
            joinsAllSpaces: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.minSize = size
        panel.maxSize = size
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
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        chatPanel = panel
    }

    private func autoChatPlacement(panel: NSPanel) -> PetAuxPlacement {
        PetAuxGeometry.place(
            contentSize: PetAuxContentSize.chat,
            sprite: spriteScreenFrame(panel: panel),
            screens: NSScreen.screens.map {
                $0.visibleFrame.petRect
            })
    }

    private func positionChatPanel(panel: NSPanel) {
        guard let chatPanel else { return }
        let base = autoChatPlacement(panel: panel)
        var targetRect = base.frame
        if let offset = chatUserOffset {
            targetRect.origin.x += offset.width
            targetRect.origin.y += offset.height
            let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
            targetRect = PresentationGeometry.clamp(
                frame: targetRect, into: screens, margin: PetAuxGeometry.screenMargin)
        }
        let origin = NSPoint(x: targetRect.origin.x,
                             y: targetRect.origin.y)
        if abs(chatPanel.frame.origin.x - origin.x) > 0.5
            || abs(chatPanel.frame.origin.y - origin.y) > 0.5 {
            isProgrammaticChatMove = true
            chatPanel.setFrameOrigin(origin)
            isProgrammaticChatMove = false
        }
    }

    func updateChatPanel(panel: NSPanel) {
        guard chatOpen, chatPanel?.isVisible == true,
              appState?.perception.attachedOffSpace != true,
              appState?.perception.followHeld != true else {
            return
        }
        positionChatPanel(panel: panel)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticChatMove,
              let moved = notification.object as? NSPanel,
              moved === chatPanel,
              let panel = self.panel,
              chatOpen else { return }
        let base = autoChatPlacement(panel: panel).frame.origin
        chatUserOffset = CGSize(
            width: moved.frame.origin.x - base.x,
            height: moved.frame.origin.y - base.y
        )
    }
}
