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

    /// Confirm-stop as a native menu at the pet (double-click
    /// during recording). AppKit constrains it on-screen; the
    /// stop action re-checks confirmStop so a menu left open
    /// past the timeout cannot stop a later recording.
    func showConfirmStopMenu() {
        guard let appState, let catcherView else { return }
        let l = appState.settings.l10n
        let menu = NSMenu()
        menu.delegate = self
        let title = NSMenuItem(title: l.t("pet.confirmStop"),
                               action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        let stop = NSMenuItem(
            title: l.t("pet.confirmStopYes"),
            action: #selector(confirmStopAction(_:)),
            keyEquivalent: "")
        stop.target = self
        stop.image = NSImage(systemSymbolName: "stop.fill",
                             accessibilityDescription: nil)
        menu.addItem(stop)
        let keep = NSMenuItem(
            title: l.t("pet.confirmStopNo"),
            action: #selector(confirmKeepAction(_:)),
            keyEquivalent: "")
        keep.target = self
        keep.image = NSImage(systemSymbolName: "record.circle",
                             accessibilityDescription: nil)
        menu.addItem(keep)
        menu.popUp(positioning: nil,
                   at: NSPoint(x: catcherView.bounds.midX,
                               y: catcherView.bounds.midY),
                   in: catcherView)
    }

    @objc private func confirmStopAction(_ sender: NSMenuItem) {
        guard confirmStop else { return }
        clearConfirmStop()
        appState?.session.stop()
    }

    @objc private func confirmKeepAction(_ sender: NSMenuItem) {
        clearConfirmStop()
    }

    /// Relaunch after a fresh Screen Recording grant (TCC
    /// sometimes only applies to a new process). Never while
    /// a session is live — the menu item is disabled then.
    func restartApp() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: url, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// Flowing border on the attached window's four edges.
    /// Click-through, below the pet, gone on detach/hide.
    func updateBorderPanel(appState: AppState) {
        // Suspended: border waits on the target's Space with
        // its frozen frame; never order it in here.
        // Held by the frame gate (Mission Control /
        // transition): the border frame is already the stable
        // one; never move or order it in against a thumbnail.
        guard !appState.perception.attachedOffSpace,
              !appState.perception.followHeld,
              let borderPanel, let borderView else { return }
        guard appState.perception.isAttached,
              let windowFrame = appState.perception.attachedWindowFrame
        else {
            // Peel hold: ink runs back to the grip (0.32 s)
            // before the panel goes (Tako peel).
            if Date() >= borderPeelUntil,
               borderPanel.isVisible {
                borderPanel.orderOut(nil)
            }
            return
        }
        let perception = appState.perception
        borderView.setMode(
            perception.watchingPaused
                || !perception.screenCaptureAuthorized ? .paused
            : perception.isOCRRunning
                || appState.session.isRecording ? .active
            : .watching)
        // 16 pt margin: ink band swell/drips live outside
        // the window edge (Tako Enchant margin).
        let frame = NSRect(
            x: windowFrame.origin.x - 16, y: windowFrame.origin.y - 16,
            width: windowFrame.size.width + 32,
            height: windowFrame.size.height + 32)
        if borderPanel.frame != frame {
            // Same-frame follow: exact frame, implicit layer
            // animations disabled (Tako's Enchant.sync), so the
            // border never trails or eases after the window.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            borderPanel.setFrame(frame, display: false)
            borderView.frame = NSRect(origin: .zero, size: frame.size)
            CATransaction.commit()
        }
        if !borderPanel.isVisible {
            borderPanel.orderFront(nil)
            borderView.refreshAnimation()
            stackCheckForced = true
        }
    }
}
