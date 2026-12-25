import AppKit
import Combine
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// Floating desktop pet ("Resona Assistant"), presentation slice
/// (blueprint §2.6/§5.3 slice 5). Owned by the composition root
/// (`AppState.pet`) and injected — no singleton. The pet only renders
/// store state and forwards commands; behaviour/physics/hit-test rules
/// live in PresentationCore and are unit-tested there.
///
/// Character (Carlton's pick "C"): indigo gradient octopus with a glowing
/// cyan resonance headphone ring as the state indicator, drawn
/// procedurally in SwiftUI Canvas — no image sprites. It can crawl and
/// perch on its own (bounded, never while recording; "quiet" activity
/// level disables crawling), be picked up and thrown with bounce and
/// landing squash, patted on the head, and fed files by drag-and-drop.
/// Transparent areas of the panel let clicks pass through; only the body
/// (and an open bubble) is interactive. Right-click (or Control-click)
/// opens the native NSMenu; double-click starts recording, and
/// double-clicking during a recording asks for confirmation instead of
/// stopping outright (accidental-stop guard). Attached to a window, the
/// pet and its monitoring border drop to ordinary window level and are
/// ordered immediately above that window (AttachStackPolicy), so other
/// windows cover them exactly as they cover the target; free, the pet
/// floats above the menu bar and can hug the top of the screen.
/// Switching Space suspends the attachment in place (panels stay on
/// the target's desktop, OCR pauses, switch-back resumes); only
/// close/minimize/hide detaches.
@MainActor
final class OctopusPetController: NSObject, ObservableObject,
    NSWindowDelegate, NSMenuDelegate {
    private var panel: NSPanel?
    /// Menu/confirm/bubble/chip panel, placed by PetAuxGeometry
    /// so it is fully on-screen and never covers the pet.
    private var auxPanel: NSPanel?
    /// Flowing monitoring border around the attached window.
    private var borderPanel: NSPanel?
    /// "问问它" chat panel beside the pet (fixed size, own
    /// panel so chips/bubbles never fight it for the aux slot).
    private var chatPanel: NSPanel?
    @Published private(set) var chatOpen = false
    /// Bumped to (re)focus the chat input without activating
    /// the app (nonactivating panel takes key status only).
    @Published private(set) var chatFocusSeq = 0
    private var borderView: AttachBorderView?
    private weak var appState: AppState?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var globalMouseMonitor: Any?
    /// Display-link stack keeper, alive only while a press (or
    /// its tail) may be reordering the attached stack — see
    /// ensureStackDisplayLink. Tako drives keepStacked from
    /// its CADisplayLink frame callback, synchronously, so
    /// the re-order lands in the same frame the click-raised
    /// target would first composite above the pet.
    private var stackDisplayLink: CADisplayLink?
    /// Last active-Space change, for AttachSpacePolicy settle
    /// timing (re-pin). The store keeps its own copy for the
    /// suspend/resume decision.
    private var lastSpaceChangeAt: Date?
    /// One panel re-pin attempt per Space switch
    /// (AttachSpacePolicy.shouldRepinPanels).
    private var repinAttempted = false

    @Published var isHovered = false
    @Published var isDragging = false
    /// Native menu (right-click / confirm-stop) is tracking.
    @Published var isMenuOpen = false
    @Published var isDropTargeted = false
    @Published var gazeOffset: CGSize = .zero
    @Published var dismissedSproutID: UUID?
    /// Double-click during recording opens this confirmation menu.
    /// Set only via requestConfirmStop(); auto-clears when the session
    /// ends and after ConfirmStopPolicy.timeout (PR #7 review: a stale
    /// menu must not stop the next recording).
    @Published private(set) var confirmStop = false
    private var confirmStopTask: Task<Void, Never>?
    @Published private(set) var behaviour: PetBehaviour = .idle
    @Published private(set) var squash: Double = 1
    @Published private(set) var tentacleLagX: Double = 0
    @Published private(set) var faceSlosh: CGSize = .zero
    @Published private(set) var tentacleOffsets: [Double] =
        Array(repeating: 0, count: PetTentacleField.count)
    @Published private(set) var crawlPhase: Double = 0
    @Published private(set) var isPatting = false
    @Published private(set) var peekActive = false
    /// Panel velocity / cursor offset / strand stretch for the goo
    /// view (leg streaming, arm reaching, strand thinning).
    @Published private(set) var petVelocity: CGSize = .zero
    @Published private(set) var cursorOffset: CGSize = .zero
    @Published private(set) var strandLengths: [Double] = []
    @Published private(set) var strandDirection: CGSize = .zero
    /// Event counters the goo view edge-detects (poke / pat /
    /// impact / drop reactions).
    @Published private(set) var pokeCount = 0
    @Published private(set) var patCount = 0
    @Published private(set) var impactCount = 0
    @Published private(set) var impactNormal: CGSize = .zero
    @Published private(set) var impactSpeed: Double = 0
    @Published private(set) var impactIsFloor = true
    @Published private(set) var dropCount = 0
    /// What the auxiliary panel currently shows (tick-driven).
    @Published private(set) var auxKind: PetAuxKind = .none
    @Published private(set) var auxSize: CGSize = CGSize(
        width: PetAuxContentSize.chip.width,
        height: PetAuxContentSize.chip.height)
    @Published private(set) var auxScrollable = false

    private var machine = PetBehaviourMachine()
    private var physics = PetPhysicsState(position: .zero, velocity: .zero)
    private var lagSpring = TentacleSpring()
    private var dragSpring: PetDragSpring?
    private var dragTargetOrigin: NSPoint?
    private var slosh = PetFaceSlosh()
    private var tentacleField = PetTentacleField()
    private var lastPanelVelocity: PetPoint = .zero
    private var lastPanelOrigin: NSPoint?
    private var latchFrom: NSPoint?
    private var latchTo: NSPoint?
    private var latchStart: Date?
    private var crawlStartX: Double = 0
    private var patDetector = HeadPatDetector()
    private var patUntil: Date = .distantPast
    private var crawlTargetX: Double?
    private var tickTimer: Timer?
    private var tickInterval: Double = 0
    private var lastTick: Date = Date()
    private var dragVelocity: PetPoint = .zero
    /// Magnetic pull toward the candidate snap spot while carried.
    private var dragSpringTarget: NSPoint?
    /// Anchor point on the held window's edge (screen coords),
    /// recorded when an attached pet is grabbed, for strand stretch.
    private var strandAnchor: NSPoint?
    private var strandDetached = false
    /// Window top the free pet stands on, if any.
    private var standingPlatform: PetPlatform?
    private var platformCache: [PetPlatform] = []
    private var lastPlatformQuery: Date = .distantPast
    private var lastStandingPoll: Date = .distantPast
    /// Splat hold after a hard wall/ceiling hit.
    private var splatUntil: Date?
    private var splatNormal: PetPoint = .zero
    /// Panel-origin y offset of the feet (sprite origin + stance).
    private static let feetOffset: Double = PetPanelGeometry.feetOffset
    private var hoverLatch = PetHoverLatch()
    /// Attach follow/stack cadence state (AttachFollowPolicy):
    /// display-rate while a button is down or the target just
    /// moved, relaxed otherwise.
    private var wasPressed = false
    private var stackBusyUntil: Date = .distantPast
    private var attachBusyUntil: Date = .distantPast
    private var lastStackCheckAt: Date = .distantPast
    private var stackCheckForced = true
    private var lastAttachedWindowFrame: PetRect?
    private var attachObserved = false
    /// Dragging the attached window: strand strain/lag and
    /// the shake/fling detach (AttachDragStrain, Tako).
    private var dragStrain = AttachDragStrain()
    private var strainFrame: PetRect?
    private var strainAt: Date?
    /// Peel animation hold: border stays up 0.34 s after
    /// detach while the ink runs back to the grip (Tako).
    private var borderPeelUntil: Date = .distantPast
    /// The sprite mouse catcher, for menu placement.
    weak var catcherView: NSView?

    private static let originKey = "octopusPetOriginV3"
    // Fixed tight panel (PetPanelGeometry): sprite centred, no
    // menu slab above it. Menu/bubble live in the aux panel.
    static let panelWidth: CGFloat = CGFloat(PetPanelGeometry.panelSize.width)
    static let panelHeight: CGFloat = CGFloat(PetPanelGeometry.panelSize.height)
    static let spriteWidth: CGFloat = CGFloat(PetPanelGeometry.spriteSize.width)
    static let spriteHeight: CGFloat = CGFloat(PetPanelGeometry.spriteSize.height)
    static let spriteBottomPadding: CGFloat = CGFloat(PetPanelGeometry.spriteOrigin.y)

    // MARK: Visibility / lifecycle

    func updateVisibility(appState: AppState) {
        updateVisibility(appState: appState,
                         showPet: appState.settings.showOctopusPet,
                         onboardingDone: appState.settings.hasCompletedOnboarding)
    }

    private func updateVisibility(appState: AppState, showPet: Bool,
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
    private func auxIsStacked(kind: PetAuxKind,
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

    private func applyPanelLevels(appState: AppState) {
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
    private func observeAttach(appState: AppState) {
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
    private func updateAttachStack(appState: AppState, now: Date) {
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
    private func ensureStackDisplayLink() {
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

    private var visibilityObserved = false

    /// The pet observes its own visibility preferences directly (no
    /// AppState forwarding since slice 5), so toggling the setting works
    /// even when no AppState state changes alongside it.
    private func observeVisibility(appState: AppState) {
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

    private func observeSettings(appState: AppState) {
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

    private func observeScreenChanges() {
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
    private func observeSpaceChanges() {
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

    // MARK: Geometry (rules in PresentationCore)

    /// Pet-body bounds per screen: full frame left/right/top,
    /// visible bottom above the Dock (PetPanelGeometry
    /// .mixedBounds) — the top hugs like the other sides.
    private func petScreens() -> [PetRect] {
        NSScreen.screens.map {
            PetPanelGeometry.mixedBounds(
                full: $0.frame.petRect,
                visible: $0.visibleFrame.petRect)
        }
    }

    /// Body-aware clamp: the drawn body stays inside the
    /// mixed bounds, the transparent panel margins may hang
    /// off the edge, so the pet can hug every side.
    private func clampedOrigin(_ origin: NSPoint) -> NSPoint {
        let screens = petScreens()
        let clamped = PetPanelGeometry.clampPanelOrigin(
            PetPoint(x: origin.x, y: origin.y), screens: screens)
        return NSPoint(x: clamped.x, y: clamped.y)
    }

    private func restoredOrigin() -> NSPoint {
        if let stored = UserDefaults.standard.string(forKey: Self.originKey) {
            let parts = stored.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                return clampedOrigin(NSPoint(x: parts[0], y: parts[1]))
            }
        }
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            return clampedOrigin(NSPoint(
                x: visible.maxX - Self.panelWidth - 16,
                y: visible.minY + 18))
        }
        return NSPoint(x: 800, y: 80)
    }

    private func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set("\(origin.x),\(origin.y)", forKey: Self.originKey)
    }

    /// Area the panel origin may occupy on the screen it currently
    /// overlaps most (physics floor/walls, crawl bounds).
    private func originBounds() -> PetRect? {
        guard let panel else { return nil }
        let screens = petScreens()
        let visual = PetRect(
            origin: PetPoint(
                x: panel.frame.origin.x + PetPanelGeometry.visualRect.origin.x,
                y: panel.frame.origin.y + PetPanelGeometry.visualRect.origin.y),
            size: PetPanelGeometry.visualRect.size)
        guard let screen = PresentationGeometry.bestScreen(
            for: visual, in: screens) else { return nil }
        return PetPanelGeometry.originBounds(screen: screen)
    }

    /// Sprite frame in panel coordinates (y-up, AppKit style).
    private func spriteFrame() -> NSRect {
        let peekOffset: CGFloat = peekActive
            ? CGFloat(PetPanelGeometry.peekOffset) : 0
        return NSRect(x: (Self.panelWidth - Self.spriteWidth) / 2 + peekOffset,
                      y: Self.spriteBottomPadding,
                      width: Self.spriteWidth, height: Self.spriteHeight)
    }

    /// Normalised sprite coordinates (0,0 top-left) for a screen point.
    private func normalizedSpritePoint(_ screenPoint: NSPoint) -> (x: Double, y: Double)? {
        guard let panel else { return nil }
        let frame = spriteFrame()
        let localX = screenPoint.x - panel.frame.origin.x - frame.origin.x
        let localY = screenPoint.y - panel.frame.origin.y - frame.origin.y
        return (Double(localX / Self.spriteWidth),
                1 - Double(localY / Self.spriteHeight))
    }

    // MARK: Interaction entry points (from the mouse catcher / menu)

    /// A click on the body is a poke, answered at once.
    /// Voice first: a click interrupts spoken replies and
    /// cancels an open command window (the spec's click
    /// interrupt/cancel), otherwise it pokes as before.
    func pressPet() {
        if let voice = appState?.voice {
            if voice.isCommandListening {
                voice.cancelVoiceInput()
                return
            }
            if voice.isSpeaking {
                voice.interruptSpeech()
                return
            }
        }
        pokeCount += 1
    }

    /// Long-press (0.45 s hold, no drag): click-voice. Single
    /// click poke, double-click record and drag are unchanged;
    /// the catcher suppresses the release click after a hold.
    func longPressPet() {
        appState?.voice.beginVoiceInput()
    }

    /// Wake phrase spotted: visible reaction (poke squash).
    func reactToWake() {
        pokeCount += 1
    }

    /// Open the 问问它 chat from voice (question route /
    /// "问问你" command); no-op when already open.
    func openChatFromVoice() {
        guard let appState, !chatOpen else { return }
        openChat(appState: appState)
    }

    func beginDrag() {
        peekActive = false
        latchFrom = nil; latchTo = nil; latchStart = nil
        splatUntil = nil
        standingPlatform = nil
        strandDetached = false
        strandLengths = []
        if let panel {
            dragSpring = PetDragSpring(
                position: PetPoint(x: panel.frame.origin.x,
                                   y: panel.frame.origin.y))
            dragTargetOrigin = panel.frame.origin
            dragSpringTarget = panel.frame.origin
            // Grabbed while attached: remember where the strands
            // anchor on the glass so they can stretch and snap.
            if let appState, appState.perception.isAttached,
               let edge = appState.perception.attachedEdge {
                let sprite = spriteScreenFrame(panel: panel)
                let anchor = AttachGeometry.anchorOffset(
                    edge: edge,
                    side: appState.perception.attachedSide,
                    spriteSize: sprite.size)
                switch edge {
                case .left, .right:
                    strandAnchor = NSPoint(
                        x: sprite.origin.x + anchor,
                        y: sprite.midY)
                case .top, .bottom:
                    strandAnchor = NSPoint(
                        x: sprite.midX,
                        y: sprite.origin.y + anchor)
                }
            } else {
                strandAnchor = nil
            }
        }
        machine.beginDrag()
        behaviour = machine.state
        isDragging = true
        isMenuOpen = false
        clearConfirmStop()
        dragVelocity = .zero
        ensureTickRate()
    }

    /// Catcher reports where the cursor wants the panel; the drag
    /// spring carries it there (lag + settle) in tick().
    func dragTarget(origin: NSPoint) {
        dragTargetOrigin = origin
    }

    func dragMoved(velocity: PetPoint) {
        dragVelocity = velocity
        petVelocity = CGSize(width: velocity.x, height: velocity.y)
        // Attach preview (blueprint §2.9): while carrying the pet,
        // show which window edge it would snap to on release. Judged
        // at the cursor's target origin, not the spring-lagged panel:
        // the chip must promise where release will actually attach.
        // Near an edge the body also leans into its place there, so
        // letting go feels like it was pulled in (Tako's magnet).
        if let appState, let panel {
            if let snap = appState.perception.previewSnap(
                spriteFrame: spriteScreenFrame(panel: panel,
                                               origin: dragTargetOrigin),
                ownPID: ProcessInfo.processInfo.processIdentifier,
                screens: petScreens()),
               let intended = dragTargetOrigin {
                let spot = panelOrigin(
                    forSpriteOrigin: snap.placement.spriteOrigin)
                let pull = AttachGeometry.magnetPull(
                    distance: snap.placement.distance)
                dragSpringTarget = NSPoint(
                    x: intended.x + (spot.x - intended.x) * pull,
                    y: intended.y + (spot.y - intended.y) * pull)
            } else {
                dragSpringTarget = dragTargetOrigin
            }
        }
        updateStrandStretch()
    }

    /// While an attached pet is pulled away, strand lengths grow;
    /// the goo view thins and snaps them one by one, and once
    /// every strand is past its limit the binding lets go.
    private func updateStrandStretch() {
        guard let anchor = strandAnchor, let panel,
              let intended = dragTargetOrigin else { return }
        let sprite = spriteScreenFrame(panel: panel, origin: intended)
        let body = PetPoint(x: sprite.midX, y: sprite.origin.y + 64)
        let toAnchor = PetPoint(x: anchor.x - body.x, y: anchor.y - body.y)
        let direction = toAnchor.unit
        strandDirection = CGSize(width: direction.x, height: direction.y)
        let along = direction.normal
        strandLengths = [-0.42, 0, 0.42].map { offset in
            let point = PetPoint(x: anchor.x + along.x * offset * 30,
                                 y: anchor.y + along.y * offset * 30)
            return hypot(point.x - body.x, point.y - body.y)
        }
        if !strandDetached,
           zip(strandLengths, GooStrands.snapLimits)
               .allSatisfy({ $0 > $1 + 36 }) {
            strandDetached = true
            strandAnchor = nil
            appState?.perception.detach(reason: .draggedAway)
        }
    }

    /// Sprite frame in screen coordinates (attach geometry works
    /// on the sprite, not the taller menu panel).
    private func spriteScreenFrame(panel: NSPanel,
                                   origin: NSPoint? = nil) -> PetRect {
        let frame = spriteFrame()
        let panelOrigin = origin ?? panel.frame.origin
        return PetRect(
            origin: PetPoint(x: panelOrigin.x + frame.origin.x,
                             y: panelOrigin.y + frame.origin.y),
            size: PetSize(width: Double(Self.spriteWidth),
                          height: Double(Self.spriteHeight)))
    }

    private func panelOrigin(forSpriteOrigin origin: PetPoint) -> NSPoint {
        NSPoint(x: origin.x - Double((Self.panelWidth - Self.spriteWidth) / 2),
                y: origin.y - Double(Self.spriteBottomPadding))
    }

    /// Release after a drag: a fast flick throws the pet (gravity, bounce,
    /// landing squash); a gentle placement stays where it was put.
    func endDrag() {
        isDragging = false
        guard let panel else {
            dragSpring = nil
            dragTargetOrigin = nil
            return
        }
        // Where the cursor meant to put the pet. The panel trails it
        // on the drag spring (up to ~0.1s of travel), so snap/place
        // decisions use the target; only a throw starts from the
        // panel's actual position, where the body visibly is.
        let intendedOrigin = dragTargetOrigin ?? panel.frame.origin
        let speed = hypot(dragVelocity.x, dragVelocity.y)
        physics.position = PetPoint(x: panel.frame.origin.x,
                                    y: panel.frame.origin.y)
        if speed > 520 {
            // Thrown away from the window = detach (explicit).
            appState?.perception.detach(reason: .draggedAway)
            appState?.perception.clearPreview()
            let capped = PetPoint(
                x: min(max(dragVelocity.x, -1600), 1600),
                y: min(max(dragVelocity.y, -1200), 1500))
            physics.throwWith(velocity: capped)
            machine.beginThrow()
        } else if let appState,
                  let snap = appState.perception.previewSnap(
                      spriteFrame: spriteScreenFrame(panel: panel,
                                                     origin: intendedOrigin),
                      ownPID: ProcessInfo.processInfo.processIdentifier,
                      screens: petScreens(),
                      force: true) {
            // Released near a window edge: snap + bind context.
            // The binding (not the geometry) is the point — see
            // blueprint §2.9. Follow mode takes over from here.
            peekActive = false
            let origin = panelOrigin(forSpriteOrigin: snap.placement.spriteOrigin)
            // Latch: slide from the release point into the edge with
            // an overshoot ease — it grabs on, not teleports.
            latchFrom = panel.frame.origin
            latchTo = origin
            latchStart = Date()
            physics.position = PetPoint(x: origin.x, y: origin.y)
            physics.velocity = .zero
            physics.isResting = true
            machine.landed()
            appState.perception.attach(placement: snap.placement,
                                       candidate: snap.candidate)
            saveCurrentOrigin()
        } else {
            // Gentle placement away from any edge: free state
            // (detaching first if it was bound), clamped so
            // dragging off-screen never loses the pet.
            appState?.perception.detach(reason: .draggedAway)
            appState?.perception.clearPreview()
            var clamped = clampedOrigin(intendedOrigin)
            // Set down on a window top: it stands there.
            if let appState {
                let feetX = Double(clamped.x) + Double(Self.panelWidth) / 2
                let feetY = Double(clamped.y) + Self.feetOffset
                let platforms = appState.perception.windowPlatforms(
                    ownPID: ProcessInfo.processInfo.processIdentifier)
                if let platform = platforms.first(where: {
                    feetX > $0.frame.minX + 4 && feetX < $0.frame.maxX - 4
                        && abs(feetY - $0.frame.maxY) < 26
                }) {
                    standingPlatform = platform
                    clamped.y = CGFloat(platform.frame.maxY - Self.feetOffset)
                }
            }
            if clamped != panel.frame.origin {
                // Settle onto the spot the cursor chose instead of
                // freezing wherever the spring had trailed to.
                latchFrom = panel.frame.origin
                latchTo = clamped
                latchStart = Date()
            }
            physics.position = PetPoint(x: clamped.x, y: clamped.y)
            physics.velocity = .zero
            physics.isResting = true
            machine.landed()
            saveCurrentOrigin()
        }
        dragSpring = nil
        dragTargetOrigin = nil
        dragSpringTarget = nil
        strandAnchor = nil
        strandLengths = []
        behaviour = machine.state
        ensureTickRate()
    }

    func requestConfirmStop() {
        confirmStop = true
        confirmStopTask?.cancel()
        confirmStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ConfirmStopPolicy.timeout))
            guard !Task.isCancelled else { return }
            self?.clearConfirmStop()
        }
    }

    func clearConfirmStop() {
        confirmStopTask?.cancel()
        confirmStopTask = nil
        if confirmStop { confirmStop = false }
    }

    func reactToDrop() {
        dropCount += 1
        machine.react()
        behaviour = machine.state
        ensureTickRate()
    }

    // MARK: Tick loop (behaviour, physics, gaze, click-through)
    //
    // One timer, tiered by PetFramePolicy: 60Hz while dragged /
    // thrown / crawling / reacting, display-rate (120Hz) while an
    // attached window may be moving under the user's hand, 30Hz
    // attached idle, 20Hz free idle. Canvas redraws follow their
    // own tiers, so an idle pet stays cheap.

    private func startTicking() {
        lastTick = Date()
        ensureTickRate(force: true)
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
        tickInterval = 0
        stackDisplayLink?.invalidate()
        stackDisplayLink = nil
    }

    private var attachBusy: Bool {
        guard appState?.perception.isAttached == true
                || standingPlatform != nil else { return false }
        let now = Date()
        return wasPressed || now < attachBusyUntil
            || now < stackBusyUntil
    }

    private func ensureTickRate(force: Bool = false) {
        let interval = PetFramePolicy.tickInterval(
            behaviour: machine.state,
            isAttached: appState?.perception.isAttached ?? false,
            attachBusy: attachBusy)
        guard force || interval != tickInterval else { return }
        tickInterval = interval
        tickTimer?.invalidate()
        // Synchronous in the timer beat (main runloop): a Task
        // hop here deferred every follow/stack step past the
        // frame it was meant to land in. Selector-based, not
        // a closure + MainActor.assumeIsolated: that pair
        // crashed v0.14.10 on the main thread
        // (EXC_BAD_ACCESS 0x1e in swift_task_isMainExecutor,
        // reached from this very closure). The timer retains
        // its target, so the controller also cannot dealloc
        // under a live tick; stopTicking() invalidates it.
        let timer = Timer(
            timeInterval: interval, target: self,
            selector: #selector(tickTimerFired(_:)),
            userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    @objc private func tickTimerFired(_ timer: Timer) {
        tick()
    }

    private func tick() {
        // Attached, the pet belongs to the target's Space: on
        // another Space the panel is not visible here, but the
        // follow poll must keep running so a Space switch
        // suspends (OCR paused, binding kept, panels untouched
        // on the target's desktop) and switch-back resumes,
        // while close/minimize/hide still detaches.
        guard let panel, let appState,
              panel.isVisible || appState.perception.isAttached
        else { return }
        let now = Date()
        // A click brings a window forward on the press, not the
        // release: stack/follow stay at display rate briefly
        // after every press change (Tako's stackUntil).
        let pressed = NSEvent.pressedMouseButtons != 0
        if pressed != wasPressed {
            wasPressed = pressed
            stackBusyUntil = now.addingTimeInterval(
                AttachFollowPolicy.stackBusyTail)
            ensureStackDisplayLink()
            ensureTickRate()
        }
        let dt = min(now.timeIntervalSince(lastTick), 0.25)
        lastTick = now

        if confirmStop, ConfirmStopPolicy.shouldClear(
            isActive: appState.session.isActive, elapsed: 0) {
            clearConfirmStop()
        }
        let context = PetBehaviourContext(
            activity: PetActivityLevel.from(
                rawValue: appState.settings.petActivityLevel),
            isRecording: SessionPolicy.isSessionBusy(
                state: appState.session.state,
                isImportingMedia: appState.session.isImportingMedia),
            isMenuOpen: isMenuOpen || confirmStop,
            isHovered: isHovered,
            isDropTargeted: isDropTargeted,
            isAttached: appState.perception.isAttached)
        let action = machine.tick(dt: dt, context: context,
                                  randomUnit: Double.random(in: 0..<1))
        switch action {
        case .startCrawl(let direction):
            beginCrawl(direction: direction)
        case .stopCrawl, .perch:
            crawlTargetX = nil
            saveCurrentOrigin()
        case .fallAsleep, .wakeUp, .none:
            break
        }
        if behaviour != machine.state { behaviour = machine.state }

        applyPanelLevels(appState: appState)
        updateDragSpring(dt: dt, panel: panel)
        updateLatch(panel: panel)
        updatePeek(appState: appState)
        updateAttachFollow(appState: appState, panel: panel, now: now)
        // Border in the same beat as the pet's follow move,
        // before gaze/aux/chat work: pet and runner frame are
        // one glued unit and must never be a tick apart.
        updateBorderPanel(appState: appState)
        // Suspended on another Space: freeze everything else.
        // No gaze/hover/click-through from the cursor on this
        // desktop, no aux/border/chat placement, no ordering —
        // the panels wait on the target's Space exactly as they
        // were, and switch-back resumes from this same state.
        if appState.perception.attachedOffSpace, !isDragging {
            ensureTickRate()
            return
        }
        updateStandingFollow(appState: appState, panel: panel, now: now)
        updateCrawl(dt: dt, panel: panel)
        updatePhysics(dt: dt, panel: panel)
        updateGazeAndPat(panel: panel, now: now)
        updateClickThrough(panel: panel, appState: appState)
        updateAuxPanel(appState: appState, panel: panel)
        updateChatPanel(panel: panel)
        updateAttachStack(appState: appState, now: now)
        if isPatting && now >= patUntil { isPatting = false }
        ensureTickRate()
    }

    /// Attached follow: poll the bound window and keep the sprite
    /// glued to its edge through moves/resizes. Window closed /
    /// minimized / hidden detaches inside PerceptionStore with a
    /// notice; the pet simply stays where it is, free again. A
    /// Space switch suspends there instead: no follow origin,
    /// no frame change, panels left on the target's desktop.
    private func updateAttachFollow(appState: AppState, panel: NSPanel,
                                    now: Date) {
        guard appState.perception.isAttached else { return }
        // Poll even while the pet is carried / latching: the
        // border must keep following the target window; only
        // the pet's own origin waits for the drag/latch to end.
        let screens = petScreens()
        let wasOffSpace = appState.perception.attachedOffSpace
        // Busy (button down / window just moved): poll every
        // tick at display rate and move in the same frame as
        // the window — no deadband, no animation. Idle: the
        // store throttles geometry polls to 0.1 s.
        let action = appState.perception.pollFollow(
            spriteSize: PetSize(width: Double(Self.spriteWidth),
                                height: Double(Self.spriteHeight)),
            screens: screens, busy: attachBusy,
            mousePressed: wasPressed,
            panelOnActiveSpace: panel.isOnActiveSpace)
        if wasOffSpace, !appState.perception.attachedOffSpace,
           appState.perception.isAttached {
            // Switch-back resume: re-assert the exact stack
            // above the target this tick, in place.
            stackCheckForced = true
        }
        if panel.isOnActiveSpace { repinAttempted = false }
        if let frame = appState.perception.attachedWindowFrame,
           frame != lastAttachedWindowFrame {
            lastAttachedWindowFrame = frame
            attachBusyUntil = now.addingTimeInterval(
                AttachFollowPolicy.busyTail)
            ensureTickRate()
        }
        // Window-drag strain: while the user drags the
        // attached window the pet lags/stretches on its
        // strands; a hard shake/fling throws it off
        // (detach + throw, Tako tearOff). Only mouse-down
        // origin deltas feed it — Space/MC transforms are
        // held by the frame gate and never reach here.
        var lag = PetPoint.zero
        if let frame = appState.perception.attachedWindowFrame {
            let dt = strainAt.map { now.timeIntervalSince($0) }
                ?? 1.0 / 60
            if let prev = strainFrame,
               prev.size == frame.size, !isDragging {
                if let fling = dragStrain.step(
                    dx: frame.origin.x - prev.origin.x,
                    dy: frame.origin.y - prev.origin.y,
                    dt: dt, pressed: wasPressed) {
                    strainFrame = frame
                    strainAt = now
                    appState.perception.detach(
                        reason: .draggedAway)
                    physics.position = PetPoint(
                        x: panel.frame.origin.x,
                        y: panel.frame.origin.y)
                    physics.throwWith(velocity: fling)
                    machine.beginThrow()
                    behaviour = machine.state
                    dragStrain.reset()
                    ensureTickRate()
                    return
                }
            } else if !wasPressed {
                _ = dragStrain.step(dx: 0, dy: 0, dt: dt,
                                    pressed: false)
            }
            strainFrame = frame
            strainAt = now
            lag = dragStrain.lag
            // Strands stretch toward the edge while lagging.
            if hypot(lag.x, lag.y) > 1 {
                let dir = PetPoint(x: -lag.x, y: -lag.y).unit
                strandDirection = CGSize(width: dir.x,
                                         height: dir.y)
                let base = 34.0
                let stretch = hypot(lag.x, lag.y)
                strandLengths = [base + stretch * 0.8,
                                 base + stretch,
                                 base + stretch * 0.8]
            } else if strandAnchor == nil {
                strandLengths = []
            }
        }
        if case .follow(let spriteOrigin) = action,
           !isDragging, latchTo == nil, machine.state != .thrown {
            var origin = panelOrigin(forSpriteOrigin: spriteOrigin)
            origin.x += lag.x
            origin.y += lag.y
            if origin != panel.frame.origin {
                panel.setFrameOrigin(origin)
                physics.position = PetPoint(x: origin.x, y: origin.y)
            }
        }
        // Target present here but the pet panel stayed on the
        // old desktop (window carried across Spaces, or it joins
        // all Spaces itself): bring the attach panels to this
        // Space once, then let the stack keeper re-assert exact
        // adjacency above the target.
        if case .follow = action, !isDragging,
           AttachSpacePolicy.shouldRepinPanels(
               targetPresent: true,
               panelOnActiveSpace: panel.isOnActiveSpace,
               secondsSinceSpaceChange: lastSpaceChangeAt.map {
                   now.timeIntervalSince($0)
               },
               alreadyAttempted: repinAttempted) {
            repinAttachPanelsToActiveSpace()
        }
    }

    /// Move the attach panels onto the active Space via a
    /// one-shot moveToActiveSpace order-in, restoring each
    /// panel's single-Space behavior immediately after (which
    /// pins it to this desktop). Back-to-front; exact z-order
    /// above the target is the stack keeper's job this tick.
    private func repinAttachPanelsToActiveSpace() {
        repinAttempted = true
        var panels: [NSPanel] = []
        if let borderPanel, borderPanel.isVisible {
            panels.append(borderPanel)
        }
        if let panel, panel.isVisible { panels.append(panel) }
        if let auxPanel, auxPanel.isVisible,
           auxIsStacked(kind: auxKind, attached: true) {
            panels.append(auxPanel)
        }
        if chatOpen, let chatPanel, chatPanel.isVisible {
            panels.append(chatPanel)
        }
        for panel in panels {
            let restore = panel.collectionBehavior
            panel.collectionBehavior = [.moveToActiveSpace,
                                        .transient, .ignoresCycle,
                                        .fullScreenAuxiliary]
            panel.orderFrontRegardless()
            panel.collectionBehavior = restore
        }
        if chatOpen { chatPanel?.makeKeyAndOrderFront(nil) }
        stackCheckForced = true
    }

    private func updateDragSpring(dt: Double, panel: NSPanel) {
        guard isDragging, var spring = dragSpring,
              let target = dragSpringTarget ?? dragTargetOrigin else { return }
        // Stuck strands make it feel heavy until they let go.
        if strandAnchor != nil, !strandDetached {
            spring.step(dt: dt, target: PetPoint(x: target.x, y: target.y),
                        stiffness: 110, damping: 18)
        } else {
            spring.step(dt: dt, target: PetPoint(x: target.x, y: target.y))
        }
        dragSpring = spring
        panel.setFrameOrigin(NSPoint(x: spring.position.x,
                                     y: spring.position.y))
        physics.position = spring.position
    }

    /// Latch (Tako): hold where it touched while the strands take
    /// hold, then slide to its place and settle a touch past it.
    private func updateLatch(panel: NSPanel) {
        guard let from = latchFrom, let to = latchTo,
              let start = latchStart else { return }
        let elapsed = Date().timeIntervalSince(start)
        let hold = 0.14, slide = 0.46
        if elapsed < hold { return }
        let t = (elapsed - hold) / slide
        if t >= 1 {
            panel.setFrameOrigin(to)
            latchFrom = nil; latchTo = nil; latchStart = nil
            saveCurrentOrigin()
            return
        }
        let e = PetEasing.easeOutBack(t, overshoot: 1.5)
        panel.setFrameOrigin(NSPoint(
            x: from.x + (to.x - from.x) * e,
            y: from.y + (to.y - from.y) * e))
    }

    /// Standing on a window top: the window carries it along;
    /// if the window goes away, it falls.
    private func updateStandingFollow(appState: AppState, panel: NSPanel,
                                      now: Date) {
        guard let standing = standingPlatform, !isDragging,
              latchTo == nil, machine.state != .thrown else { return }
        guard now.timeIntervalSince(lastStandingPoll)
                >= AttachFollowPolicy.pollInterval(busy: attachBusy)
                    + (attachBusy ? 0 : 0.016)
        else { return }
        lastStandingPoll = now
        guard let frame = appState.perception.windowFrame(
            windowID: standing.windowID) else {
            standingPlatform = nil
            physics.position = PetPoint(x: panel.frame.origin.x,
                                        y: panel.frame.origin.y)
            physics.throwWith(velocity: .zero)
            machine.beginThrow()
            behaviour = machine.state
            ensureTickRate()
            return
        }
        // Mission Control / transition thumbnail rect: stand
        // still on the real window top, never chase the card.
        if AttachTransitionPolicy.isTransformSuspect(
            stable: standing.frame, sample: frame,
            mousePressed: wasPressed) {
            return
        }
        let dx = frame.minX - standing.frame.minX
        let dy = frame.maxY - standing.frame.maxY
        // Window shrank out from under it: fall, don't hover.
        let feetX = Double(panel.frame.origin.x + dx)
            + Double(Self.panelWidth) / 2
        if feetX < frame.minX + 4 || feetX > frame.maxX - 4 {
            standingPlatform = nil
            physics.position = PetPoint(x: panel.frame.origin.x,
                                        y: panel.frame.origin.y)
            physics.throwWith(velocity: .zero)
            machine.beginThrow()
            behaviour = machine.state
            ensureTickRate()
            return
        }
        if dx != 0 || dy != 0 {
            attachBusyUntil = now.addingTimeInterval(
                AttachFollowPolicy.busyTail)
            ensureTickRate()
            let origin = NSPoint(x: panel.frame.origin.x + dx,
                                 y: frame.maxY - Self.feetOffset)
            panel.setFrameOrigin(origin)
            physics.position = PetPoint(x: origin.x, y: origin.y)
            standingPlatform = PetPlatform(windowID: standing.windowID,
                                           frame: frame)
            // A crawl in progress keeps its place on the window.
            if crawlTargetX != nil {
                crawlTargetX! += dx
                crawlStartX += dx
            }
        }
    }

    private func updatePeek(appState: AppState) {
        // Hover deliberately does NOT toggle peek: hover -> peek
        // off -> sprite jumps -> cursor off body -> hover off ->
        // peek on was a 20Hz left-right jitter loop. The goo
        // ducks further while hovered instead (peekOffset).
        let peek = appState.settings.petAutoPeek
            && !appState.perception.isAttached
            && !isDragging && !isMenuOpen && !confirmStop
            && !isDropTargeted
            && !SessionPolicy.isSessionBusy(
                state: appState.session.state,
                isImportingMedia: appState.session.isImportingMedia)
            && behaviour == .idle
        if peek != peekActive { peekActive = peek }
    }

    private func beginCrawl(direction: Double) {
        guard let panel, let bounds = originBounds() else { return }
        let distance = Double.random(in: 90...220)
        var target = panel.frame.origin.x + direction * distance
        // Standing on a window top, wander stays on that window;
        // otherwise near a screen edge, crawl inward instead of
        // grinding the wall.
        let lo: Double, hi: Double
        if let standing = standingPlatform {
            lo = standing.frame.minX + 34 - Double(Self.panelWidth) / 2
            hi = standing.frame.maxX - 34 - Double(Self.panelWidth) / 2
        } else {
            lo = bounds.minX
            hi = bounds.maxX
        }
        if target < lo + 30 || target > hi - 30 {
            target = panel.frame.origin.x - direction * distance
        }
        crawlTargetX = min(max(target, lo), max(lo, hi))
        crawlStartX = Double(panel.frame.origin.x)
    }

    private func updateCrawl(dt: Double, panel: NSPanel) {
        guard case .crawling = machine.state, let target = crawlTargetX,
              let bounds = originBounds() else { return }
        let total = max(abs(target - crawlStartX), 1)
        let progress = 1 - abs(target - Double(panel.frame.origin.x)) / total
        // A creep, not a glide (Tako wanders at 20pt/s at radius
        // 15; Resona's body is twice that).
        let speed = 44.0 * PetEasing.crawlSpeedFactor(progress: progress)
        let currentX = Double(panel.frame.origin.x)
        let delta = target - currentX
        // Settle onto the floor line while crawling: the window
        // top it stands on, else the Dock-side perch line.
        let floorY = standingPlatform.map { $0.frame.maxY - Self.feetOffset }
            ?? bounds.minY
        let currentY = Double(panel.frame.origin.y)
        let nextY = currentY + min(max(floorY - currentY, -speed * dt), speed * dt)
        let stepX: Double
        if abs(delta) <= speed * dt {
            stepX = delta
            panel.setFrameOrigin(NSPoint(x: target, y: nextY))
            crawlTargetX = nil
            petVelocity = .zero
            machine.finishCrawl()
            behaviour = machine.state
            saveCurrentOrigin()
        } else {
            stepX = (delta > 0 ? speed : -speed) * dt
            panel.setFrameOrigin(NSPoint(x: currentX + stepX, y: nextY))
        }
        // Gait follows the ground it covers.
        crawlPhase += abs(stepX) / (30 * 0.4) * .pi
        petVelocity = CGSize(width: dt > 0 ? stepX / dt : 0, height: 0)
        physics.position = PetPoint(x: panel.frame.origin.x,
                                    y: panel.frame.origin.y)
    }

    private func updatePhysics(dt: Double, panel: NSPanel) {
        // Tentacle lag spring chases drag velocity (stretch while carried).
        let lagTarget = isDragging
            ? min(max(-dragVelocity.x * 0.016, -18), 18) : 0
        lagSpring.step(dt: dt, target: lagTarget)
        if abs(lagSpring.value - tentacleLagX) > 0.05 {
            tentacleLagX = lagSpring.value
        }
        // Per-tentacle ripple: tips chase phase-shifted lag targets.
        let targets = (0..<PetTentacleField.count).map { i in
            lagTarget * (0.55 + 0.16 * Double(i))
        }
        tentacleField.step(dt: dt, targets: targets)
        let offsets = (0..<PetTentacleField.count).map { tentacleField.offset($0) }
        if zip(offsets, tentacleOffsets).contains(where: { abs($0 - $1) > 0.05 }) {
            tentacleOffsets = offsets
        }
        // Face slosh from panel acceleration.
        if let last = lastPanelOrigin, dt > 0 {
            let velocity = PetPoint(
                x: (Double(panel.frame.origin.x) - Double(last.x)) / dt,
                y: (Double(panel.frame.origin.y) - Double(last.y)) / dt)
            let accel = PetPoint(
                x: (velocity.x - lastPanelVelocity.x) / dt,
                y: (velocity.y - lastPanelVelocity.y) / dt)
            lastPanelVelocity = velocity
            slosh.step(dt: dt, bodyAcceleration: accel)
        }
        lastPanelOrigin = panel.frame.origin
        let sloshSize = CGSize(width: slosh.offset.x, height: -slosh.offset.y)
        if abs(sloshSize.width - faceSlosh.width) > 0.05
            || abs(sloshSize.height - faceSlosh.height) > 0.05 {
            faceSlosh = sloshSize
        }

        guard let bounds = originBounds() else { return }
        if machine.state == .thrown {
            if let until = splatUntil {
                // Splat: holding on to the glass, oozing down it.
                if Date() < until {
                    if splatNormal.y == 0 {
                        let y = max(bounds.minY,
                                    Double(panel.frame.origin.y) - 24 * dt)
                        panel.setFrameOrigin(NSPoint(
                            x: panel.frame.origin.x, y: y))
                        physics.position = PetPoint(
                            x: panel.frame.origin.x, y: y)
                    }
                    petVelocity = .zero
                    return
                }
                splatUntil = nil
                physics.velocity = PetPoint(x: 0, y: -40)
                physics.isResting = false
            }
            // Window tops it can land on, refreshed while falling.
            let now = Date()
            if now.timeIntervalSince(lastPlatformQuery) >= 0.3,
               let appState {
                lastPlatformQuery = now
                platformCache = appState.perception.windowPlatforms(
                    ownPID: ProcessInfo.processInfo.processIdentifier)
            }
            let previousFeetY = physics.position.y + Self.feetOffset
            let falling = physics.velocity.y < 0
            var floorY: Double?
            if falling {
                // Predict this step's feet to catch the crossing.
                let newFeetY = previousFeetY + physics.velocity.y * dt
                let feetX = physics.position.x + Double(Self.panelWidth) / 2
                if let platform = PetPlatforms.landing(
                    feetX: feetX, previousFeetY: previousFeetY,
                    newFeetY: newFeetY, platforms: platformCache) {
                    standingPlatform = platform
                }
            }
            if let standing = standingPlatform {
                let feetX = physics.position.x + Double(Self.panelWidth) / 2
                if feetX < standing.frame.minX + 4
                    || feetX > standing.frame.maxX - 4 {
                    standingPlatform = nil
                } else {
                    floorY = standing.frame.maxY - Self.feetOffset
                }
            }
            let impact = physics.step(dt: dt, bounds: bounds, floorY: floorY)
            panel.setFrameOrigin(NSPoint(x: physics.position.x,
                                         y: physics.position.y))
            petVelocity = CGSize(width: physics.velocity.x,
                                 height: physics.velocity.y)
            if let impact, impact.speed > 120 {
                impactNormal = CGSize(width: impact.normal.x,
                                      height: impact.normal.y)
                impactSpeed = impact.speed
                impactIsFloor = impact.kind == .floor
                impactCount += 1
                if impact.isSplat {
                    splatNormal = impact.normal
                    splatUntil = Date().addingTimeInterval(
                        impact.kind == .ceiling ? 0.9 : 2.3)
                    physics.velocity = .zero
                    standingPlatform = nil
                }
            }
            if physics.isResting {
                petVelocity = .zero
                if floorY == nil { standingPlatform = nil }
                machine.landed()
                behaviour = machine.state
                saveCurrentOrigin()
            }
        } else if !physics.squashSettled {
            physics.step(dt: dt, bounds: bounds) // squash spring only
        }
        if abs(physics.squash - squash) > 0.002 {
            squash = physics.squash
        }
    }

    private func updateGazeAndPat(panel: NSPanel, now: Date) {
        let mouse = NSEvent.mouseLocation
        let frame = spriteFrame()
        let center = NSPoint(
            x: panel.frame.origin.x + frame.midX,
            y: panel.frame.origin.y + frame.midY + 10)
        let dx = mouse.x - center.x
        let dy = mouse.y - center.y
        let distance = hypot(dx, dy)
        // Eyes follow the cursor within a generous radius, then relax.
        let gaze: CGSize
        if distance < 560, behaviour != .sleeping {
            gaze = CGSize(width: min(max(dx / 90, -3.4), 3.4),
                          height: min(max(-dy / 110, -2.6), 2.6))
        } else {
            gaze = .zero
        }
        if abs(gaze.width - gazeOffset.width) > 0.08
            || abs(gaze.height - gazeOffset.height) > 0.08 {
            gazeOffset = gaze
        }
        // Cursor offset from the body centre for lean / arm reach.
        let offset = distance < 320 && behaviour != .sleeping
            ? CGSize(width: dx, height: dy) : .zero
        if abs(offset.width - cursorOffset.width) > 1
            || abs(offset.height - cursorOffset.height) > 1 {
            cursorOffset = offset
        }

        // Head pat: scrubbing over the dome (not while dragging/menu).
        if !isDragging, !isMenuOpen, !confirmStop,
           let normalized = normalizedSpritePoint(mouse) {
            let inHead = PetHitTest.isOnHead(normalizedX: normalized.x,
                                             normalizedY: normalized.y)
            if patDetector.feed(x: mouse.x,
                                time: now.timeIntervalSinceReferenceDate,
                                inHeadZone: inHead) {
                machine.react()
                behaviour = machine.state
                isPatting = true
                patCount += 1
                patUntil = now.addingTimeInterval(PetBehaviourMachine.reactDuration)
                ensureTickRate()
            }
        }
    }

    /// Transparent-area click-through: the panel only takes
    /// mouse events when the cursor is on the body (with
    /// enter/exit hysteresis, so resting on the outline cannot
    /// toggle hover per tick) or mid-drag / drop. Menu and
    /// bubble live in the aux panel and handle their own clicks;
    /// the transparent margins never block anything.
    private func updateClickThrough(panel: NSPanel, appState: AppState) {
        let interactive: Bool
        if isDragging || isDropTargeted {
            interactive = true
        } else {
            let mouse = NSEvent.mouseLocation
            if let normalized = normalizedSpritePoint(mouse) {
                interactive = hoverLatch.update(
                    normalizedX: normalized.x, normalizedY: normalized.y)
            } else {
                hoverLatch.reset()
                interactive = false
            }
        }
        if panel.ignoresMouseEvents == interactive {
            panel.ignoresMouseEvents = !interactive
        }
        let hovered = interactive && !isDragging
        if isHovered != hovered { isHovered = hovered }
    }

    // MARK: Auxiliary panel (bubble / chip; menu is native NSMenu)

    private func makeAuxPanel(appState: AppState) {
        let size = NSSize(width: auxSize.width, height: auxSize.height)
        let panel = NSPanel(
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
        panel.isMovable = false
        panel.minSize = size
        panel.maxSize = size
        let hosting = PetAuxHostingView(
            rootView: PetAuxContainerView(
                controller: self, settings: appState.settings,
                perception: appState.perception,
                voice: appState.voice)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.intelligence))
        // Same crash-avoidance contract as the pet panel: fixed
        // size, no SwiftUI size negotiation, autoresizing only.
        // Size changes happen only on chip/bubble transitions,
        // to another fixed size from PetAuxContentSize.
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        auxPanel = panel
    }

    private func makeBorderPanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        // Ordinary level, target's Space only: the border is
        // ordered immediately above the attached window, never
        // floated over everything (applyPanelLevels).
        panel.level = .normal
        panel.collectionBehavior = Self.collectionBehavior(
            joinsAllSpaces: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        let view = AttachBorderView(frame: panel.contentRect(
            forFrameRect: panel.frame))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        borderPanel = panel
        borderView = view
    }

    /// Decide what the aux panel shows, size it from the fixed
    /// layout table, and place it fully on-screen without
    /// covering the pet. Runs on the tick so it follows the pet
    /// (drag preview, attached follow, screen changes).
    private func updateAuxPanel(appState: AppState, panel: NSPanel) {
        // Suspended: leave the chip/bubble exactly as it was on
        // the target's Space; switch-back re-places it.
        guard !appState.perception.attachedOffSpace,
              !appState.perception.followHeld,
              let auxPanel else { return }
        let perception = appState.perception
        let kind: PetAuxKind
        let contentSize: PetSize
        if perception.previewLabel != nil {
            kind = .chipPreview
            contentSize = PetAuxContentSize.chip
        } else if appState.voice.bubbleText != nil {
            // Voice feedback / listening waveform outranks
            // sprouts: it answers something the user just said.
            kind = .voiceBubble
            contentSize = PetAuxContentSize.bubble
        } else if perception.notice != nil {
            kind = .chipNotice
            contentSize = PetAuxContentSize.chip
        } else if let suggestion
                    = appState.intelligence.replySuggestion,
                  Date().timeIntervalSince(suggestion.createdAt)
                    < ReplySproutPolicy.bubbleLifetime,
                  !replyBubbleSuppressed(appState: appState) {
            kind = .replyBubble
            contentSize = PetAuxContentSize.replyBubble
        } else if let latest = appState.intelligence.liveSprouts.first,
                  dismissedSproutID != latest.id,
                  !latest.isReplySprout,
                  // The chat stream already shows this answer;
                  // no duplicate bubble beside it.
                  !appState.intelligence.petChatOpen {
            kind = .bubble
            contentSize = PetAuxContentSize.bubble
        } else if perception.isAttached {
            kind = .chipWatching
            contentSize = PetAuxContentSize.chip
        } else {
            kind = .none
            contentSize = PetAuxContentSize.chip
        }
        if auxKind != kind { auxKind = kind }
        guard kind != .none else {
            if auxPanel.isVisible { auxPanel.orderOut(nil) }
            return
        }
        let sprite = spriteScreenFrame(panel: panel)
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        let placement = PetAuxGeometry.place(
            contentSize: contentSize, sprite: sprite, screens: screens)
        let size = CGSize(width: placement.frame.size.width,
                          height: placement.frame.size.height)
        if auxSize != size { auxSize = size }
        if auxScrollable != placement.scrollable {
            auxScrollable = placement.scrollable
        }
        let frame = NSRect(
            x: placement.frame.origin.x, y: placement.frame.origin.y,
            width: size.width, height: size.height)
        if auxPanel.frame != frame {
            auxPanel.minSize = size
            auxPanel.maxSize = size
            auxPanel.setFrame(frame, display: false)
            auxPanel.contentView?.frame = NSRect(origin: .zero, size: size)
        }
        // Chips are read-only indicators: click-through. The
        // bubble takes its own clicks (the hosting view rejects
        // the transparent shadow ring).
        let clickThrough = kind == .chipPreview || kind == .chipNotice
            || kind == .chipWatching
        if auxPanel.ignoresMouseEvents != clickThrough {
            auxPanel.ignoresMouseEvents = clickThrough
        }
        if !auxPanel.isVisible {
            if auxIsStacked(kind: kind,
                            attached: perception.isAttached) {
                // Into the attach stack, not over everything:
                // order in provisionally, the stack keeper
                // asserts exact adjacency this same tick.
                auxPanel.orderFront(nil)
                stackCheckForced = true
            } else {
                auxPanel.orderFrontRegardless()
            }
        }
    }

    /// Recording or quiet mode: the reply sprout is recorded
    /// but never bubbles (Carlton's restraint rule).
    private func replyBubbleSuppressed(appState: AppState) -> Bool {
        appState.session.isActive || appState.session.isFinalizing
            || PetActivityLevel.from(
                rawValue: appState.settings.petActivityLevel)
                == .quiet
    }

    private func menuFlags(appState: AppState) -> PetMenuFlags {
        PetMenuFlags(
            isActive: appState.session.isActive,
            isPaused: appState.session.isPaused,
            isFinalizing: appState.session.isFinalizing,
            whisperAvailable: appState.setup.hasMicrophoneDevice
                && appState.intelligence.isConfigured,
            whisperListening: appState.session.isWhisperListening,
            hasMicrophone: appState.setup.hasMicrophoneDevice,
            canImport: appState.setup.engineReady
                && !appState.session.isImportingMedia,
            attached: appState.perception.isAttached,
            permissionNeeded: !appState.perception.screenCaptureAuthorized,
            continuousWatching: appState.perception.continuousWatchingEnabled,
            watchingPaused: appState.perception.watchingPaused,
            ocrRunning: appState.perception.isOCRRunning,
            canViewScreenRecord: appState.hasScreenRecordToView,
            replySprout: appState.settings.replySproutEnabled,
            // Openable even while an answer is running — the
            // stream shows the thinking row; send disables.
            askPetAvailable: appState.intelligence.isConfigured,
            outfitChoice: PetOutfitChoice.from(
                rawValue: appState.settings.petOutfitChoice),
            activityLevel: PetActivityLevel.from(
                rawValue: appState.settings.petActivityLevel),
            wakeEnabled: appState.settings.petWakeEnabled,
            speechEnabled: appState.settings.petSpeechEnabled)
    }

    // MARK: Native right-click menu (PetNativeMenu model)
    //
    // Grouped NSMenu: session first, attached-window group,
    // wardrobe/activity checked submenus, long explanations in
    // the details submenu / tooltips. AppKit places it fully
    // on-screen at any edge, appearance follows the system,
    // and the memo shortcut shows natively (⌥Space).

    func makePetMenu() -> NSMenu? {
        guard let appState else { return nil }
        appState.perception.refreshPermissions()
        let menu = NSMenu()
        menu.delegate = self
        for entry in PetNativeMenu.entries(
            flags: menuFlags(appState: appState)) {
            menu.addItem(menuItem(for: entry, appState: appState))
        }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        // Dismissing the confirm menu = keep recording.
        if confirmStop { clearConfirmStop() }
    }

    private func menuItem(for entry: PetMenuEntry,
                          appState: AppState) -> NSMenuItem {
        switch entry.kind {
        case .separator:
            return .separator()
        case .submenu(let children):
            let item = NSMenuItem(
                title: menuTitle(for: entry.id!, appState: appState),
                action: nil, keyEquivalent: "")
            item.image = menuIcon(for: entry.id!, appState: appState)
            let submenu = NSMenu()
            for child in children {
                submenu.addItem(menuItem(for: child,
                                         appState: appState))
            }
            item.submenu = submenu
            return item
        case .item:
            let id = entry.id!
            let item = NSMenuItem(
                title: menuTitle(for: id, appState: appState),
                action: entry.enabled
                    ? #selector(petMenuAction(_:)) : nil,
                keyEquivalent: id == .startMemo ? " " : "")
            if id == .startMemo {
                item.keyEquivalentModifierMask = [.option]
            }
            item.target = self
            item.representedObject = id.rawValue
            item.isEnabled = entry.enabled
            item.state = entry.checked ? .on : .off
            item.image = menuIcon(for: id, appState: appState)
            item.toolTip = menuToolTip(for: id, appState: appState)
            return item
        }
    }

    private func menuTitle(for id: PetMenuItemID,
                           appState: AppState) -> String {
        let l = appState.settings.l10n
        let perception = appState.perception
        switch id {
        case .sessionStatus:
            let state = appState.session.isPaused
                ? l.t("session.paused") : l.t("session.recording")
            return "\(state) · \(appState.session.elapsedLabel)"
        case .pauseResumeSession:
            return appState.session.isPaused
                ? l.t("session.resume") : l.t("session.pause")
        case .stopSession:
            return l.t("pet.confirmStopYes")
        case .whisper:
            return appState.session.isWhisperListening
                ? l.t("copilot.listening") : l.t("copilot.whisper")
        case .startMeeting:
            return l.t("session.startMeeting")
        case .startMemo:
            return l.t("pet.menuStartMemo")
        case .importMedia:
            return l.t("import.button")
        case .watchingHeader:
            return watchStatusTitle(appState: appState)
        case .askPet:
            return l.tf("askPet.menu", appState.voice.petName)
        case .viewScreenRecord:
            return l.t("attach.viewRecord")
        case .perceptionDetails:
            return l.t("attach.details")
        case .detailSummary:
            if let summary = perception.latestScreenSummary,
               let at = perception.latestScreenTextAt {
                return l.tf("attach.summaryAt",
                            Self.timeLabel(at),
                            Self.truncated(summary, limit: 72))
            }
            return l.t("attach.screenSummaryEmpty")
        case .detailPrivacy:
            return l.tf("attach.privacyContinuous",
                        appState.settings.screenTextToLLMEnabled
                            ? l.t("attach.llmOn")
                            : l.t("attach.llmOff"))
        case .detailPermissionHint:
            return l.t("attach.permissionHint")
        case .detailReplyHint:
            if !appState.settings.screenTextToLLMEnabled {
                return l.t("reply.gateOffHint")
            }
            return appState.settings.replySproutEnabled
                ? l.t("reply.onHint") : l.t("reply.offHint")
        case .replySproutToggle:
            return l.t("reply.toggle")
        case .pauseResumeWatching:
            return perception.watchingPaused
                ? l.t("attach.resumeWatching")
                : l.t("attach.pauseWatching")
        case .lookOnce:
            return perception.isOCRRunning
                ? l.t("attach.ocrRunning") : l.t("attach.ocr")
        case .continuousToggle:
            return l.t("attach.continuous")
        case .openPermissionSettings:
            return l.t("attach.permissionOpen")
        case .restartApp:
            return l.t("attach.permissionRestart")
        case .detach:
            return l.t("attach.detachShort")
        case .attachHint:
            return l.t("attach.hintShort")
        case .outfit:
            return l.t("pet.outfit")
        case .outfitOccasions:
            return l.t("pet.outfitOccasions")
        case .outfitCorgi:
            return l.t("pet.outfitCorgi")
        case .outfitWhale:
            return l.t("pet.outfitWhale")
        case .outfitNone:
            return l.t("pet.outfitNone")
        case .activity:
            return l.t("pet.activity")
        case .activityQuiet:
            return l.t("pet.activityQuietShort")
        case .activityLively:
            return l.t("pet.activityLivelyShort")
        case .voiceTalk:
            return l.tf("voice.menuTalk", appState.voice.petName)
        case .wakeToggle:
            let name = appState.voice.petName
            return l.tf("voice.menuWake", name, name)
        case .speechToggle:
            return l.t("voice.menuSpeech")
        case .openMain:
            return l.t("pet.openMain")
        }
    }

    /// Real progress, never a bare "马上就来": what state the
    /// eye is in, since when / last updated when, how much it
    /// has recorded under this attachment.
    private func watchStatusTitle(appState: AppState) -> String {
        let l = appState.settings.l10n
        let label = Self.truncated(
            appState.perception.attached?.sourceLabel ?? "",
            limit: 34)
        switch appState.perception.watchStatus {
        case .notAttached:
            return label
        case .paused:
            return l.tf("attach.statusPaused", label)
        case .unauthorized:
            return l.tf("attach.statusUnauthorized", label)
        case .waitingFirstFrame(let since):
            return l.tf("attach.statusWaiting", label,
                        Self.timeLabel(since))
        case .noTextYet(let frames, let lastAttempt):
            return l.tf("attach.statusNoText", label, frames,
                        Self.timeLabel(lastAttempt))
        case .seen(_, let updatedAt, let entries):
            if entries > 0 {
                return l.tf("attach.statusSeenEntries", label,
                            Self.timeLabel(updatedAt), entries)
            }
            return l.tf("attach.statusSeen", label,
                        Self.timeLabel(updatedAt))
        case .failed(let lastAttempt):
            return l.tf("attach.statusFailed", label,
                        Self.timeLabel(lastAttempt))
        }
    }

    private static func timeLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func truncated(_ text: String,
                                  limit: Int) -> String {
        text.count <= limit
            ? text : String(text.prefix(limit)) + "…"
    }

    private func menuIcon(for id: PetMenuItemID,
                          appState: AppState) -> NSImage? {
        let symbol: String?
        switch id {
        case .sessionStatus: symbol = "record.circle"
        case .pauseResumeSession:
            symbol = appState.session.isPaused
                ? "play.fill" : "pause.fill"
        case .stopSession: symbol = "stop.fill"
        case .whisper: symbol = "sparkles"
        case .startMeeting: symbol = "mic.fill"
        case .startMemo: symbol = "waveform.badge.mic"
        case .importMedia: symbol = "square.and.arrow.down"
        case .watchingHeader: symbol = "eye.fill"
        case .askPet: symbol = "bubble.left.and.text.bubble.right"
        case .viewScreenRecord: symbol = "doc.text.magnifyingglass"
        case .perceptionDetails: symbol = "info.circle"
        case .detailSummary, .detailPrivacy,
             .detailPermissionHint, .detailReplyHint, .attachHint:
            symbol = nil
        case .pauseResumeWatching:
            symbol = appState.perception.watchingPaused
                ? "eye.fill" : "eye.slash.fill"
        case .lookOnce: symbol = "text.viewfinder"
        case .continuousToggle: symbol = "eye.fill"
        case .replySproutToggle: symbol = "text.bubble"
        case .openPermissionSettings: symbol = "lock.shield"
        case .restartApp: symbol = "arrow.clockwise"
        case .detach: symbol = "pin.slash"
        case .outfit: symbol = "tshirt"
        case .outfitOccasions: symbol = "calendar"
        case .outfitCorgi: symbol = "dog.fill"
        case .outfitWhale: symbol = "fish.fill"
        case .outfitNone: symbol = "circle.slash"
        case .activity: symbol = "figure.walk"
        case .activityQuiet: symbol = "moon.zzz"
        case .activityLively: symbol = "hare.fill"
        case .voiceTalk: symbol = "mic.fill"
        case .wakeToggle: symbol = "ear.fill"
        case .speechToggle: symbol = "speaker.wave.2.fill"
        case .openMain: symbol = "macwindow"
        }
        guard let symbol else { return nil }
        return NSImage(systemSymbolName: symbol,
                       accessibilityDescription: nil)
    }

    private func menuToolTip(for id: PetMenuItemID,
                             appState: AppState) -> String? {
        let l = appState.settings.l10n
        switch id {
        case .watchingHeader, .viewScreenRecord:
            return l.t("attach.recordWhere")
        case .detach:
            return l.t("attach.detach")
        case .attachHint:
            return l.t("attach.hint")
        case .outfitOccasions:
            return l.t("pet.outfitHint")
        case .activityQuiet:
            return l.t("pet.activityQuiet")
        case .activityLively:
            return l.t("pet.activityLively")
        case .continuousToggle:
            return l.t("settings.screenTextPrivacy")
        case .wakeToggle:
            return l.t("voice.privacy")
        case .replySproutToggle:
            return l.t("reply.toggleHint")
        default:
            return nil
        }
    }

    @objc private func petMenuAction(_ sender: NSMenuItem) {
        guard let appState,
              let raw = sender.representedObject as? String,
              let id = PetMenuItemID(rawValue: raw) else { return }
        let session = appState.session
        let perception = appState.perception
        switch id {
        case .pauseResumeSession:
            session.togglePause()
        case .stopSession:
            session.stop()
        case .whisper:
            session.toggleWhisperCopilot()
        case .startMeeting:
            session.toggle()
        case .startMemo:
            session.toggleMemo()
        case .importMedia:
            openMainWindow()
            session.chooseAndImportMedia()
        case .askPet:
            toggleChat(appState: appState)
        case .viewScreenRecord:
            // Window first, selection after: the user sees the
            // main window immediately, content swaps in place.
            openMainWindow()
            appState.openScreenRecord()
        case .pauseResumeWatching:
            if perception.watchingPaused {
                perception.resumeWatching()
            } else {
                perception.pauseWatching()
            }
        case .lookOnce:
            perception.captureScreenText()
        case .continuousToggle:
            perception.setContinuousWatchingEnabled(
                !perception.continuousWatchingEnabled)
        case .replySproutToggle:
            appState.settings.replySproutEnabled.toggle()
            appState.intelligence.replySproutSettingChanged()
        case .openPermissionSettings:
            perception.openScreenCaptureSettings()
        case .restartApp:
            restartApp()
        case .detach:
            perception.detach(reason: .manual)
        case .outfitOccasions:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.occasions.rawValue
        case .outfitCorgi:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.corgi.rawValue
        case .outfitWhale:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.whale.rawValue
        case .outfitNone:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.none.rawValue
        case .activityQuiet:
            appState.settings.petActivityLevel =
                PetActivityLevel.quiet.rawValue
        case .activityLively:
            appState.settings.petActivityLevel =
                PetActivityLevel.lively.rawValue
        case .voiceTalk:
            appState.voice.beginVoiceInput()
        case .wakeToggle:
            appState.settings.petWakeEnabled.toggle()
        case .speechToggle:
            appState.settings.petSpeechEnabled.toggle()
        case .openMain:
            openMainWindow()
        case .sessionStatus, .watchingHeader, .perceptionDetails,
             .detailSummary, .detailPrivacy, .detailPermissionHint,
             .detailReplyHint,
             .attachHint, .outfit, .activity:
            break
        }
    }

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

    private func toggleChat(appState: AppState) {
        if chatOpen {
            closeChat()
        } else {
            openChat(appState: appState)
        }
    }

    private func openChat(appState: AppState) {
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
    private func updateChatPanel(panel: NSPanel) {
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
    private func restartApp() {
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
    private func updateBorderPanel(appState: AppState) {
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

/// What the auxiliary panel shows, in priority order. The
/// quick menu and confirm-stop are native NSMenus now.
enum PetAuxKind: Equatable {
    case none, chipPreview, chipNotice, chipWatching, bubble
    case replyBubble, voiceBubble
}

/// Aux hosting view: the transparent shadow ring around the
/// card must not swallow clicks meant for the window beneath.
private final class PetAuxHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let inset = CGFloat(PetAuxGeometry.shadowMargin)
        let card = bounds.insetBy(dx: inset, dy: inset)
        guard card.contains(local) else { return nil }
        return super.hitTest(point)
    }
}

/// AppKit mouse surface over the sprite: drags move the panel 1:1 (with
/// velocity tracking for throws), a clean click pokes, double-click
/// goes through PetDoubleClickPolicy, and right-click (or
/// Control-click, via menu(for:)) opens the native NSMenu. The menu
/// is deliberately *not* on left click: a modal menu on the first
/// click would swallow the second click of the double-click
/// start/confirm gesture. Hit-testing rejects transparent sprite
/// corners so they never swallow clicks.
private struct PetMouseCatcher: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.controller = controller
        controller.catcherView = view
        view.onDoubleClick = onDoubleClick
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CatcherView,
                      context: Context) -> CGSize? {
        CGSize(width: OctopusPetController.spriteWidth,
               height: OctopusPetController.spriteHeight)
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.controller = controller
        controller.catcherView = nsView
        nsView.onDoubleClick = onDoubleClick
    }

    final class CatcherView: NSView {
        weak var controller: OctopusPetController?
        var onDoubleClick: (() -> Void)?

        /// Native context menu: AppKit pops it for right-click
        /// and Control-click, placed fully on-screen at any
        /// screen edge, in the system appearance.
        override func menu(for event: NSEvent) -> NSMenu? {
            controller?.makePetMenu()
        }

        private var dragStartMouse: NSPoint = .zero
        private var dragStartOrigin: NSPoint = .zero
        private var didDrag = false
        /// Long-press (click-voice): fires after a 0.45 s hold
        /// with no drag; the release click is then suppressed
        /// so poke/double-click semantics stay untouched.
        private var longPressWork: DispatchWorkItem?
        private var didLongPress = false
        private var samples: [(time: TimeInterval, point: NSPoint)] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            let nx = Double(local.x / max(bounds.width, 1))
            let ny = 1 - Double(local.y / max(bounds.height, 1))
            return PetHitTest.isOnBody(normalizedX: nx, normalizedY: ny)
                ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = window.frame.origin
            didDrag = false
            didLongPress = false
            samples = [(event.timestamp, dragStartMouse)]
            longPressWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.didDrag else { return }
                self.didLongPress = true
                Task { @MainActor [weak controller] in
                    controller?.longPressPet()
                }
            }
            longPressWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.45, execute: work)
        }

        override func mouseDragged(with event: NSEvent) {
            guard window != nil else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartMouse.x
            let dy = current.y - dragStartMouse.y
            if !didDrag && hypot(dx, dy) > 3.5 {
                didDrag = true
                longPressWork?.cancel()
                Task { @MainActor [weak controller] in controller?.beginDrag() }
            }
            if didDrag {
                let target = NSPoint(x: dragStartOrigin.x + dx,
                                     y: dragStartOrigin.y + dy)
                Task { @MainActor [weak controller] in
                    controller?.dragTarget(origin: target)
                }
                samples.append((event.timestamp, current))
                samples.removeAll { event.timestamp - $0.time > 0.14 }
                let velocity = currentVelocity()
                Task { @MainActor [weak controller] in
                    controller?.dragMoved(velocity: velocity)
                }
            }
        }

        override func mouseUp(with event: NSEvent) {
            longPressWork?.cancel()
            if didLongPress {
                didLongPress = false
                return
            }
            if didDrag {
                samples.append((event.timestamp, NSEvent.mouseLocation))
                let velocity = currentVelocity()
                Task { @MainActor [weak controller] in
                    controller?.dragMoved(velocity: velocity)
                    controller?.endDrag()
                }
                return
            }
            if event.clickCount == 2 {
                onDoubleClick?()
            } else if event.clickCount == 1 {
                Task { @MainActor [weak controller] in
                    controller?.pressPet()
                }
            }
        }

        private func currentVelocity() -> PetPoint {
            guard let first = samples.first, let last = samples.last,
                  last.time > first.time else { return .zero }
            let dt = last.time - first.time
            return PetPoint(x: (last.point.x - first.point.x) / dt,
                            y: (last.point.y - first.point.y) / dt)
        }
    }
}

/// Pet panel content: the sprite and its mouse catcher only.
/// Fixed 240x168, sprite centred — menu/bubble/chip render in
/// the auxiliary panel so this panel never carries a
/// transparent slab above the body.
private struct OctopusPetContainerView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore
    @ObservedObject var perception: PerceptionStore

    private var shouldPeek: Bool { controller.peekActive }

    var body: some View {
        ZStack {
            OctopusSpriteView(
                meter: session.meter,
                behaviour: controller.behaviour,
                isRecording: session.isRecording,
                isPaused: session.isPaused,
                isThinking: session.isImportingMedia || intelligence.state(for: .minutes).isRunning || intelligence.state(for: .copilot).isRunning,
                isWhispering: session.isWhisperListening,
                hasSprout: !intelligence.liveSprouts.isEmpty,
                isHovered: controller.isHovered,
                isDropTargeted: controller.isDropTargeted,
                isPatting: controller.isPatting,
                hasUpdate: updater.availableRelease != nil,
                isWatching: perception.isAttached,
                attachedEdge: perception.attachedEdge,
                gazeOffset: controller.gazeOffset,
                squash: controller.squash,
                tentacleLagX: controller.tentacleLagX,
                faceSlosh: controller.faceSlosh,
                tentacleOffsets: controller.tentacleOffsets,
                crawlPhase: controller.crawlPhase,
                controller: controller,
                perception: perception,
                outfit: {
                    let parts = Calendar.current.dateComponents(
                        [.year, .month, .day], from: Date())
                    return PetWardrobe.pick(
                        choice: PetOutfitChoice.from(
                            rawValue: settings.petOutfitChoice),
                        year: parts.year ?? 2026,
                        month: parts.month ?? 1,
                        day: parts.day ?? 1,
                        birthdayMonth: settings.petBirthdayMonth,
                        birthdayDay: settings.petBirthdayDay)
                }(),
                charGrabSeq: perception.charGrabSeq,
                charGrabSample: perception.charGrabSample,
                activityLively: PetActivityLevel.from(
                    rawValue: settings.petActivityLevel) == .lively
            )
            .frame(width: OctopusPetController.spriteWidth,
                   height: OctopusPetController.spriteHeight)
            .offset(x: shouldPeek
                    ? CGFloat(PetPanelGeometry.peekOffset) : 0)
            .opacity(shouldPeek ? 0.88 : 1.0)

            PetMouseCatcher(
                controller: controller,
                onDoubleClick: {
                    // PetDoubleClickPolicy: idle starts; active asks
                    // first (no more accidental stops); finalizing
                    // ignores.
                    switch PetDoubleClickPolicy.decide(
                        isActive: session.isActive,
                        isFinalizing: session.isFinalizing) {
                    case .startRecording:
                        if setup.hasMicrophoneDevice {
                            session.toggleMemo()
                        } else {
                            session.toggle()
                        }
                    case .confirmStop:
                        controller.requestConfirmStop()
                        controller.showConfirmStopMenu()
                    case .ignore:
                        break
                    }
                }
            )
            .frame(width: OctopusPetController.spriteWidth,
                   height: OctopusPetController.spriteHeight)
            // Catcher follows the sprite's peek offset, or the
            // clickable body and the drawn body diverge.
            .offset(x: shouldPeek
                    ? CGFloat(PetPanelGeometry.peekOffset) : 0)
        }
        .frame(width: OctopusPetController.panelWidth,
               height: OctopusPetController.panelHeight)
        .onDrop(of: [.fileURL], isTargeted: $controller.isDropTargeted) { providers in
            controller.reactToDrop()
            return session.handleDroppedMediaProviders(providers)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8),
                   value: shouldPeek)
    }
}

/// Auxiliary panel content: sprout bubble / attach chip (the
/// quick menu and confirm-stop are native NSMenus). Fixed
/// sizes from PetAuxContentSize, so the fixed-size panel the
/// controller places always contains the whole card.
private struct PetAuxContainerView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var voice: PetVoiceStore

    private var l: L10n { settings.l10n }
    private var cardWidth: CGFloat {
        CGFloat(PetAuxContentSize.cardWidth)
    }

    /// Watching chip carries the last-update time once content
    /// has been seen, so a quiet screen reads as "updated
    /// 14:32", not as a stuck promise.
    private var watchingChipText: String {
        guard let attached = perception.attached else { return "" }
        if perception.watchingPaused {
            return l.tf("attach.pausedWatching",
                        attached.sourceLabel)
        }
        if !perception.screenCaptureAuthorized {
            return l.tf("attach.watchingNoPermission",
                        attached.sourceLabel)
        }
        if let at = perception.latestScreenTextAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm"
            return l.tf("attach.statusSeen", attached.sourceLabel,
                        formatter.string(from: at))
        }
        return l.tf("attach.watching", attached.sourceLabel)
    }

    var body: some View {
        Group {
            if controller.auxScrollable {
                ScrollView(.vertical, showsIndicators: true) { card }
            } else {
                card
            }
        }
        .frame(width: controller.auxSize.width,
               height: controller.auxSize.height)
    }

    @ViewBuilder
    private var card: some View {
        switch controller.auxKind {
        case .chipPreview:
            attachChip(icon: "pin.fill",
                       text: perception.previewLabel ?? "")
        case .chipNotice:
            attachChip(
                icon: perception.isAttached ? "eye.fill" : "info.circle",
                text: perception.notice ?? "")
        case .chipWatching:
            attachChip(
                icon: perception.watchingPaused
                    || !perception.screenCaptureAuthorized
                    ? "eye.slash.fill" : "eye.fill",
                text: watchingChipText)
        case .bubble:
            if let latest = intelligence.liveSprouts.first {
                sproutBubble(latest)
            }
        case .replyBubble:
            if let suggestion = intelligence.replySuggestion {
                replyBubble(suggestion)
            }
        case .voiceBubble:
            PetVoiceBubbleView(voice: voice, settings: settings)
        case .none:
            Color.clear
        }
    }

    private func attachChip(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Theme.accent, in: Circle())
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(width: cardWidth, height: 44)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
    }

    /// Reply-sprout bubble: "要我帮你拟回复吗？可以这样回：…"
    /// Copy-only by design — no fill, no send, ever. Dismiss
    /// snoozes (ReplySproutPolicy); alternatives copy on tap.
    private func replyBubble(
        _ suggestion: ReplySuggestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.accent)
                Text(l.t("reply.bubbleTitle"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    controller.dismissedSproutID = suggestion.id
                    intelligence.dismissReplySuggestion()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(l.t("reply.dismissHint"))
            }
            Text(suggestion.reply)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(suggestion.alternatives, id: \.self) { alt in
                Button {
                    intelligence.copyReplySuggestion(alt)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName:
                            intelligence.replyCopiedText == alt
                                ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .bold))
                        Text(alt).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                Button {
                    intelligence.copyReplySuggestion(suggestion.reply)
                } label: {
                    Label(
                        intelligence.replyCopiedText
                            == suggestion.reply
                            ? l.t("reply.copied")
                            : l.t("reply.copy"),
                        systemImage:
                            intelligence.replyCopiedText
                                == suggestion.reply
                                ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Text(l.t("reply.copyOnlyShort"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: cardWidth, height: 196, alignment: .topLeading)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Theme.accentBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
    }

    private func sproutBubble(_ item: LiveSproutItem) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: item.isCopilotAnswer ? "sparkles" : "leaf.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(item.isCopilotAnswer ? Theme.accent : .green)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.answer)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button {
                controller.dismissedSproutID = item.id
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: cardWidth, height: 84, alignment: .topLeading)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Theme.accentBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
        .onTapGesture {
            controller.dismissedSproutID = item.id
            controller.openMainWindow()
            session.returnToLiveSession()
        }
    }
}

