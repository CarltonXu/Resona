import AppKit
import Foundation

@MainActor
extension OctopusPetController {
    // MARK: - Instant Summon, Quick Window Switch & Recall (Tako Operate.summon + Controller.menu)

    /// Triggered by global hotkey (default Control-Option-T):
    /// - On Resona main window -> recall pet out to Resona so you never lose it.
    /// - On another window not yet attached -> instant snap/attach from wherever it was.
    /// - Already on this exact window -> toggle the Ask-Pet chat drawer.
    func summonFromShortcut(appState: AppState) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSummonAt > 0.25 else { return }
        lastSummonAt = now

        guard ensurePetVisibleForAction(appState: appState) else { return }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let candidates = appState.perception.candidates()
        let decision = WindowQuickSwitchPolicy.summonDecision(
            candidates: candidates,
            frontmostPID: frontPID,
            lastExternalPID: appState.lastExternalAppPID,
            ownPID: ownPID,
            currentAttachedWindowID: appState.perception.attachedWindowIDValue,
            preferExternalOverOwnApp: false
        )
        executeSummonDecision(decision, appState: appState, focusTarget: false)
    }

    /// Triggered from Menu Bar or Dock icon: snap directly onto the most recent
    /// external foreground app (e.g. WeChat / Chrome) even while Resona owns the menu event.
    @discardableResult
    func summonToExternalForegroundWindow(appState: AppState, focusTarget: Bool = true) -> WindowCandidate? {
        guard ensurePetVisibleForAction(appState: appState) else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let candidates = appState.perception.candidates()
        let decision = WindowQuickSwitchPolicy.summonDecision(
            candidates: candidates,
            frontmostPID: frontPID,
            lastExternalPID: appState.lastExternalAppPID,
            ownPID: ownPID,
            currentAttachedWindowID: nil,
            preferExternalOverOwnApp: true
        )
        switch decision {
        case .attachTo(let win), .toggleChatOnCurrent(let win):
            attachProgrammatically(to: win, appState: appState, focusTarget: focusTarget)
            return win
        case .recallToApp, .recallFree:
            recallPetToUser(appState: appState, nearMainWindow: false)
            return nil
        }
    }

    /// Detach any previous binding cleanly and snap directly onto `candidate`.
    func attachProgrammatically(
        to candidate: WindowCandidate,
        appState: AppState,
        focusTarget: Bool
    ) {
        guard ensurePetVisibleForAction(appState: appState) else { return }

        if chatOpen {
            closeChat()
        } else {
            makeRoom.moveBack()
        }

        if focusTarget, let app = NSRunningApplication(processIdentifier: candidate.pid) {
            app.activate(options: [])
            raiseAXWindow(pid: candidate.pid, appKitFrame: candidate.frame)
        }

        let spriteSize = PetSize(
            width: Double(Self.spriteWidth),
            height: Double(Self.spriteHeight)
        )
        let placement = WindowQuickSwitchPolicy.programmaticPlacement(
            for: candidate,
            screens: petScreens(),
            spriteSize: spriteSize
        )
        let rawTargetOrigin = panelOrigin(forSpriteOrigin: placement.spriteOrigin)
        let targetOrigin = NSPoint(x: rawTargetOrigin.x.rounded(), y: rawTargetOrigin.y.rounded())

        isDragging = false
        peekActive = false
        standingPlatform = nil
        crawlTargetX = nil
        splatUntil = nil
        strandAnchor = nil
        strandDetached = false
        dragStrain.reset()
        strainFrame = nil
        motion.strandLengths = []
        machine.landed()
        motion.behaviour = machine.state

        if let panel {
            let currentOrigin = panel.frame.origin
            let distance = hypot(targetOrigin.x - currentOrigin.x, targetOrigin.y - currentOrigin.y)
            let onSameScreen = !usesMultiScreenSpaces
                || screenID(for: panel.frame) == screenID(
                    for: NSRect(
                        x: candidate.frame.origin.x,
                        y: candidate.frame.origin.y,
                        width: candidate.frame.size.width,
                        height: candidate.frame.size.height
                    )
                )
            if !panel.isVisible || !onSameScreen || distance > 900 {
                // Hidden on another Space or across monitors: appear beside target and hop cleanly in.
                let hopStart = NSPoint(
                    x: targetOrigin.x + (placement.side == .outside ? 44 : -24),
                    y: targetOrigin.y + 30
                )
                panel.setFrameOrigin(hopStart)
                latchFrom = hopStart
            } else {
                latchFrom = currentOrigin
            }
            latchTo = targetOrigin
            latchStart = Date()
        }
        physics.position = PetPoint(x: targetOrigin.x, y: targetOrigin.y)
        physics.velocity = .zero
        physics.isResting = true

        appState.perception.attach(placement: placement, candidate: candidate)
        if usesMultiScreenSpaces, let panel, !panel.isOnActiveSpace {
            movePanelToActiveSpace(panel)
        }
        repinAttempted = false
        stackCheckForced = true
        attachBusyUntil = Date().addingTimeInterval(0.6)
        stackBusyUntil = Date().addingTimeInterval(0.6)
        motion.pokeCount += 1
        saveCurrentOrigin()
        ensureTickRate()
    }

    /// Bring the octopus visibly right in front of the user (next to Resona's main window
    /// if open, or active screen's top-right visible area), detaching from any off-Space or
    /// covered window so it can never be lost.
    func recallPetToUser(appState: AppState, nearMainWindow: Bool = true) {
        let wasHidden = !appState.settings.showOctopusPet
        guard ensurePetVisibleForAction(appState: appState) else { return }

        if chatOpen {
            closeChat()
        } else {
            makeRoom.moveBack()
        }
        if appState.perception.isAttached {
            appState.perception.detach(reason: .manual)
        }

        isDragging = false
        peekActive = false
        standingPlatform = nil
        crawlTargetX = nil
        splatUntil = nil
        strandAnchor = nil
        motion.strandLengths = []
        machine.landed()
        motion.behaviour = machine.state

        guard let panel else { return }
        let dest = recallDestinationOrigin(nearMainWindow: nearMainWindow)
        let startOrigin: NSPoint = if panel.isVisible && !wasHidden
            && (!usesMultiScreenSpaces || screenID(for: panel.frame) == screenID(for: NSRect(origin: dest, size: panel.frame.size))) {
            panel.frame.origin
        } else {
            NSPoint(x: dest.x, y: dest.y + 38)
        }
        if !panel.isVisible || wasHidden {
            panel.setFrameOrigin(startOrigin)
        }
        latchFrom = startOrigin
        latchTo = dest
        latchStart = Date()
        physics.position = PetPoint(x: dest.x, y: dest.y)
        physics.velocity = .zero
        physics.isResting = true

        applyPanelLevels(appState: appState)
        if usesMultiScreenSpaces && !panel.isOnActiveSpace {
            movePanelToActiveSpace(panel)
        }
        panel.orderFrontRegardless()
        motion.pokeCount += 1
        saveOrigin(dest)
        appState.perception.showNotice(appState.settings.l10n.t("pet.recalledBubble"), duration: 3.5)
        ensureTickRate()
    }

    /// Bring the currently attached external app/window forward so the user can check it.
    func focusAttachedWindow(appState: AppState) {
        guard appState.perception.isAttached,
              let pid = appState.perception.attachedPID else { return }
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [])
        }
        if let wf = appState.perception.attachedWindowFrame {
            raiseAXWindow(pid: pid, appKitFrame: wf)
        }
        stackCheckForced = true
        attachBusyUntil = Date().addingTimeInterval(0.6)
        stackBusyUntil = Date().addingTimeInterval(0.6)
        appState.perception.noteAppActivated()
    }

    func attachableWindowCandidates(
        appState: AppState,
        limit: Int = 10
    ) -> [WindowCandidate] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return Array(
            WindowQuickSwitchPolicy
                .attachableCandidates(from: appState.perception.candidates(), ownPID: ownPID)
                .prefix(limit)
        )
    }

    func externalFrontCandidate(appState: AppState) -> WindowCandidate? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let list = attachableWindowCandidates(appState: appState, limit: 20)
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != ownPID,
           let match = list.first(where: { $0.pid == frontPID }) {
            return match
        }
        if let extPID = appState.lastExternalAppPID,
           let match = list.first(where: { $0.pid == extPID }) {
            return match
        }
        return list.first
    }

    // MARK: - Shared Menu Builders (Status Bar / Dock / Sidebar / Pet Right-Click)

    func populateQuickAttachSubmenu(
        _ submenu: NSMenu,
        appState: AppState,
        focusTarget: Bool = true
    ) {
        submenu.removeAllItems()
        let l = appState.settings.l10n
        let candidates = attachableWindowCandidates(appState: appState, limit: 10)
        let currentID = appState.perception.attachedWindowIDValue
        if candidates.isEmpty {
            let empty = NSMenuItem(
                title: l.t("pet.switchEmpty"),
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            submenu.addItem(empty)
            return
        }
        for candidate in candidates {
            let label = candidate.context.sourceLabel.isEmpty
                ? l.t("pet.unnamedWindow")
                : candidate.context.sourceLabel
            let title = label.count > 44 ? String(label.prefix(43)) + "…" : label
            let item = NSMenuItem(
                title: title,
                action: focusTarget
                    ? #selector(switchToCandidateAndFocusAction(_:))
                    : #selector(switchToCandidateAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = Int(candidate.windowID)
            item.state = (candidate.windowID == currentID) ? .on : .off
            if let icon = NSRunningApplication(processIdentifier: candidate.pid)?.icon {
                let copy = (icon.copy() as? NSImage) ?? icon
                copy.size = NSSize(width: 15, height: 15)
                item.image = copy
            }
            submenu.addItem(item)
        }
    }

    /// Reusable pet control section for Menu Bar extra, Dock menu, and Main Sidebar pill.
    func buildPetQuickControlItems(
        appState: AppState,
        surface: PetQuickMenuSurface
    ) -> [NSMenuItem] {
        let l = appState.settings.l10n
        let perception = appState.perception
        var items: [NSMenuItem] = []

        let statusTitle: String = {
            if !appState.settings.showOctopusPet {
                return l.t("pet.statusHidden")
            }
            if let att = perception.attached {
                let name = att.appName.isEmpty ? att.sourceLabel : att.appName
                if perception.attachedOffSpace {
                    return l.tf("pet.statusOffSpace", name)
                }
                return l.tf("pet.statusAttached", name)
            }
            return l.t("pet.statusFree")
        }()

        let statusItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        statusItem.image = NSImage(
            systemSymbolName: perception.isAttached ? "eye.fill" : "sparkles",
            accessibilityDescription: nil
        )
        items.append(statusItem)

        // Instant snap / switch to frontmost external app (e.g. WeChat).
        if let frontCandidate = externalFrontCandidate(appState: appState),
           frontCandidate.windowID != perception.attachedWindowIDValue {
            let appLabel = frontCandidate.context.appName.isEmpty
                ? frontCandidate.context.sourceLabel
                : frontCandidate.context.appName
            let snapItem = NSMenuItem(
                title: l.tf("pet.snapToWindow", appLabel),
                action: #selector(quickSummonFrontAction(_:)),
                keyEquivalent: ""
            )
            snapItem.target = self
            snapItem.representedObject = Int(frontCandidate.windowID)
            snapItem.image = NSImage(
                systemSymbolName: "arrow.right.circle.fill",
                accessibilityDescription: nil
            )
            items.append(snapItem)
        }

        // Quick window picker submenu.
        let switchMenuItem = NSMenuItem(
            title: l.t("pet.switchWindowMenu"),
            action: nil,
            keyEquivalent: ""
        )
        switchMenuItem.image = NSImage(
            systemSymbolName: "macwindow.on.rectangle",
            accessibilityDescription: nil
        )
        let sub = NSMenu()
        populateQuickAttachSubmenu(sub, appState: appState, focusTarget: true)
        switchMenuItem.submenu = sub
        items.append(switchMenuItem)

        // Focus currently watched window (useful from Main Window / Menu Bar when lost).
        if perception.isAttached, let att = perception.attached {
            let appLabel = att.appName.isEmpty ? att.sourceLabel : att.appName
            let focusItem = NSMenuItem(
                title: l.tf("pet.focusAttached", appLabel),
                action: #selector(focusAttachedWindowAction),
                keyEquivalent: ""
            )
            focusItem.target = self
            focusItem.image = NSImage(
                systemSymbolName: "arrow.up.forward.app",
                accessibilityDescription: nil
            )
            items.append(focusItem)
        }

        // Recall back to visible free mode beside Resona / current screen.
        let recallTitle = perception.isAttached
            ? l.t("pet.detachAndRecall")
            : l.t("pet.recallToSide")
        let recallItem = NSMenuItem(
            title: recallTitle,
            action: #selector(recallPetAction(_:)),
            keyEquivalent: ""
        )
        recallItem.target = self
        recallItem.representedObject = (surface == .sidebar)
        recallItem.image = NSImage(
            systemSymbolName: "location.viewfinder",
            accessibilityDescription: nil
        )
        items.append(recallItem)

        if surface == .sidebar {
            let askItem = NSMenuItem(
                title: l.tf("askPet.title", appState.voice.petName),
                action: #selector(toggleAskPetFromMenuAction),
                keyEquivalent: ""
            )
            askItem.target = self
            askItem.isEnabled = appState.intelligence.isConfigured
            askItem.image = NSImage(
                systemSymbolName: "bubble.left.and.text.bubble.right",
                accessibilityDescription: nil
            )
            items.append(askItem)

            let visibilityItem = NSMenuItem(
                title: appState.settings.showOctopusPet
                    ? l.t("pet.hideFromScreen")
                    : l.t("pet.showOnScreen"),
                action: #selector(togglePetVisibilityAction),
                keyEquivalent: ""
            )
            visibilityItem.target = self
            visibilityItem.image = NSImage(
                systemSymbolName: appState.settings.showOctopusPet ? "eye.slash" : "eye",
                accessibilityDescription: nil
            )
            items.append(visibilityItem)
        }

        return items
    }

    func buildDockMenu(appState: AppState) -> NSMenu {
        let l = appState.settings.l10n
        let menu = NSMenu()
        for item in buildPetQuickControlItems(appState: appState, surface: .dock) {
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let openItem = NSMenuItem(
            title: l.t("pet.openMain"),
            action: #selector(openMainFromMenuAction),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)
        return menu
    }

    func showSidebarQuickMenu(from anchorView: NSView, appState: AppState) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in buildPetQuickControlItems(appState: appState, surface: .sidebar) {
            menu.addItem(item)
        }
        let point = NSPoint(x: 0, y: anchorView.bounds.minY - 4)
        menu.popUp(positioning: nil, at: point, in: anchorView)
    }

    // MARK: - Objective-C Menu Actions

    @objc private func quickSummonFrontAction(_ sender: NSMenuItem) {
        guard let appState else { return }
        if let winID = sender.representedObject as? Int,
           let candidate = appState.perception.candidates().first(where: { Int($0.windowID) == winID }) {
            attachProgrammatically(to: candidate, appState: appState, focusTarget: true)
            return
        }
        _ = summonToExternalForegroundWindow(appState: appState, focusTarget: true)
    }

    @objc private func switchToCandidateAction(_ sender: NSMenuItem) {
        switchToCandidate(sender, focusTarget: false)
    }

    @objc private func switchToCandidateAndFocusAction(_ sender: NSMenuItem) {
        switchToCandidate(sender, focusTarget: true)
    }

    private func switchToCandidate(_ sender: NSMenuItem, focusTarget: Bool) {
        guard let appState,
              let winID = sender.representedObject as? Int,
              let candidate = appState.perception.candidates().first(where: { Int($0.windowID) == winID })
        else { return }
        attachProgrammatically(to: candidate, appState: appState, focusTarget: focusTarget)
    }

    @objc private func recallPetAction(_ sender: NSMenuItem) {
        guard let appState else { return }
        let nearMain = (sender.representedObject as? Bool) ?? true
        recallPetToUser(appState: appState, nearMainWindow: nearMain)
    }

    @objc private func focusAttachedWindowAction() {
        guard let appState else { return }
        focusAttachedWindow(appState: appState)
    }

    @objc private func toggleAskPetFromMenuAction() {
        guard let appState else { return }
        guard ensurePetVisibleForAction(appState: appState) else { return }
        toggleChat(appState: appState)
    }

    @objc private func togglePetVisibilityAction() {
        guard let appState else { return }
        appState.settings.showOctopusPet.toggle()
        updateVisibility(appState: appState)
    }

    @objc private func openMainFromMenuAction() {
        openMainWindow()
    }

    // MARK: - Helpers

    private func executeSummonDecision(
        _ decision: PetSummonDecision,
        appState: AppState,
        focusTarget: Bool
    ) {
        switch decision {
        case .recallToApp:
            recallPetToUser(appState: appState, nearMainWindow: true)
        case .recallFree:
            recallPetToUser(appState: appState, nearMainWindow: false)
        case .toggleChatOnCurrent:
            if appState.perception.attachedOffSpace {
                appState.perception.noteAppActivated()
                restoreAttachedPanelsFromOffSpace(appState: appState)
            }
            if appState.intelligence.isConfigured {
                toggleChat(appState: appState)
            } else {
                motion.pokeCount += 1
            }
        case .attachTo(let win):
            attachProgrammatically(to: win, appState: appState, focusTarget: focusTarget)
        }
    }

    private func ensurePetVisibleForAction(appState: AppState) -> Bool {
        guard appState.settings.hasCompletedOnboarding else { return false }
        if !appState.settings.showOctopusPet {
            appState.settings.showOctopusPet = true
        }
        updateVisibility(appState: appState)
        return panel != nil
    }

    private func recallDestinationOrigin(nearMainWindow: Bool) -> NSPoint {
        if nearMainWindow,
           let mainWin = NSApp.windows.first(where: {
               $0.identifier?.rawValue == "resona-main"
                   && $0.isVisible
                   && !$0.isMiniaturized
           }) {
            let desired = NSPoint(
                x: mainWin.frame.maxX - Self.panelWidth * 0.72,
                y: mainWin.frame.maxY - Self.panelHeight * 0.30
            )
            return clampedOrigin(desired)
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let desired = NSPoint(
                x: visible.maxX - Self.panelWidth - 18,
                y: visible.maxY - Self.panelHeight - 16
            )
            return clampedOrigin(desired)
        }
        return clampedOrigin(NSPoint(x: 800, y: 500))
    }

    private func raiseAXWindow(pid: Int32, appKitFrame: PetRect) {
        guard AXIsProcessTrusted() else { return }
        let primaryH = AXWindowHelper.primaryScreenHeight
        let cgY = primaryH > 0
            ? (primaryH - appKitFrame.origin.y - appKitFrame.size.height)
            : appKitFrame.origin.y
        let cgFrame = CGRect(
            x: appKitFrame.origin.x,
            y: cgY,
            width: appKitFrame.size.width,
            height: appKitFrame.size.height
        )
        if let axWin = AXWindowHelper.locateWindowCG(pid: pid, expectedCGFrame: cgFrame, maxDistance: 160) {
            _ = AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        }
    }
}

enum PetQuickMenuSurface {
    case menuBar
    case dock
    case sidebar
}
