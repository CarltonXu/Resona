import AppKit
import Combine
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
/// (and an open menu/bubble) is interactive. Double-click starts
/// recording; double-clicking during a recording asks for confirmation
/// instead of stopping outright (accidental-stop guard).
@MainActor
final class OctopusPetController: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: NSPanel?
    /// Menu/confirm/bubble/chip panel, placed by PetAuxGeometry
    /// so it is fully on-screen and never covers the pet.
    private var auxPanel: NSPanel?
    /// Flowing monitoring border around the attached window.
    private var borderPanel: NSPanel?
    private var borderView: AttachBorderView?
    private weak var appState: AppState?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?

    @Published var isHovered = false
    @Published var isDragging = false
    @Published var isMenuOpen = false {
        didSet { if !isMenuOpen { outfitExpanded = false } }
    }
    /// Wardrobe choices expanded inside the quick menu.
    @Published var outfitExpanded = false
    @Published var isDropTargeted = false
    @Published var gazeOffset: CGSize = .zero
    @Published var dismissedSproutID: UUID?
    /// Double-click during recording opens this confirmation (menu row).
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
        width: PetMenuLayout.chipContentSize.width,
        height: PetMenuLayout.chipContentSize.height)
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
            // One step above the menu bar (mainMenu = 24;
            // .floating = 3 draws *under* it): the body may hug
            // the very top of the screen (mixedBounds) and must
            // stay visible inside the menu-bar strip. It does
            // not steal menu clicks — transparent areas are
            // click-through (updateClickThrough), only the body
            // itself takes the click, and the panel never
            // becomes key (nonactivating).
            panel.level = NSWindow.Level(
                rawValue: NSWindow.Level.mainMenu.rawValue + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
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
        panel?.orderFrontRegardless()
        startTicking()
    }

    func hide() {
        // A hidden pet watches nothing: detach on hide so the
        // binding never outlives its visible indicator.
        appState?.perception.detach(reason: .manual)
        isMenuOpen = false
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
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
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

    /// Display set changed (unplug/rearrange): never leave the pet
    /// stranded off-screen.
    func reclampToScreens() {
        guard let panel, panel.isVisible else { return }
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

    /// A click on the body is a poke, answered at once (the menu
    /// still opens on the same click, as before).
    func pressPet() {
        pokeCount += 1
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
                let grip = AttachGeometry.gripOverlap
                let inside = appState.perception.attachedSide == .inside
                switch edge {
                case .left:
                    strandAnchor = NSPoint(
                        x: inside ? sprite.minX + grip : sprite.maxX - grip,
                        y: sprite.midY)
                case .right:
                    strandAnchor = NSPoint(
                        x: inside ? sprite.maxX - grip : sprite.minX + grip,
                        y: sprite.midY)
                case .top:
                    strandAnchor = NSPoint(
                        x: sprite.midX,
                        y: inside ? sprite.maxY - grip : sprite.minY + grip)
                case .bottom:
                    strandAnchor = NSPoint(
                        x: sprite.midX,
                        y: inside ? sprite.minY + grip : sprite.maxY - grip)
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
                let closeness = petClamp(
                    1 - snap.placement.distance / 190, 0, 1)
                let pull = 0.2 * closeness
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
    // One timer, tiered by PetFramePolicy: 60Hz only while dragged /
    // thrown / crawling / reacting, 20Hz idle. Canvas redraws follow
    // the same tiers, so an idle pet costs ~20 wakeups/s plus a 20fps
    // small canvas.

    private func startTicking() {
        lastTick = Date()
        ensureTickRate(force: true)
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
        tickInterval = 0
    }

    private func ensureTickRate(force: Bool = false) {
        let interval = PetFramePolicy.tickInterval(
            behaviour: machine.state,
            isAttached: appState?.perception.isAttached ?? false)
        guard force || interval != tickInterval else { return }
        tickInterval = interval
        tickTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        guard let panel, panel.isVisible, let appState else { return }
        let now = Date()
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

        updateDragSpring(dt: dt, panel: panel)
        updateLatch(panel: panel)
        updatePeek(appState: appState)
        updateAttachFollow(appState: appState, panel: panel)
        updateStandingFollow(appState: appState, panel: panel, now: now)
        updateCrawl(dt: dt, panel: panel)
        updatePhysics(dt: dt, panel: panel)
        updateGazeAndPat(panel: panel, now: now)
        updateClickThrough(panel: panel, appState: appState)
        updateAuxPanel(appState: appState, panel: panel)
        updateBorderPanel(appState: appState)
        if isPatting && now >= patUntil { isPatting = false }
        ensureTickRate()
    }

    /// Attached follow: poll the bound window and keep the sprite
    /// glued to its edge through moves/resizes. Window closed /
    /// minimized / hidden detaches inside PerceptionStore with a
    /// notice; the pet simply stays where it is, free again.
    private func updateAttachFollow(appState: AppState, panel: NSPanel) {
        guard appState.perception.isAttached, !isDragging,
              latchTo == nil, machine.state != .thrown else { return }
        let screens = petScreens()
        let action = appState.perception.pollFollow(
            spriteSize: PetSize(width: Double(Self.spriteWidth),
                                height: Double(Self.spriteHeight)),
            screens: screens)
        if case .follow(let spriteOrigin) = action {
            let origin = panelOrigin(forSpriteOrigin: spriteOrigin)
            if abs(origin.x - panel.frame.origin.x) > 0.5
                || abs(origin.y - panel.frame.origin.y) > 0.5 {
                panel.setFrameOrigin(origin)
                physics.position = PetPoint(x: origin.x, y: origin.y)
            }
        }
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
        guard now.timeIntervalSince(lastStandingPoll) >= 0.066 else { return }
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

    // MARK: Auxiliary panel (menu / confirm / bubble / chip)

    private func makeAuxPanel(appState: AppState) {
        let size = NSSize(width: auxSize.width, height: auxSize.height)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.minSize = size
        panel.maxSize = size
        let hosting = PetAuxHostingView(
            rootView: PetAuxContainerView(
                controller: self, settings: appState.settings,
                setup: appState.setup,
                perception: appState.perception)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.intelligence))
        // Same crash-avoidance contract as the pet panel: fixed
        // size, no SwiftUI size negotiation, autoresizing only.
        // Size changes happen only on menu-variant transitions,
        // to another fixed size from PetMenuLayout.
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
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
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
        guard let auxPanel else { return }
        let perception = appState.perception
        let kind: PetAuxKind
        let contentSize: PetSize
        if confirmStop {
            kind = .confirm
            contentSize = PetMenuLayout.contentSize(
                elements: PetMenuLayout.confirmElements())
        } else if isMenuOpen {
            kind = .menu
            contentSize = PetMenuLayout.contentSize(
                elements: PetMenuLayout.elements(
                    flags: menuFlags(appState: appState)))
        } else if perception.previewLabel != nil {
            kind = .chipPreview
            contentSize = PetMenuLayout.chipContentSize
        } else if perception.notice != nil {
            kind = .chipNotice
            contentSize = PetMenuLayout.chipContentSize
        } else if let latest = appState.intelligence.liveSprouts.first,
                  dismissedSproutID != latest.id {
            kind = .bubble
            contentSize = PetMenuLayout.bubbleContentSize
        } else if perception.isAttached {
            kind = .chipWatching
            contentSize = PetMenuLayout.chipContentSize
        } else {
            kind = .none
            contentSize = PetMenuLayout.chipContentSize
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
        // Chips are read-only indicators: click-through. Menu,
        // confirm and bubble take their own clicks (the hosting
        // view rejects the transparent shadow ring).
        let clickThrough = kind == .chipPreview || kind == .chipNotice
            || kind == .chipWatching
        if auxPanel.ignoresMouseEvents != clickThrough {
            auxPanel.ignoresMouseEvents = clickThrough
        }
        if !auxPanel.isVisible {
            auxPanel.orderFrontRegardless()
            // Keep the pet itself on top of its own menu/border.
            panel.orderFrontRegardless()
        }
    }

    private func menuFlags(appState: AppState) -> PetMenuFlags {
        PetMenuFlags(
            isActive: appState.session.isActive,
            whisperAvailable: appState.setup.hasMicrophoneDevice
                && appState.intelligence.isConfigured,
            attached: appState.perception.isAttached,
            permissionNeeded: !appState.perception.screenCaptureAuthorized,
            continuousWatching: appState.perception.continuousWatchingEnabled,
            watchingPaused: appState.perception.watchingPaused,
            outfitRow: true,
            outfitExpanded: outfitExpanded)
    }

    /// Flowing border on the attached window's four edges.
    /// Click-through, below the pet, gone on detach/hide.
    private func updateBorderPanel(appState: AppState) {
        guard let borderPanel, let borderView else { return }
        guard appState.perception.isAttached,
              let windowFrame = appState.perception.attachedWindowFrame
        else {
            if borderPanel.isVisible { borderPanel.orderOut(nil) }
            return
        }
        let perception = appState.perception
        borderView.setMode(
            perception.watchingPaused
                || !perception.screenCaptureAuthorized ? .paused
            : perception.isOCRRunning
                || appState.session.isRecording ? .active
            : .watching)
        let frame = NSRect(
            x: windowFrame.origin.x - 4, y: windowFrame.origin.y - 4,
            width: windowFrame.size.width + 8,
            height: windowFrame.size.height + 8)
        if abs(borderPanel.frame.origin.x - frame.origin.x) > 0.5
            || abs(borderPanel.frame.origin.y - frame.origin.y) > 0.5
            || abs(borderPanel.frame.size.width - frame.size.width) > 0.5
            || abs(borderPanel.frame.size.height - frame.size.height) > 0.5 {
            borderPanel.setFrame(frame, display: false)
            borderView.frame = NSRect(origin: .zero, size: frame.size)
        }
        if !borderPanel.isVisible {
            borderPanel.orderFrontRegardless()
            borderView.refreshAnimation()
            panel?.orderFrontRegardless()
        }
    }
}

/// What the auxiliary panel shows, in priority order.
enum PetAuxKind: Equatable {
    case none, menu, confirm, chipPreview, chipNotice, chipWatching, bubble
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
/// velocity tracking for throws), clean clicks open the menu, double-click
/// goes through PetDoubleClickPolicy. Hit-testing rejects transparent
/// sprite corners so they never swallow clicks.
private struct PetMouseCatcher: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.controller = controller
        view.onSingleClick = onSingleClick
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
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }

    final class CatcherView: NSView {
        weak var controller: OctopusPetController?
        var onSingleClick: (() -> Void)?
        var onDoubleClick: (() -> Void)?

        private var dragStartMouse: NSPoint = .zero
        private var dragStartOrigin: NSPoint = .zero
        private var didDrag = false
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
            samples = [(event.timestamp, dragStartMouse)]
        }

        override func mouseDragged(with event: NSEvent) {
            guard window != nil else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartMouse.x
            let dy = current.y - dragStartMouse.y
            if !didDrag && hypot(dx, dy) > 3.5 {
                didDrag = true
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
                onSingleClick?()
            }
        }

        override func rightMouseUp(with event: NSEvent) {
            onSingleClick?()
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
                        day: parts.day ?? 1)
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
                onSingleClick: {
                    perception.refreshPermissions()
                    controller.clearConfirmStop()
                    controller.isMenuOpen.toggle()
                },
                onDoubleClick: {
                    // PetDoubleClickPolicy: idle starts; active asks
                    // first (no more accidental stops); finalizing
                    // ignores.
                    switch PetDoubleClickPolicy.decide(
                        isActive: session.isActive,
                        isFinalizing: session.isFinalizing) {
                    case .startRecording:
                        controller.isMenuOpen = false
                        if setup.hasMicrophoneDevice {
                            session.toggleMemo()
                        } else {
                            session.toggle()
                        }
                    case .confirmStop:
                        controller.isMenuOpen = false
                        controller.requestConfirmStop()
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

/// Auxiliary panel content: quick menu / confirm-stop / sprout
/// bubble / attach chip. Element heights are fixed and mirror
/// PetMenuLayout exactly, so the fixed-size panel the
/// controller places always contains the whole card.
private struct PetAuxContainerView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var setup: SetupStore
    @ObservedObject var perception: PerceptionStore

    private var l: L10n { settings.l10n }
    private func outfitLabel(_ choice: PetOutfitChoice) -> String {
        switch choice {
        case .occasions: return l.t("pet.outfitOccasions")
        case .corgi: return l.t("pet.outfitCorgi")
        case .santa: return l.t("pet.outfitSanta")
        case .whale: return l.t("pet.outfitWhale")
        case .none: return l.t("pet.outfitNone")
        }
    }
    private var outfitChoice: PetOutfitChoice {
        PetOutfitChoice.from(rawValue: settings.petOutfitChoice)
    }
    private var cardWidth: CGFloat { CGFloat(PetMenuLayout.cardWidth) }
    private var cardHeight: CGFloat {
        controller.auxSize.height
            - CGFloat(PetAuxGeometry.shadowMargin * 2)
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
        case .confirm:
            confirmStopMenu
        case .menu:
            quickMenu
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
                text: perception.attached.map {
                    l.tf(perception.watchingPaused
                         ? "attach.pausedWatching"
                         : !perception.screenCaptureAuthorized
                         ? "attach.watchingNoPermission"
                         : "attach.watching",
                         $0.sourceLabel)
                } ?? "")
        case .bubble:
            if let latest = intelligence.liveSprouts.first {
                sproutBubble(latest)
            }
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

    private func menuCard<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: CGFloat(PetMenuLayout.spacing)) { content() }
            .padding(CGFloat(PetMenuLayout.padding))
            .frame(width: cardWidth,
                   height: controller.auxScrollable ? nil : cardHeight,
                   alignment: .top)
            .background(.regularMaterial,
                        in: RoundedRectangle(cornerRadius: 14,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14,
                                      style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
            .padding(CGFloat(PetAuxGeometry.shadowMargin))
    }

    private func menuDivider() -> some View {
        Divider().opacity(0.5)
            .frame(height: CGFloat(PetMenuElement.divider.height))
    }

    /// Accidental-stop guard: double-click during recording
    /// lands here instead of stopping.
    private var confirmStopMenu: some View {
        menuCard {
            Text(l.t("pet.confirmStop"))
                .font(.caption.weight(.semibold))
                .frame(height: CGFloat(PetMenuElement.title.height))
            petMenuRow(
                title: l.t("pet.confirmStopYes"),
                icon: "stop.fill",
                color: Theme.recordRed
            ) {
                controller.clearConfirmStop()
                session.stop()
            }
            petMenuRow(
                title: l.t("pet.confirmStopNo"),
                icon: "record.circle",
                color: Theme.accent
            ) {
                controller.clearConfirmStop()
            }
        }
    }

    private var quickMenu: some View {
        menuCard {
            if session.isActive {
                HStack(spacing: 8) {
                    Circle()
                        .fill(session.isRecording
                              ? Theme.recordRed : Color.orange)
                        .frame(width: 7, height: 7)
                    LiveElapsedText(meter: session.meter)
                        .font(.caption.monospacedDigit().weight(.semibold))
                    Spacer()
                    Button {
                        session.togglePause()
                    } label: {
                        Image(systemName: session.isPaused
                              ? "play.fill" : "pause.fill")
                            .font(.caption.weight(.semibold))
                            .frame(width: 24, height: 24)
                            .background(Theme.accentTint, in: Circle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        session.stop()
                        controller.isMenuOpen = false
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.recordRed)
                            .frame(width: 24, height: 24)
                            .background(Theme.recordRed.opacity(0.15),
                                        in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .frame(height: CGFloat(PetMenuElement.header.height))

                if setup.hasMicrophoneDevice && intelligence.isConfigured {
                    petMenuRow(
                        title: session.isWhisperListening
                            ? l.t("copilot.listening")
                            : l.t("copilot.whisper"),
                        icon: session.isWhisperListening
                            ? "waveform.circle.fill" : "sparkles",
                        color: session.isWhisperListening
                            ? Theme.memoAccent : Theme.accent
                    ) {
                        session.toggleWhisperCopilot()
                    }
                }
            } else {
                petMenuRow(
                    title: l.t("session.startMeeting"),
                    icon: "mic.fill",
                    color: Theme.accent,
                    disabled: session.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    session.toggle()
                }
                petMenuRow(
                    title: l.t("session.startMemo"),
                    icon: "waveform.badge.mic",
                    color: Theme.memoAccent,
                    disabled: !setup.hasMicrophoneDevice
                        || session.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    session.toggleMemo()
                }
                petMenuRow(
                    title: l.t("import.button"),
                    icon: "square.and.arrow.down",
                    color: Theme.accentSecondary,
                    disabled: !setup.engineReady
                        || session.isImportingMedia
                        || session.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    controller.openMainWindow()
                    session.chooseAndImportMedia()
                }
            }

            menuDivider()

            if let attached = perception.attached {
                HStack(spacing: 6) {
                    Image(systemName: "eye.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.accent)
                    Text(l.tf("attach.watching", attached.sourceLabel))
                        .font(.caption2.weight(.medium))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: CGFloat(PetMenuElement.hint.height))
                if perception.continuousWatchingEnabled {
                    // What it currently sees + privacy boundary,
                    // always visible while continuously watching.
                    Text(perception.latestScreenSummary
                         ?? l.t("attach.screenSummaryEmpty"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity,
                               minHeight: CGFloat(
                                   PetMenuElement.summary.height),
                               alignment: .leading)
                    petMenuRow(
                        title: perception.watchingPaused
                            ? l.t("attach.resumeWatching")
                            : l.t("attach.pauseWatching"),
                        icon: perception.watchingPaused
                            ? "eye.fill" : "eye.slash.fill",
                        color: Theme.accent
                    ) {
                        if perception.watchingPaused {
                            perception.resumeWatching()
                        } else {
                            perception.pauseWatching()
                        }
                    }
                    Text(l.tf("attach.privacyContinuous",
                              settings.screenTextToLLMEnabled
                              ? l.t("attach.llmOn")
                              : l.t("attach.llmOff")))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity,
                               minHeight: CGFloat(
                                   PetMenuElement.privacy.height),
                               alignment: .leading)
                } else {
                    petMenuRow(
                        title: perception.isOCRRunning
                            ? l.t("attach.ocrRunning") : l.t("attach.ocr"),
                        icon: "text.viewfinder",
                        color: Theme.accent,
                        disabled: perception.isOCRRunning
                    ) {
                        perception.captureScreenText()
                    }
                    petMenuRow(
                        title: l.t("attach.enableContinuous"),
                        icon: "eye.fill",
                        color: Theme.accent
                    ) {
                        perception.setContinuousWatchingEnabled(true)
                    }
                }
                if !perception.screenCaptureAuthorized {
                    // Asked once on attach already; from here it
                    // is guidance, not prompts: what is off,
                    // where to turn it on, and the restart that
                    // a fresh grant sometimes needs.
                    Text(l.t("attach.permissionHint"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity,
                               minHeight: CGFloat(
                                   PetMenuElement.privacy.height),
                               alignment: .leading)
                    petMenuRow(
                        title: l.t("attach.permissionOpen"),
                        icon: "lock.shield",
                        color: .orange
                    ) {
                        perception.openScreenCaptureSettings()
                    }
                    petMenuRow(
                        title: l.t("attach.permissionRestart"),
                        icon: "arrow.clockwise",
                        color: .orange,
                        disabled: session.isActive
                    ) {
                        restartApp()
                    }
                }
                petMenuRow(
                    title: l.t("attach.detach"),
                    icon: "pin.slash",
                    color: .secondary
                ) {
                    controller.isMenuOpen = false
                    perception.detach(reason: .manual)
                }
                menuDivider()
            } else {
                Text(l.t("attach.hint"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity,
                           minHeight: CGFloat(PetMenuElement.hint.height),
                           alignment: .leading)
                menuDivider()
            }

            petMenuRow(
                title: l.tf("pet.outfitRow",
                            outfitLabel(outfitChoice)),
                icon: "tshirt",
                color: .red,
                chevron: controller.outfitExpanded
                    ? "chevron.up" : "chevron.down"
            ) {
                controller.outfitExpanded.toggle()
            }
            if controller.outfitExpanded {
                ForEach(PetOutfitChoice.allCases, id: \.rawValue) {
                    choice in
                    petMenuRow(
                        title: outfitLabel(choice),
                        icon: outfitIcon(choice),
                        color: .red,
                        indented: true,
                        checked: choice == outfitChoice
                    ) {
                        settings.petOutfitChoice = choice.rawValue
                        controller.outfitExpanded = false
                    }
                }
            }
            petMenuRow(
                title: l.t("pet.openMain"),
                icon: "macwindow",
                color: .secondary
            ) {
                controller.isMenuOpen = false
                controller.openMainWindow()
            }
        }
    }

    private func outfitIcon(_ choice: PetOutfitChoice) -> String {
        switch choice {
        case .occasions: return "calendar"
        case .corgi: return "dog.fill"
        case .santa: return "party.popper"
        case .whale: return "fish.fill"
        case .none: return "circle.slash"
        }
    }

    /// Relaunch after a fresh Screen Recording grant (TCC
    /// sometimes only applies to a new process). Never while
    /// a session is live — the row is disabled then.
    private func restartApp() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: url, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func petMenuRow(
        title: String,
        icon: String,
        color: Color,
        disabled: Bool = false,
        indented: Bool = false,
        checked: Bool = false,
        chevron: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 22, height: 22)
                    .background(color.opacity(0.12), in: Circle())
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(color)
                }
                if let chevron {
                    Image(systemName: chevron)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, indented ? 22 : 8)
            .padding(.trailing, 8)
            .frame(height: CGFloat(PetMenuElement.row.height))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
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
            previewStrength: max(0, 1 - perception.previewDistance / 150),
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