/// Chat panel: key-capable (typing) but never main, and
/// nonactivating so opening it does not pull Resona in front
/// of the window being discussed.
private final class PetChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// "问问它" chat panel content: a small chat window beside the
/// pet — message stream with Q&A bubbles, context status line
/// (what it is watching / whether screen text may go to the
/// model), copy on every answer, input at the bottom (Return
/// sends, Shift+Return newlines, IME composition respected).
/// Fixed card size from PetAuxContentSize.chatCard; appearance
/// follows the system via semantic colours/materials.
/// Suggestion only — nothing is filled into any app or sent.

/// Opaque brand palette for the ask-pet chat card. The old
/// regularMaterial + tertiary/subtleFill styling washed out to
/// grey over arbitrary windows and secondary text was hard to
/// read; every colour here is solid indigo/cyan-tinted with
/// checked contrast in both appearances.
private struct PetChatPalette {
    let cardTop: Color
    let cardBottom: Color
    let primaryText: Color
    let secondaryText: Color
    let placeholder: Color
    let assistantBubble: Color
    let assistantBorder: Color
    let inputFill: Color
    let inputBorder: Color
    let divider: Color
    let chipFill: Color
    let chipText: Color
    let accentText: Color
    let cardBorder: Color
    let disabledFill: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            cardTop = Color(red: 0.13, green: 0.13, blue: 0.25)
            cardBottom = Color(red: 0.07, green: 0.07, blue: 0.16)
            primaryText = Color(red: 0.96, green: 0.96, blue: 1.0)
            secondaryText = Color(red: 0.78, green: 0.79, blue: 0.90)
            placeholder = Color(red: 0.68, green: 0.69, blue: 0.84)
            assistantBubble = Color(red: 0.18, green: 0.19, blue: 0.34)
            assistantBorder = Color(red: 0.35, green: 0.75, blue: 0.85)
                .opacity(0.45)
            inputFill = Color(red: 0.15, green: 0.15, blue: 0.29)
            inputBorder = Color(red: 0.45, green: 0.48, blue: 0.95)
                .opacity(0.65)
            divider = Color.white.opacity(0.16)
            chipFill = Color(red: 0.18, green: 0.19, blue: 0.34)
            chipText = Color(red: 0.65, green: 0.95, blue: 1.0)
            accentText = Color(red: 0.55, green: 0.90, blue: 1.0)
            cardBorder = Color(red: 0.35, green: 0.75, blue: 0.85)
                .opacity(0.40)
            disabledFill = Color(red: 0.30, green: 0.31, blue: 0.45)
        } else {
            cardTop = .white
            cardBottom = Color(red: 0.93, green: 0.94, blue: 1.0)
            primaryText = Color(red: 0.09, green: 0.09, blue: 0.20)
            secondaryText = Color(red: 0.27, green: 0.28, blue: 0.44)
            placeholder = Color(red: 0.40, green: 0.41, blue: 0.58)
            assistantBubble = .white
            assistantBorder = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.22)
            inputFill = .white
            inputBorder = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.45)
            divider = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.16)
            chipFill = .white
            chipText = Color(red: 0.24, green: 0.20, blue: 0.78)
            accentText = Color(red: 0.24, green: 0.20, blue: 0.78)
            cardBorder = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.35)
            disabledFill = Color(red: 0.72, green: 0.73, blue: 0.85)
        }
    }

    /// Indigo -> blue user bubble; white text stays readable
    /// across the whole gradient. Cyan lives in accents.
    var userGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.31, green: 0.27, blue: 0.90),
                     Color(red: 0.15, green: 0.39, blue: 0.92)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var brandGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.36, green: 0.32, blue: 0.95),
                     Color(red: 0.05, green: 0.65, blue: 0.80)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var cardGradient: LinearGradient {
        LinearGradient(colors: [cardTop, cardBottom],
                       startPoint: .top, endPoint: .bottom)
    }
}

