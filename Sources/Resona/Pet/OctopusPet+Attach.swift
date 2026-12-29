import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Panel levels / attach stacking
    //
    // Attached, pet + border (+ watching chip) sit at .normal
    // level ordered immediately above the target window
    // (AttachStackPolicy, Tako's keepAbove): a window in front
    // of the target covers them, bringing the target forward
    // restores them on top of it, and nothing stamps over a
    // newly opened window. Free or carried, the pet returns to
    // above-the-menu-bar so it can hug the top edge.

    static func level(for kind: AttachPanelLevel) -> NSWindow.Level {
        switch kind {
        case .freeTop:
            // One step above the menu bar (mainMenu = 24;
            // .floating = 3 draws *under* it).
            return NSWindow.Level(
                rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        case .attachedFront:
            return NSWindow.Level(
                rawValue: NSWindow.Level.normal.rawValue + 1)
        case .attachedNormal:
            return .normal
        case .floating:
            return .floating
        }
    }

    var usesMultiScreenSpaces: Bool {
        NSScreen.screens.count > 1 && NSScreen.screensHaveSeparateSpaces
    }

    func resolvedAttachedLevelKind(appState: AppState) -> AttachPanelLevel {
        guard appState.perception.isAttached,
              !isDragging,
              let targetID = appState.perception.attachedWindowIDValue
        else { return .attachedNormal }
        // Only elevate 1pt above .normal while the attached app itself (or Resona's
        // key attached chat drawer) owns focus; once the user switches to any other
        // app/window, drop immediately to .attachedNormal so newly focused windows
        // cleanly cover the pet, border, chat, and sprouted bubbles.
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let chatFocused = NSApp.isActive && chatOpen && (chatPanel?.isKeyWindow == true)
        if frontPID != appState.perception.attachedPID && !chatFocused {
            return .attachedNormal
        }
        var ownIDs: Set<Int> = []
        if let n = panel?.windowNumber { ownIDs.insert(n) }
        if let n = borderPanel?.windowNumber { ownIDs.insert(n) }
        if let n = auxPanel?.windowNumber { ownIDs.insert(n) }
        if let n = chatPanel?.windowNumber { ownIDs.insert(n) }
        let primaryH = AXWindowHelper.primaryScreenHeight
        func toCGRect(_ appKitRect: CGRect) -> CGRect {
            let cgY = primaryH > 0 ? (primaryH - appKitRect.origin.y - appKitRect.size.height) : appKitRect.origin.y
            return CGRect(x: appKitRect.origin.x, y: cgY, width: appKitRect.size.width, height: appKitRect.size.height)
        }
        var checkCGFrame: CGRect? = appState.perception.attachedWindowFrame.map { wf in
            toCGRect(CGRect(x: wf.origin.x, y: wf.origin.y, width: wf.size.width, height: wf.size.height))
        }
        if let base = checkCGFrame {
            var expanded = base
            if let aux = auxPanel, aux.isVisible, auxIsStacked(kind: auxKind, attached: true) {
                expanded = expanded.union(toCGRect(aux.frame))
            }
            if let pet = panel, pet.isVisible {
                expanded = expanded.union(toCGRect(pet.frame))
            }
            if chatOpen, let chat = chatPanel, chat.isVisible {
                expanded = expanded.union(toCGRect(chat.frame))
            }
            // Keep cross-screen occlusion scoped to the host display's bounds so
            // windows on a neighboring monitor touching the transparent margin
            // never cause false occlusion level flips across the seam.
            if let wf = appState.perception.attachedWindowFrame {
                let bestHost = PresentationGeometry.bestScreen(
                    for: wf, in: NSScreen.screens.map { $0.frame.petRect }
                )
                if let host = bestHost {
                    let hostCG = toCGRect(NSRect(
                        x: host.minX, y: host.minY,
                        width: host.size.width, height: host.size.height
                    ))
                    let clipped = expanded.intersection(hostCG)
                    if !clipped.isNull, clipped.width > 1, clipped.height > 1 {
                        expanded = clipped
                    } else {
                        expanded = base
                    }
                }
            }
            checkCGFrame = expanded
        }
        let zOrder = appState.perception.service.zOrderAbove(
            windowID: targetID,
            intersectingCGFrame: checkCGFrame,
            ownWindowIDs: ownIDs,
            excludingSamePID: appState.perception.attachedPID
        ) + [Int(targetID)]
        let occluded = zOrder.contains { $0 != Int(targetID) && !ownIDs.contains($0) }
        return occluded ? .attachedNormal : .attachedFront
    }

    func auxStackAnchorWindowNumber(appState: AppState) -> Int? {
        if !isDragging, panel?.isVisible == true {
            return panel?.windowNumber
        }
        if borderPanel?.isVisible == true {
            return borderPanel?.windowNumber
        }
        if chatOpen, chatPanel?.isVisible == true {
            return chatPanel?.windowNumber
        }
        return appState.perception.attachedWindowIDValue.map { Int($0) }
    }

    /// Aux kinds that belong to the attachment stack (ordered
    /// above the pet) vs transient alerts that float.
    func auxIsStacked(kind: PetAuxKind,
                              attached: Bool) -> Bool {
        attached && (kind == .chipWatching || kind == .chipNotice
                         || kind == .replyBubble || kind == .bubble)
    }

    /// Map the pure panel-behaviour policy to AppKit flags.
    /// Every pet panel is transient + ignoresCycle (hidden in
    /// Mission Control, out of Cmd-` cycling) at every level —
    /// see AttachPanelBehaviorPolicy for the jumping root
    /// cause this fixes.
    static func collectionBehavior(joinsAllSpaces: Bool)
        -> NSWindow.CollectionBehavior {
        let policy = AttachPanelBehaviorPolicy.behavior(
            joinsAllSpaces: joinsAllSpaces)
        var behavior: NSWindow.CollectionBehavior = []
        if policy.joinsAllSpaces { behavior.insert(.canJoinAllSpaces) }
        if policy.transient { behavior.insert(.transient) }
        if policy.ignoresCycle { behavior.insert(.ignoresCycle) }
        if policy.fullScreenAuxiliary {
            behavior.insert(.fullScreenAuxiliary)
        }
        return behavior
    }

    func screenID(for rect: NSRect) -> NSNumber? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let petRect = rect.petRect
        guard let best = PresentationGeometry.bestScreen(
            for: petRect, in: screens.map { $0.frame.petRect }),
            let match = screens.first(where: { $0.frame.petRect == best })
        else { return nil }
        return match.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    func movePanelToActiveSpace(_ targetPanel: NSPanel) {
        let restore = targetPanel.collectionBehavior
        targetPanel.collectionBehavior = [
            .moveToActiveSpace, .transient,
            .ignoresCycle, .fullScreenAuxiliary]
        targetPanel.orderFrontRegardless()
        targetPanel.collectionBehavior = restore
    }

    func isSeamStraddling(appState: AppState) -> Bool {
        let screens = NSScreen.screens.map { $0.frame.petRect }
        guard screens.count > 1 else { return false }
        if let pet = panel, pet.isVisible,
           AttachLevelPolicy.frameStraddlesScreenSeam(pet.frame.petRect, screens: screens) {
            return true
        }
        if let wf = appState.perception.attachedWindowFrame,
           AttachLevelPolicy.frameStraddlesScreenSeam(wf, screens: screens) {
            return true
        }
        if let bp = borderPanel, bp.isVisible,
           AttachLevelPolicy.frameStraddlesScreenSeam(bp.frame.petRect, screens: screens) {
            return true
        }
        if let ap = auxPanel, ap.isVisible,
           auxIsStacked(kind: auxKind, attached: true),
           AttachLevelPolicy.frameStraddlesScreenSeam(ap.frame.petRect, screens: screens) {
            return true
        }
        if chatOpen, let cp = chatPanel, cp.isVisible,
           AttachLevelPolicy.frameStraddlesScreenSeam(cp.frame.petRect, screens: screens) {
            return true
        }
        return false
    }

    func applyPanelLevels(appState: AppState, forceLevelRefresh: Bool = true) {
        let attached = appState.perception.isAttached
        let attachedKind: AttachPanelLevel
        if attached && !isDragging {
            let now = Date()
            if forceLevelRefresh || stackCheckForced
                || now.timeIntervalSince(lastLevelCheckAt) >= 0.25 {
                lastLevelCheckAt = now
                cachedAttachedLevelKind = resolvedAttachedLevelKind(appState: appState)
            }
            attachedKind = cachedAttachedLevelKind
        } else {
            cachedAttachedLevelKind = .attachedNormal
            attachedKind = .attachedNormal
        }
        let seatedDesktopChat = !attached && petChatSeated && chatOpen
        let multiScreen = usesMultiScreenSpaces
        let straddlesSeam = attached ? isSeamStraddling(appState: appState) : false
        let petJoinsAll = AttachLevelPolicy.petJoinsAllSpaces(
            attached: attached,
            dragging: isDragging,
            crossScreenLatching: isCrossScreenLatching,
            multiScreenSeparateSpaces: multiScreen,
            straddlesDisplaySeam: straddlesSeam)
        let attachPanelsJoinAll = AttachLevelPolicy.petJoinsAllSpaces(
            attached: attached,
            dragging: isDragging,
            crossScreenLatching: isCrossScreenLatching,
            multiScreenSeparateSpaces: multiScreen,
            straddlesDisplaySeam: straddlesSeam)
        if let panel {
            let kind: AttachPanelLevel
            if attached && !isDragging {
                kind = attachedKind
            } else if seatedDesktopChat && !isDragging {
                kind = .attachedNormal
            } else {
                kind = .freeTop
            }
            let level = Self.level(for: kind)
            if panel.level != level { panel.level = level }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: petJoinsAll)
            if panel.collectionBehavior != behavior {
                panel.collectionBehavior = behavior
            }
        }
        if let borderPanel {
            let level = Self.level(for: attachedKind)
            if borderPanel.level != level {
                borderPanel.level = level
            }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: attachPanelsJoinAll)
            if borderPanel.collectionBehavior != behavior {
                borderPanel.collectionBehavior = behavior
            }
        }
        if let auxPanel {
            let stacked = auxIsStacked(kind: auxKind,
                                       attached: attached)
            let level = Self.level(
                for: stacked ? attachedKind : .floating)
            if auxPanel.level != level { auxPanel.level = level }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: attachPanelsJoinAll || !stacked)
            if auxPanel.collectionBehavior != behavior {
                auxPanel.collectionBehavior = behavior
            }
        }
        if let chatPanel {
            // Unattached desktop chat sits at normal desktop level (Tako SidePanel);
            // attached chat shares the target's attachment level & Space (or joins all
            // across separate-Space multi-display setups, gated by offSpace visibility).
            let level = Self.level(
                for: attached ? attachedKind : .attachedNormal)
            if chatPanel.level != level {
                chatPanel.level = level
            }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: attachPanelsJoinAll)
            if chatPanel.collectionBehavior != behavior {
                chatPanel.collectionBehavior = behavior
            }
        }
    }

    func hideAttachedPanelsForOffSpace() {
        if borderPanel?.isVisible == true { borderPanel?.orderOut(nil) }
        if chatOpen, chatPanel?.isVisible == true { chatPanel?.orderOut(nil) }
        if auxPanel?.isVisible == true,
           auxIsStacked(kind: auxKind, attached: true) {
            auxPanel?.orderOut(nil)
        }
        if panel?.isVisible == true, !isDragging {
            panel?.orderOut(nil)
        }
    }

    func restoreAttachedPanelsFromOffSpace(appState: AppState) {
        guard appState.perception.isAttached,
              !appState.perception.attachedOffSpace else { return }
        lastOrderedFrontSignature = ""
        lastCommandedAttachOrigin = nil
        applyPanelLevels(appState: appState, forceLevelRefresh: true)
        if let panel, !panel.isVisible,
           appState.settings.showOctopusPet,
           appState.settings.hasCompletedOnboarding {
            panel.orderFront(nil)
            if let winID = appState.perception.attachedWindowIDValue {
                panel.order(.above, relativeTo: Int(winID))
            }
        }
        updateBorderPanel(appState: appState)
        if chatOpen, let chatPanel, !chatPanel.isVisible {
            chatPanel.orderFront(nil)
            if let winID = appState.perception.attachedWindowIDValue {
                chatPanel.order(.above, relativeTo: Int(winID))
            }
        }
        stackCheckForced = true
        updateAttachStack(appState: appState, now: Date())
    }

    /// Attach/detach flips levels at once post-mutation (not in `@Published`
    /// `willSet`), so a freshly freed pet never flashes behind a window and a
    /// freshly attached one immediately enters its stack cleanly.
    func observeAttach(appState: AppState) {
        guard !attachObserved else { return }
        attachObserved = true
        appState.perception.attachVisualDidChange
            .sink { [weak self, weak appState] currentWindowID in
                guard let self, let appState else { return }
                let windowChanged = currentWindowID != self.lastCeremonyWindowID

                self.stackCheckForced = true
                if let currentWindowID {
                    guard windowChanged else { return }
                    self.lastCeremonyWindowID = currentWindowID
                    self.lastAttachedWindowFrame = nil
                    self.lastCommandedAttachOrigin = nil
                    self.lastLevelCheckAt = .distantPast
                    self.lastOrderedFrontSignature = ""
                    if let panel = self.panel,
                       let frame = appState.perception.attachedWindowFrame {
                        let winRect = NSRect(
                            x: frame.origin.x, y: frame.origin.y,
                            width: frame.size.width, height: frame.size.height)
                        self.isCrossScreenLatching = self.latchTo != nil
                            && self.screenID(for: panel.frame)
                                != self.screenID(for: winRect)
                    } else {
                        self.isCrossScreenLatching = false
                    }
                    self.applyPanelLevels(appState: appState, forceLevelRefresh: true)
                    let g = PetAttachCeremony.gripPoint(
                        edge: appState.perception.attachedEdge ?? .left,
                        along: appState.perception.attachedAlongRatio)
                    let grip = CGPoint(x: g.x, y: g.y)
                    self.borderView?.prepareCeremony(grip: grip)
                    // Attach ceremony (Tako Enchant): ink spreads
                    // from the grip, window picture jellies.
                    self.updateBorderPanel(appState: appState)
                    if let panel = self.panel,
                       appState.settings.showOctopusPet,
                       appState.settings.hasCompletedOnboarding {
                        if !panel.isVisible {
                            panel.orderFront(nil)
                        }
                        panel.order(.above, relativeTo: Int(currentWindowID))
                    }
                    self.updateAttachStack(appState: appState, now: Date())
                    // Ink spreads NOW, at the attach instant;
                    // the jelly picture joins when capture
                    // lands (still attached, still fresh).
                    self.borderView?.startCeremony(
                        grip: grip, image: nil, keepSeed: true)
                    Task { @MainActor [weak self, weak appState] in
                        let image = await appState?.perception
                            .captureAttachedImage()
                        guard let image, let self, let appState,
                              appState.perception.isAttached,
                              appState.perception.attachedWindowIDValue == currentWindowID
                        else { return }
                        self.borderView?.startJelly(image: image)
                    }
                } else {
                    self.lastCeremonyWindowID = nil
                    self.lastAttachedWindowFrame = nil
                    self.lastCommandedAttachOrigin = nil
                    self.lastLevelCheckAt = .distantPast
                    self.lastOrderedFrontSignature = ""
                    self.cachedAttachedLevelKind = .attachedNormal
                    self.isCrossScreenLatching = false
                    self.lastBorderScreenNumber = nil
                    self.applyPanelLevels(appState: appState, forceLevelRefresh: true)
                    self.borderPeelUntil = Date()
                        .addingTimeInterval(0.34)
                    self.borderView?.peel()
                    self.dragStrain.reset()
                    self.strainFrame = nil
                    self.makeRoom.moveBack()
                }
                if self.chatOpen {
                    self.handleAttachChangedWhileChatOpen(appState: appState)
                }
                if !appState.perception.isAttached,
                   !self.petChatSeated,
                   appState.settings.showOctopusPet,
                   appState.settings.hasCompletedOnboarding {
                    self.panel?.orderFrontRegardless()
                }
                self.ensureTickRate()
            }
            .store(in: &cancellables)
    }

    /// Re-assert border/pet/chip adjacency above the target
    /// when the z-order says they slipped (target brought
    /// forward, app switched). Checked every frame while a
    /// button is down or just changed, else at
    /// AttachFollowPolicy.stackCheckInterval (Tako's cadence).
    func updateAttachStack(appState: AppState, now: Date) {
        // Suspended on another Space: never order panels
        // relative to a window on a different desktop — that is
        // what dragged the pet onto the switched-to Space. The
        // forced flag survives until switch-back re-asserts.
        // While the frame gate holds (Mission Control /
        // transition), ordering panels relative to a
        // transformed thumbnail is what re-laid-out the
        // Mission Control cards and made the pet jump.
        guard appState.perception.isAttached,
              !appState.perception.attachedOffSpace,
              !appState.perception.followHeld,
              let targetID = appState.perception.attachedWindowIDValue
        else { return }
        let busy = wasPressed || now < stackBusyUntil
        guard stackCheckForced || busy
                || now.timeIntervalSince(lastStackCheckAt)
                    >= AttachFollowPolicy.stackCheckInterval
        else { return }
        stackCheckForced = false
        lastStackCheckAt = now

        let attachedKind = resolvedAttachedLevelKind(appState: appState)
        cachedAttachedLevelKind = attachedKind
        lastLevelCheckAt = now
        if !isDragging,
           let panel, !panel.isVisible,
           appState.settings.showOctopusPet,
           appState.settings.hasCompletedOnboarding {
            panel.orderFront(nil)
            let under = borderPanel?.isVisible == true
                ? borderPanel!.windowNumber
                : Int(targetID)
            panel.order(.above, relativeTo: under)
        }
        applyPanelLevels(appState: appState, forceLevelRefresh: false)
        let borderID = (borderPanel?.isVisible == true)
            ? borderPanel?.windowNumber : nil
        let petID = (!isDragging && panel?.isVisible == true)
            ? panel?.windowNumber : nil
        let auxID = (auxPanel?.isVisible == true
                     && auxIsStacked(kind: auxKind, attached: true))
            ? auxPanel?.windowNumber : nil
        let chatBaseID = (chatOpen && chatPanel?.isVisible == true) ? chatPanel?.windowNumber : nil

        if attachedKind == .attachedFront {
            // At `.normal + 1`, attached panels already sit above the layer-0 target in WindowServer.
            // Only re-assert internal relative order (`target -> chat -> border -> pet -> aux`)
            // when stack membership or level transitions, preventing 120Hz `order(.above)` churn.
            let frontSig = "\(targetID)-\(chatBaseID ?? -1)-\(borderID ?? -1)-\(petID ?? -1)-\(auxID ?? -1)"
            guard frontSig != lastOrderedFrontSignature else { return }
            lastOrderedFrontSignature = frontSig
            if let chatPanel, chatPanel.isVisible {
                chatPanel.order(.above, relativeTo: Int(targetID))
                if borderPanel?.isVisible == true {
                    borderPanel?.order(.above, relativeTo: chatPanel.windowNumber)
                }
                if !isDragging, panel?.isVisible == true {
                    let petUnder = borderPanel?.isVisible == true
                        ? borderPanel!.windowNumber
                        : chatPanel.windowNumber
                    panel?.order(.above, relativeTo: petUnder)
                }
            } else if borderPanel?.isVisible == true,
                      !isDragging, panel?.isVisible == true,
                      let borderID {
                borderPanel?.order(.above, relativeTo: Int(targetID))
                panel?.order(.above, relativeTo: borderID)
            } else if !isDragging, panel?.isVisible == true {
                panel?.order(.above, relativeTo: Int(targetID))
            }
            if auxPanel?.isVisible == true,
               auxIsStacked(kind: auxKind, attached: true),
               let anchor = (!isDragging && panel?.isVisible == true)
                    ? panel?.windowNumber : borderPanel?.windowNumber {
                auxPanel?.order(.above, relativeTo: anchor)
            }
            return
        }

        lastOrderedFrontSignature = ""
        guard let zOrder = appState.perception.attachedZOrder()
        else { return }
        var chatReordered = false
        if let chatPanel, let chatID = chatBaseID {
            let ci = zOrder.firstIndex(of: chatID)
            let ti = zOrder.firstIndex(of: Int(targetID))
            if !(ci != nil && ti != nil && ci! < ti!) {
                chatPanel.order(.above, relativeTo: Int(targetID))
                chatReordered = true
            }
        }
        let baseAnchor = chatBaseID ?? Int(targetID)
        let borderAnchor = baseAnchor
        let petAnchor = borderID ?? baseAnchor
        let auxAnchor = petID ?? borderID ?? baseAnchor
        let orders: [AttachStackOrder] = chatReordered
            ? [.borderAboveTarget, .petAboveBorderOrTarget, .auxAbovePetOrBorderOrTarget]
            : AttachStackPolicy.orders(
                zOrderFrontToBack: zOrder, target: baseAnchor,
                border: borderID, pet: petID, aux: auxID)
        for order in orders {
            switch order {
            case .borderAboveTarget:
                borderPanel?.order(.above, relativeTo: borderAnchor)
            case .petAboveBorderOrTarget:
                panel?.order(.above, relativeTo: petAnchor)
            case .auxAbovePetOrBorderOrTarget:
                auxPanel?.order(.above, relativeTo: auxAnchor)
            }
        }
    }

    /// Global mouse-down while attached, on the main thread
    /// (see the monitor installation): wake the stack keeper
    /// synchronously in the event beat.
    @objc func globalMouseDownOnMain() {
        guard let appState, appState.perception.isAttached
        else { return }
        let now = Date()
        attachBusyUntil = now.addingTimeInterval(
            AttachFollowPolicy.busyTail)
        let attachedKind = resolvedAttachedLevelKind(appState: appState)
        cachedAttachedLevelKind = attachedKind
        lastLevelCheckAt = now
        applyPanelLevels(appState: appState, forceLevelRefresh: false)
        if attachedKind == .attachedNormal {
            stackBusyUntil = now.addingTimeInterval(
                AttachFollowPolicy.stackBusyTail)
            stackCheckForced = true
            updateAttachStack(appState: appState, now: now)
            ensureStackDisplayLink()
        }
        ensureTickRate()
    }

    /// Start the per-frame stack keeper while a press or its
    /// tail may reorder the attached stack (Tako's
    /// keepStacked cadence). The link is created from the pet
    /// panel's content view so it follows that display, runs
    /// at display rate, and invalidates itself once the tail
    /// expires with no button down — idle cost is zero, and
    /// the relaxed 0.4 s tick check remains the backstop.
    func ensureStackDisplayLink() {
        guard stackDisplayLink == nil,
              appState?.perception.isAttached == true,
              let view = panel?.contentView else { return }
        let link = view.displayLink(
            target: self, selector: #selector(stackFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        stackDisplayLink = link
    }

    @objc private func stackFrame(_ link: CADisplayLink) {
        // Display-link callbacks land on the main runloop,
        // before the frame composites: re-ordering here is
        // what keeps the click-raised target from ever
        // showing above the pet for a frame.
        // No MainActor.assumeIsolated: v0.14.10 crashed in
        // swift_task_isMainExecutor (EXC_BAD_ACCESS 0x1e)
        // from the tick timer's assumeIsolated closure. This
        // @objc entry on the @MainActor controller, invoked
        // by the runloop on the main thread, needs no
        // executor assertion at all.
        guard let appState, appState.perception.isAttached
        else {
            link.invalidate()
            if stackDisplayLink === link {
                stackDisplayLink = nil
            }
            return
        }
        let now = Date()
        let pressed = NSEvent.pressedMouseButtons != 0
        if pressed != wasPressed {
            wasPressed = pressed
            stackBusyUntil = now.addingTimeInterval(
                AttachFollowPolicy.stackBusyTail)
            // The tick keys its own press-change handling
            // off wasPressed; seeing the change here first
            // must not starve the follow cadence.
            attachBusyUntil = now.addingTimeInterval(
                AttachFollowPolicy.busyTail)
            ensureTickRate()
        }
        stackCheckForced = true
        updateAttachStack(appState: appState, now: now)
        if !pressed, now >= stackBusyUntil {
            link.invalidate()
            if stackDisplayLink === link {
                stackDisplayLink = nil
            }
        }
    }

    func saveCurrentOrigin() {
        guard let panel else { return }
        saveOrigin(panel.frame.origin)
    }

}
