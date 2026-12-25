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
        case .attachedNormal:
            return .normal
        case .floating:
            return .floating
        }
    }

    /// Aux kinds that belong to the attachment stack (ordered
    /// above the pet) vs transient alerts that float.
    func auxIsStacked(kind: PetAuxKind,
                              attached: Bool) -> Bool {
        attached && (kind == .chipWatching || kind == .chipNotice
                         || kind == .replyBubble)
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

    func applyPanelLevels(appState: AppState) {
        let attached = appState.perception.isAttached
        if let panel {
            let kind = AttachLevelPolicy.petLevel(
                attached: attached, dragging: isDragging)
            let level = Self.level(for: kind)
            if panel.level != level { panel.level = level }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: AttachLevelPolicy.petJoinsAllSpaces(
                    attached: attached, dragging: isDragging))
            if panel.collectionBehavior != behavior {
                panel.collectionBehavior = behavior
            }
        }
        if let borderPanel {
            // The border only exists while attached: always
            // ordinary level, stacked above the target.
            if borderPanel.level != .normal {
                borderPanel.level = .normal
            }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: false)
            if borderPanel.collectionBehavior != behavior {
                borderPanel.collectionBehavior = behavior
            }
        }
        if let auxPanel {
            let stacked = auxIsStacked(kind: auxKind,
                                       attached: attached)
            let level = Self.level(
                for: stacked ? .attachedNormal : .floating)
            if auxPanel.level != level { auxPanel.level = level }
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: !stacked)
            if auxPanel.collectionBehavior != behavior {
                auxPanel.collectionBehavior = behavior
            }
        }
        if let chatPanel {
            // The chat sits beside the pet: attached, it belongs
            // to the target's Space like the pet (switching
            // desktops hides/restores it with the attachment
            // instead of leaving it floating beside an invisible
            // pet); free, it joins all Spaces with the pet.
            let behavior = Self.collectionBehavior(
                joinsAllSpaces: AttachLevelPolicy.petJoinsAllSpaces(
                    attached: attached, dragging: isDragging))
            if chatPanel.collectionBehavior != behavior {
                chatPanel.collectionBehavior = behavior
            }
        }
    }

    /// Attach/detach flips levels at once (not next tick), so a
    /// freshly freed pet never flashes behind a window and a
    /// freshly attached one never stamps over the front window.
    func observeAttach(appState: AppState) {
        guard !attachObserved else { return }
        attachObserved = true
        appState.perception.$attached
            .dropFirst()
            .sink { [weak self, weak appState] _ in
                guard let self, let appState else { return }
                self.stackCheckForced = true
                self.lastAttachedWindowFrame = nil
                self.applyPanelLevels(appState: appState)
                // Attach ceremony (Tako Enchant): ink spreads
                // from the grip, window picture jellies.
                if appState.perception.isAttached {
                    self.updateBorderPanel(appState: appState)
                    let g = PetAttachCeremony.gripPoint(
                        edge: appState.perception.attachedEdge ?? .left,
                        along: appState.perception.attachedAlongRatio)
                    let grip = CGPoint(x: g.x, y: g.y)
                    // Ink spreads NOW, at the attach instant;
                    // the jelly picture joins when capture
                    // lands (still attached, still fresh).
                    self.borderView?.startCeremony(
                        grip: grip, image: nil)
                    Task { @MainActor [weak self, weak appState] in
                        let image = await appState?.perception
                            .captureAttachedImage()
                        guard let image, let self, let appState,
                              appState.perception.isAttached
                        else { return }
                        self.borderView?.startJelly(image: image)
                    }
                } else {
                    self.borderPeelUntil = Date()
                        .addingTimeInterval(0.34)
                    self.borderView?.peel()
                    self.dragStrain.reset()
                    self.strainFrame = nil
                }
                if !appState.perception.isAttached,
                   self.panel?.isVisible == true {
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
        guard let zOrder = appState.perception.attachedZOrder()
        else { return }
        let borderID = (borderPanel?.isVisible == true)
            ? borderPanel?.windowNumber : nil
        let petID = (!isDragging && panel?.isVisible == true)
            ? panel?.windowNumber : nil
        let auxID = (auxPanel?.isVisible == true
                     && auxIsStacked(kind: auxKind, attached: true))
            ? auxPanel?.windowNumber : nil
        let orders = AttachStackPolicy.orders(
            zOrderFrontToBack: zOrder, target: Int(targetID),
            border: borderID, pet: petID, aux: auxID)
        // Anchors advance whether or not that panel needed
        // re-ordering: the pet belongs above the border even
        // when only the pet slipped.
        let borderAnchor = Int(targetID)
        let petAnchor = borderID ?? Int(targetID)
        let auxAnchor = petID ?? borderID ?? Int(targetID)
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
    @objc private func globalMouseDownOnMain() {
        guard let appState, appState.perception.isAttached
        else { return }
        let now = Date()
        stackBusyUntil = now.addingTimeInterval(
            AttachFollowPolicy.stackBusyTail)
        attachBusyUntil = now.addingTimeInterval(
            AttachFollowPolicy.busyTail)
        stackCheckForced = true
        updateAttachStack(appState: appState, now: now)
        ensureStackDisplayLink()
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


    /// The pet observes its own visibility preferences directly (no
    /// AppState forwarding since slice 5), so toggling the setting works
    /// even when no AppState state changes alongside it.
    func observeVisibility(appState: AppState) {
        guard !visibilityObserved else { return }
        visibilityObserved = true
        // @Published emits in willSet: reading the settings back
        // inside the sink would see the *old* values. Use the
        // tuple the publisher hands us (PR #7 review).
        appState.settings.$showOctopusPet
            .combineLatest(appState.settings.$hasCompletedOnboarding)
            .dropFirst()
            .sink { [weak self, weak appState] showPet, onboardingDone in
                guard let self, let appState else { return }
                self.updateVisibility(appState: appState, showPet: showPet,
                                      onboardingDone: onboardingDone)
            }
            .store(in: &cancellables)
    }

    func observeSettings(appState: AppState) {
        appState.settings.$petActivityLevel
            .sink { [weak self] raw in
                guard let self else { return }
                if PetActivityLevel.from(rawValue: raw) == .quiet {
                    self.machine.cancelAutonomy()
                    self.crawlTargetX = nil
                    self.behaviour = self.machine.state
                }
            }
            .store(in: &cancellables)
    }

    func observeScreenChanges() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reclampToScreens() }
        }
    }

    /// Space switches only get noted (store suspend/resume
    /// decision + settle timing + stack re-assert on return).
    /// Nothing is ordered, moved, or detached here: attached
    /// panels belong to the target's Space, so macOS itself
    /// hides them on switch-away and restores them in place on
    /// switch-back. Touching them mid-switch is what used to
    /// push the pet onto the other desktop and detach it.
    func observeSpaceChanges() {
        guard spaceObserver == nil else { return }
        spaceObserver = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastSpaceChangeAt = Date()
                    self.repinAttempted = false
                    self.stackCheckForced = true
                    // Display-rate follow through the landing:
                    // the window may still be settling (or the
                    // frame gate holding a transformed sample),
                    // and recovery must land in the same beat,
                    // not an idle-poll later.
                    let now = Date()
                    self.attachBusyUntil = now.addingTimeInterval(0.6)
                    self.stackBusyUntil = now.addingTimeInterval(0.6)
                    self.appState?.perception.noteActiveSpaceChanged()
                    self.ensureStackDisplayLink()
                    self.ensureTickRate()
                }
            }
        // Click inside the attached app: the press brings the
        // target window forward above pet/border. The first
        // fix re-asserted from this monitor inside a Task —
        // still flashing (Carlton, 2026-12-25), for two
        // reasons Tako's source makes plain:
        // 1. The Task hop defers past the frame in which the
        //    raised target first composites above the pet.
        // 2. The monitor can fire *before* the target app
        //    raises its window: the z-order still reads
        //    correct, the check no-ops, and the slip happens
        //    afterwards with nothing watching until the next
        //    (30 Hz, Task-hopped) tick.
        // Tako (Windows.swift keepAbove/keepStacked,
        // Controller.swift advance) does none of this: same
        // .normal level, no child window, no level bump — it
        // re-checks the stack synchronously in its
        // CADisplayLink frame callback on every frame while a
        // button is down or within the 0.5 s tail after a
        // press change, so the re-order is issued before that
        // frame composites. Mirror that: this monitor only
        // wakes the display-link keeper (synchronously, in
        // the event beat — global monitors deliver on the
        // main runloop, as Tako's own handler assumes) and
        // covers the already-raised case; the link does the
        // per-frame catching-up. Level stays .normal ordered
        // above the target, so a newly opened window still
        // covers pet+border with no trace — a level bump or
        // child-window trick would break that, and a child
        // window cannot parent to another app's window anyway.
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                // Synchronous in the event beat, without
                // MainActor.assumeIsolated (v0.14.10 crash in
                // swift_task_isMainExecutor): global monitors
                // deliver on the main runloop, and
                // performSelector(onMainThread:waitUntilDone:)
                // runs inline when already on the main thread.
                guard Thread.isMainThread, let self else { return }
                self.performSelector(
                    onMainThread: #selector(
                        OctopusPetController.globalMouseDownOnMain),
                    with: nil, waitUntilDone: true)
            }
        }
        // App activation (Cmd-Tab, clicking another window,
        // Mission Control exit onto a window): the target may
        // come forward or finish a switch animation — same
        // display-rate landing as a Space change. Without
        // this, follow/stack idled at 0.1 s / 0.4 s through
        // exactly the moment the owner was watching, which
        // read as the pet/border detaching around the switch.
        if appActivationObserver == nil {
            appActivationObserver = NSWorkspace.shared
                .notificationCenter.addObserver(
                    forName: NSWorkspace
                        .didActivateApplicationNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.appState?.perception
                                  .isAttached == true
                        else { return }
                        let now = Date()
                        self.attachBusyUntil =
                            now.addingTimeInterval(0.6)
                        self.stackBusyUntil =
                            now.addingTimeInterval(0.6)
                        self.stackCheckForced = true
                        self.appState?.perception
                            .noteAppActivated()
                        self.ensureStackDisplayLink()
                        self.ensureTickRate()
                    }
                }
        }
    }

    /// Display set changed (unplug/rearrange): never leave the pet
    /// stranded off-screen.
    func reclampToScreens() {
        // Suspended attachment: the follow poll owns the origin
        // again on switch-back; don't move the pet meanwhile.
        guard appState?.perception.attachedOffSpace != true,
              let panel, panel.isVisible else { return }
        let clamped = clampedOrigin(panel.frame.origin)
        if clamped != panel.frame.origin {
            panel.setFrameOrigin(clamped)
            physics.position = PetPoint(x: clamped.x, y: clamped.y)
            saveOrigin(clamped)
        }
    }
}