private struct PetChatContainerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var voice: PetVoiceStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ""
    @State private var copiedID: UUID?

    private var pal: PetChatPalette { PetChatPalette(colorScheme) }

    private var l: L10n { settings.l10n }
    private var running: Bool {
        intelligence.state(for: .copilot).isRunning
    }
    private var canSend: Bool {
        !running
            && !draft.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
    }
    /// Screen text would actually go out with the next question:
    /// gate on, not paused, fresh frame of the attached window
    /// (mirrors AppState.askPetAboutAttachedWindow).
    private var contextLive: Bool {
        settings.screenTextToLLMEnabled
            && !perception.watchingPaused
            && perception.attached != nil
            && perception.latestScreenEntry.map {
                $0.appName == perception.attached?.appName
                    && Date().timeIntervalSince($0.capturedAt) < 120
            } == true
    }
    private var statusText: String {
        guard let attached = perception.attached else {
            return l.t("askPet.detached")
        }
        if perception.watchingPaused {
            return l.tf("attach.pausedWatching",
                        attached.sourceLabel)
        }
        return l.tf("attach.watching", attached.sourceLabel)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(pal.divider).frame(height: 1)
            messageStream
            Rectangle().fill(pal.divider).frame(height: 1)
            inputBar
        }
        .frame(width: CGFloat(PetAuxContentSize.chatCard.width),
               height: CGFloat(PetAuxContentSize.chatCard.height))
        .background(pal.cardGradient,
                    in: RoundedRectangle(cornerRadius: 20,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20,
                                  style: .continuous)
            .stroke(pal.cardBorder, lineWidth: 1))
        .shadow(color: Color(red: 0.10, green: 0.08, blue: 0.35)
                    .opacity(0.30),
                radius: 18, y: 6)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
        .onExitCommand { controller.closeChat() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(pal.brandGradient, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(l.tf("askPet.title", voice.petName))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pal.primaryText)
                HStack(spacing: 4) {
                    Circle()
                        .fill(contextLive
                              ? Color(red: 0.05, green: 0.75, blue: 0.80)
                              : pal.placeholder)
                        .frame(width: 7, height: 7)
                    Text(statusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pal.secondaryText)
                        .lineLimit(1)
                }
                Text(l.t(contextLive ? "askPet.contextOn"
                         : "askPet.contextOff"))
                    .font(.caption)
                    .foregroundStyle(pal.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            // Spoken-reply switch, synced with Settings
            // (settings.petSpeechEnabled): off = text only.
            // Turning it off mid-answer interrupts speech via
            // the settings sink in PetVoiceWiring.
            Button {
                settings.petSpeechEnabled.toggle()
            } label: {
                Image(systemName: settings.petSpeechEnabled
                      ? "speaker.wave.2.fill"
                      : "speaker.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(settings.petSpeechEnabled
                                     ? pal.accentText
                                     : pal.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(pal.chipFill, in: Circle())
                    .overlay(Circle().stroke(pal.divider,
                                             lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.t(settings.petSpeechEnabled
                      ? "askPet.speechOn" : "askPet.speechOff"))
            if !intelligence.petChatMessages.isEmpty {
                Button {
                    intelligence.clearPetChat()
                    copiedID = nil
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pal.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(pal.chipFill, in: Circle())
                        .overlay(Circle().stroke(pal.divider,
                                                 lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l.t("askPet.clear"))
            }
            Button {
                controller.closeChat()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(pal.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(pal.chipFill, in: Circle())
                    .overlay(Circle().stroke(pal.divider,
                                             lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.t("askPet.close"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var messageStream: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 10) {
                    if intelligence.petChatMessages.isEmpty {
                        emptyState
                    }
                    ForEach(intelligence.petChatMessages) { message in
                        bubble(message).id(message.id)
                    }
                    if running {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(l.t("askPet.thinking"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(pal.secondaryText)
                            Spacer(minLength: 0)
                        }
                        .id("pet-chat-thinking")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onChange(of: intelligence.petChatMessages.count) {
                scrollToBottom(proxy)
            }
            .onChange(of: running) {
                scrollToBottom(proxy)
            }
            .onAppear { scrollToBottom(proxy) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) {
                if running {
                    proxy.scrollTo("pet-chat-thinking",
                                   anchor: .bottom)
                } else if let last =
                    intelligence.petChatMessages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(pal.brandGradient, in: Circle())
            Text(l.t("askPet.emptyTitle"))
                .font(.callout.weight(.semibold))
                .foregroundStyle(pal.primaryText)
            HStack(spacing: 6) {
                exampleChip(l.t("askPet.example1"))
                exampleChip(l.t("askPet.example2"))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 72)
    }

    private func exampleChip(_ text: String) -> some View {
        Button {
            draft = text
            controller.focusChatInput()
        } label: {
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(pal.chipText)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(pal.chipFill, in: Capsule())
                .overlay(Capsule()
                    .stroke(pal.inputBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func bubble(_ message: PetChatMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 36)
                Text(message.text)
                    .font(.callout)
                    .lineSpacing(2)
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(pal.userGradient,
                                in: RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous))
                    .shadow(color: Color(red: 0.31, green: 0.27,
                                         blue: 0.90).opacity(0.30),
                            radius: 6, y: 2)
            }
        case .assistant, .error:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: message.role == .error
                      ? "exclamationmark.triangle.fill"
                      : "sparkles")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(
                        message.role == .error
                            ? AnyShapeStyle(Color.orange)
                            : AnyShapeStyle(pal.brandGradient),
                        in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.text)
                        .font(.callout)
                        .lineSpacing(2)
                        .foregroundStyle(pal.primaryText)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            message.role == .error
                                ? Color.orange.opacity(0.16)
                                : pal.assistantBubble,
                            in: RoundedRectangle(
                                cornerRadius: 16,
                                style: .continuous))
                        .overlay(RoundedRectangle(
                            cornerRadius: 16, style: .continuous)
                            .stroke(message.role == .error
                                    ? Color.orange.opacity(0.55)
                                    : pal.assistantBorder,
                                    lineWidth: 1))
                    if message.role == .assistant {
                        Button {
                            copy(message)
                        } label: {
                            Label(
                                copiedID == message.id
                                    ? l.t("reply.copied")
                                    : l.t("reply.copy"),
                                systemImage: copiedID == message.id
                                    ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(pal.accentText)
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 4)
                    }
                }
                Spacer(minLength: 24)
            }
        }
    }

    private func copy(_ message: PetChatMessage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(message.text, forType: .string)
        copiedID = message.id
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(l.t("askPet.placeholder"))
                        .font(.callout)
                        .foregroundStyle(pal.placeholder)
                        .lineLimit(2)
                        .padding(.leading, 5)
                        .padding(.top, 3)
                        .allowsHitTesting(false)
                }
                PetChatInputView(
                    text: $draft,
                    focusSeq: controller.chatFocusSeq,
                    onSend: send,
                    onEscape: { controller.closeChat() })
                    .frame(height: 40)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(pal.inputFill,
                        in: RoundedRectangle(cornerRadius: 14,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14,
                                      style: .continuous)
                .stroke(pal.inputBorder, lineWidth: 1.5))
            Button {
                if voice.isCommandListening {
                    voice.cancelVoiceInput()
                } else {
                    voice.beginVoiceInput()
                }
            } label: {
                Image(systemName: voice.isCommandListening
                      ? "waveform" : "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(voice.isCommandListening
                                     ? Color.red : pal.accentText)
                    .frame(width: 34, height: 34)
                    .background(pal.chipFill, in: Circle())
                    .overlay(Circle()
                        .stroke(pal.inputBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.tf("voice.talk", voice.petName))
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(
                        canSend
                            ? AnyShapeStyle(pal.brandGradient)
                            : AnyShapeStyle(pal.disabledFill),
                        in: Circle())
                    .shadow(color: canSend
                            ? Color(red: 0.36, green: 0.32,
                                    blue: 0.95).opacity(0.35)
                            : .clear,
                            radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help(l.t("askPet.send"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private func send() {
        let question = draft.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running else { return }
        // Only clear the draft once the turn is accepted; a
        // busy Copilot used to silently swallow the question
        // after the input had already been wiped.
        guard appState.askPetAboutAttachedWindow(question)
        else { return }
        draft = ""
        copiedID = nil
        controller.focusChatInput()
    }
}

/// Chat input: NSTextView so Return sends, Shift+Return inserts
/// a newline, and Chinese IME composition keeps its Return
/// (candidate confirm never sends half-composed text).
private struct PetChatInputView: NSViewRepresentable {
    @Binding var text: String
    var focusSeq: Int
    var onSend: () -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSend: onSend,
                    onEscape: onEscape)
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      nsView: NSScrollView,
                      context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 240, height: 40)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.insertionPointColor =
            NSColor(red: 0.36, green: 0.32, blue: 0.95, alpha: 1)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 2, height: 3)
        // Fixed geometry inside the fixed-size panel: a
        // vertically-resizable text view growing with typed
        // lines feeds SwiftUI/AppKit size negotiation (the
        // constraint-recursion crash family). The scroll
        // view scrolls; the text view never resizes.
        textView.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        textView.autoresizingMask = [.width, .height]
        textView.minSize = NSSize(width: 0, height: 40)
        textView.maxSize = NSSize(width: 10_000, height: 40)
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = true
        scroll.documentView = textView
        context.coordinator.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSend = onSend
        context.coordinator.onEscape = onEscape
        guard let textView = context.coordinator.textView else {
            return
        }
        // Never overwrite the text view while the user is
        // typing/composing: this view re-evaluates on every
        // pet tick (gaze/strand @Published), and writing the
        // binding back wiped IME marked text mid-composition
        // (Chinese input never landed) and could recurse
        // through textDidChange. External changes (send
        // clears the draft, example chips fill it) apply
        // only when not composing.
        if textView.string != text, !textView.hasMarkedText(),
           text.isEmpty
            || textView.string == context.coordinator.lastSyncedText
            || textView.window?.firstResponder !== textView {
            textView.string = text
        }
        context.coordinator.lastSyncedText = textView.string
        if context.coordinator.lastFocusSeq != focusSeq {
            context.coordinator.lastFocusSeq = focusSeq
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        var onSend: () -> Void
        var onEscape: () -> Void
        weak var textView: NSTextView?
        var lastFocusSeq = -1
        var lastSyncedText = ""

        init(text: Binding<String>, onSend: @escaping () -> Void,
             onEscape: @escaping () -> Void) {
            _text = text
            self.onSend = onSend
            self.onEscape = onEscape
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            lastSyncedText = textView.string
            if text != textView.string {
                text = textView.string
            }
        }

        func textView(_ textView: NSTextView,
                      doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector
                == #selector(NSResponder.cancelOperation(_:)) {
                onEscape()
                return true
            }
            guard commandSelector
                    == #selector(NSResponder.insertNewline(_:))
            else { return false }
            // IME composing: Return confirms the candidate.
            if textView.hasMarkedText() { return false }
            // Sync the binding from the text view first: the
            // draft may lag the final keystrokes.
            if text != textView.string {
                text = textView.string
            }
            if NSApp.currentEvent?.modifierFlags
                .contains(.shift) == true {
                textView.insertNewline(nil)
                return true
            }
            onSend()
            return true
        }
    }
}

private struct OctopusSpriteView: View {
    @ObservedObject var meter: LiveMeterState
    let behaviour: PetBehaviour
    let isRecording: Bool
    let isPaused: Bool
    let isThinking: Bool
    let isWhispering: Bool
    let hasSprout: Bool
    let isHovered: Bool
    let isDropTargeted: Bool
    let isPatting: Bool
    let hasUpdate: Bool
    var isWatching: Bool = false
    var attachedEdge: AttachEdge? = nil
    let gazeOffset: CGSize
    let squash: Double
    let tentacleLagX: Double
    var faceSlosh: CGSize = .zero
    var tentacleOffsets: [Double] = []
    let crawlPhase: Double
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var perception: PerceptionStore
    var outfit: PetOutfit? = nil
    var charGrabSeq: Int = 0
    var charGrabSample: String = ""
    let activityLively: Bool

    var body: some View {
        // Tako-style goo soft body (GooPetView.swift): liquid-fused
        // body/legs/strands/arm, spring skin, full expression and
        // idle-mischief set, cyan headphone as the state indicator.
        // Behaviour rules stay in the controller.
        GooPetRepresentable(state: GooPetState(
            behaviour: behaviour,
            isRecording: isRecording,
            isPaused: isPaused,
            isThinking: isThinking,
            isWhispering: isWhispering,
            hasSprout: hasSprout,
            isHovered: isHovered,
            isDropTargeted: isDropTargeted,
            isPatting: isPatting,
            hasUpdate: hasUpdate,
            isWatching: isWatching,
            attachedEdge: attachedEdge,
            attachedSide: perception.attachedSide,
            previewEdge: perception.previewEdge,
            previewSide: perception.previewSide,
            previewStrength: AttachGeometry.magnetStrength(
                distance: perception.previewDistance),
            strandLengths: controller.strandLengths,
            strandDirection: controller.strandDirection,
            gazeOffset: gazeOffset,
            squash: squash,
            tentacleLagX: tentacleLagX,
            faceSlosh: faceSlosh,
            crawlPhase: crawlPhase,
            level: isRecording ? max(meter.systemLevel, meter.micLevel) : 0,
            velocity: controller.petVelocity,
            cursorOffset: controller.cursorOffset,
            activityLively: activityLively,
            isMenuOpen: controller.isMenuOpen || controller.confirmStop,
            outfit: outfit,
            charGrabSeq: charGrabSeq,
            charGrabSample: charGrabSample,
            pokeCount: controller.pokeCount,
            patCount: controller.patCount,
            impactCount: controller.impactCount,
            impactNormal: controller.impactNormal,
            impactSpeed: controller.impactSpeed,
            impactIsFloor: controller.impactIsFloor,
            dropCount: controller.dropCount))
    }
}
