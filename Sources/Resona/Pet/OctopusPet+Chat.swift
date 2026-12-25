import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: - Pet chat panel ("问问它")
    //
    // A chat window beside the pet, not a modal alert: message
    // stream, follow-ups, copy-only answers. Fixed size from
    // PetAuxContentSize.chat (same no-negotiation contract as
    // the pet/aux panels — the v0.14.2 constraint crash must
    // not come back), placed by PetAuxGeometry so it stays
    // on-screen and off the pet, following it on the tick.
    // Nonactivating: it takes key status for typing without
    // activating Resona over the attached window.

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
        // Attached: order in with single-Space behavior so the
        // chat is pinned to the target's desktop from the start
        // (applyPanelLevels also maintains this every tick).
        applyPanelLevels(appState: appState)
        chatOpen = true
        appState.intelligence.petChatOpen = true
        positionChatPanel(panel: panel)
        chatPanel.makeKeyAndOrderFront(nil)
        focusChatInput()
        // Re-assert key + first responder after the panel is
        // on screen: a nonactivating panel ordered front in
        // the same beat as the menu dismissal can lose key
        // status, leaving the input deaf to typing.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.chatOpen else { return }
            self.chatPanel?.makeKeyAndOrderFront(nil)
            self.focusChatInput()
        }
    }

    func closeChat() {
        chatOpen = false
        appState?.intelligence.petChatOpen = false
        chatPanel?.orderOut(nil)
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
        // Above the attached window while the user is chatting
        // with it; ordered out on close/hide, never stacked
        // into the attach z-order.
        panel.level = .floating
        panel.collectionBehavior = Self.collectionBehavior(
            joinsAllSpaces: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.minSize = size
        panel.maxSize = size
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

    private func positionChatPanel(panel: NSPanel) {
        guard let chatPanel else { return }
        let placement = PetAuxGeometry.place(
            contentSize: PetAuxContentSize.chat,
            sprite: spriteScreenFrame(panel: panel),
            screens: NSScreen.screens.map {
                $0.visibleFrame.petRect
            })
        let origin = NSPoint(x: placement.frame.origin.x,
                             y: placement.frame.origin.y)
        if abs(chatPanel.frame.origin.x - origin.x) > 0.5
            || abs(chatPanel.frame.origin.y - origin.y) > 0.5 {
            chatPanel.setFrameOrigin(origin)
        }
    }

    /// Keep the chat beside the pet as it follows the attached
    /// window (or is carried); size never changes.
    func updateChatPanel(panel: NSPanel) {
        guard chatOpen, chatPanel?.isVisible == true,
              appState?.perception.attachedOffSpace != true,
              appState?.perception.followHeld != true else {
            return
        }
        positionChatPanel(panel: panel)
    }
}
