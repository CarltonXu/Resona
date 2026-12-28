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
            let panel = PetUnconstrainedPanel(
                contentRect: NSRect(x: 0, y: 0,
                                    width: Self.panelWidth, height: Self.panelHeight),
                styleMask: [.nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = false
            // Tako's configure(): keeping hidesOnDeactivate = false
            // ensures clicking the attached app never flashes or hides
            // the pet/border/aux panels; non-floating avoids AppKit
            // interfering with .normal level & order(.above, relativeTo:).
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
        if !restoredLeftoverMakeRoom {
            restoredLeftoverMakeRoom = true
            makeRoom.restoreLeftoverOnLaunch()
        }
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
        motion.behaviour = machine.state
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
                    self.motion.behaviour = self.machine.state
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
                        guard let self, let appState = self.appState else { return }
                        if appState.perception.isAttached {
                            let now = Date()
                            self.attachBusyUntil =
                                now.addingTimeInterval(0.6)
                            self.stackBusyUntil =
                                now.addingTimeInterval(0.6)
                            self.stackCheckForced = true
                            appState.perception.noteAppActivated()
                            self.ensureStackDisplayLink()
                            self.ensureTickRate()
                        } else {
                            self.scheduleFollowActiveScreenIfNeeded(appState: appState)
                        }
                    }
                }
        }
    }

    private func scheduleFollowActiveScreenIfNeeded(appState: AppState) {
        followScreenWork?.cancel()
        followScreenWork = nil
        guard appState.settings.petFollowActiveScreen,
              appState.settings.showOctopusPet,
              appState.settings.hasCompletedOnboarding,
              NSScreen.screens.count > 1
        else { return }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      let appState = self.appState,
                      appState.settings.petFollowActiveScreen,
                      appState.settings.showOctopusPet,
                      !appState.perception.isAttached,
                      !self.isDragging,
                      !self.chatOpen,
                      let panel = self.panel
                else { return }

                let mouse = NSEvent.mouseLocation
                guard let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }),
                      let targetScreenNum = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                else { return }

                let currentScreenNum = self.screenID(for: panel.frame)
                guard currentScreenNum != targetScreenNum else { return }

                let visible = targetScreen.visibleFrame
                let dest = self.clampedOrigin(NSPoint(
                    x: visible.maxX - Self.panelWidth - 18,
                    y: visible.minY + 18
                ))
                let hopStart = NSPoint(x: dest.x, y: dest.y + 28)
                panel.setFrameOrigin(hopStart)
                self.latchFrom = hopStart
                self.latchTo = dest
                self.latchStart = Date()
                self.physics.position = PetPoint(x: dest.x, y: dest.y)
                self.physics.velocity = .zero
                self.physics.isResting = true
                if self.usesMultiScreenSpaces && !panel.isOnActiveSpace {
                    self.movePanelToActiveSpace(panel)
                }
                panel.orderFrontRegardless()
                self.saveOrigin(dest)
                self.ensureTickRate()
            }
        }
        followScreenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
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
}
