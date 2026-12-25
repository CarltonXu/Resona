import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Visibility / lifecycle

    func updateVisibility(appState: AppState) {
        updateVisibility(appState: appState,
                         showPet: appState.settings.showOctopusPet,
                         onboardingDone: appState.settings.hasCompletedOnboarding)
    }

    func updateVisibility(appState: AppState, showPet: Bool,
                                  onboardingDone: Bool) {
        self.appState = appState
        observeVisibility(appState: appState)
        if showPet && onboardingDone {
            show(appState: appState)
        } else {
            hide()
        }
    }

    func show(appState: AppState) {
        self.appState = appState
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0,
                                    width: Self.panelWidth, height: Self.panelHeight),
                styleMask: [.nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            // Tako's configure(): a floating panel otherwise
            // hides when the app deactivates — clicking the
            // attached app deactivates Resona, and a
            // hide/show cycle there is a visible blink.
            panel.hidesOnDeactivate = false
            panel.canHide = false
            // Level/collection behaviour are state-dependent
            // (applyPanelLevels): free/carried, one step above
            // the menu bar so the body can hug the very top of
            // the screen; attached, ordinary level ordered
            // immediately above the target window. Start free.
            panel.level = Self.level(for: .freeTop)
            panel.collectionBehavior = Self.collectionBehavior(
            joinsAllSpaces: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isMovable = false // Handled by PetMouseCatcher + physics.
            // Fixed-size panel: the pet never negotiates size with
            // SwiftUI. A resizable hosting panel whose content graph
            // changes at tick rate can re-enter AppKit's constraint
            // update pass and crash with "more Update Constraints
            // passes than views" (v0.14.2 field crash, 2026-12-24).
            panel.minSize = NSSize(width: Self.panelWidth,
                                   height: Self.panelHeight)
            panel.maxSize = NSSize(width: Self.panelWidth,
                                   height: Self.panelHeight)
            panel.delegate = self

            let hosting = NSHostingView(
                rootView: OctopusPetContainerView(
                    controller: self, settings: appState.settings,
                    updater: appState.updater, setup: appState.setup,
                    perception: appState.perception)
                    .environmentObject(appState)
                    .environmentObject(appState.session)
                    .environmentObject(appState.settings)
                    .environmentObject(appState.intelligence)
            )
            hosting.sizingOptions = []
            // Keep the hosting view out of Auto Layout entirely:
            // autoresizing only, fixed to the panel bounds, so a
            // SwiftUI graph change can never post a constraint
            // update for this window.
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.frame = NSRect(x: 0, y: 0, width: Self.panelWidth,
                                   height: Self.panelHeight)
            panel.contentView = hosting
            panel.setFrameOrigin(restoredOrigin())
            physics.position = PetPoint(x: panel.frame.origin.x,
                                        y: panel.frame.origin.y)
            self.panel = panel
            observeSettings(appState: appState)
            observeScreenChanges()
            observeSpaceChanges()
        }
        // A panel left off-screen (dragged away, display unplugged
        // while hidden) comes back on-screen, never lost.
        if let panel {
            let clamped = clampedOrigin(panel.frame.origin)
            if clamped != panel.frame.origin {
                panel.setFrameOrigin(clamped)
                physics.position = PetPoint(x: clamped.x, y: clamped.y)
                saveOrigin(clamped)
            }
        }
        if auxPanel == nil { makeAuxPanel(appState: appState) }
        if borderPanel == nil { makeBorderPanel() }
        observeAttach(appState: appState)
        applyPanelLevels(appState: appState)
        if !appState.perception.isAttached {
            panel?.orderFrontRegardless()
        } else {
            stackCheckForced = true
        }
        startTicking()
    }

    func hide() {
        // A hidden pet watches nothing: detach on hide so the
        // binding never outlives its visible indicator.
        appState?.perception.detach(reason: .manual)
        isMenuOpen = false
        closeChat()
        auxKind = .none
        auxPanel?.orderOut(nil)
        borderPanel?.orderOut(nil)
        hoverLatch.reset()
        isHovered = false
        standingPlatform = nil
        splatUntil = nil
        clearConfirmStop()
        machine.cancelAutonomy()
        behaviour = machine.state
        if let panel {
            saveOrigin(panel.frame.origin)
        }
        panel?.orderOut(nil)
        stopTicking()
    }

    func openMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let mains = NSApp.windows.filter {
            $0.identifier?.rawValue == "resona-main"
        }
        if let win = mains.first {
            // Belt and braces for windows restored from a
            // multi-window build: keep one, close the rest.
            for extra in mains.dropFirst() { extra.close() }
            if win.isMiniaturized { win.deminiaturize(nil) }
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
            return
        }
        // Main window was closed: recreate via SwiftUI, then
        // order it front once it exists.
        appState?.openMainWindowAction?()
        DispatchQueue.main.async { [weak self] in
            guard let win = NSApp.windows.first(where: {
                $0.identifier?.rawValue == "resona-main"
            }) else { return }
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
            _ = self
        }
    }
}
