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
    private weak var appState: AppState?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?

    @Published var isHovered = false
    @Published var isDragging = false
    @Published var isMenuOpen = false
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
    /// Panel-origin y offset of the feet (sprite padding + stance).
    private static let feetOffset: Double = 22

    private static let originKey = "octopusPetOriginV2"
    static let panelWidth: CGFloat = 240
    static let panelHeight: CGFloat = 310
    static let spriteWidth: CGFloat = 160
    static let spriteHeight: CGFloat = 140
    static let spriteBottomPadding: CGFloat = 6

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
            panel.level = .floating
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
        panel?.orderFrontRegardless()
        startTicking()
    }

    func hide() {
        // A hidden pet watches nothing: detach on hide so the
        // binding never outlives its visible indicator.
        appState?.perception.detach(reason: .manual)
        isMenuOpen = false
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

    private func clampedOrigin(_ origin: NSPoint) -> NSPoint {
        let frame = NSRect(x: origin.x, y: origin.y,
                           width: Self.panelWidth, height: Self.panelHeight)
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        let clamped = PresentationGeometry.clamp(frame: frame.petRect,
                                                 into: screens, margin: 4)
        return NSPoint(x: clamped.origin.x, y: clamped.origin.y)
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
            return NSPoint(x: visible.maxX - Self.panelWidth - 16,
                           y: visible.minY + 18)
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
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        guard let screen = PresentationGeometry.bestScreen(
            for: panel.frame.petRect, in: screens) else { return nil }
        return PetRect(
            origin: PetPoint(x: screen.minX + 4, y: screen.minY + 4),
            size: PetSize(width: max(0, screen.size.width - Double(Self.panelWidth) - 8),
                          height: max(0, screen.size.height - Double(Self.panelHeight) - 8)))
    }

    /// Sprite frame in panel coordinates (y-up, AppKit style).
    private func spriteFrame() -> NSRect {
        let peekOffset: CGFloat = peekActive ? 46 : 0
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
                switch edge {
                case .left:
                    strandAnchor = NSPoint(x: sprite.maxX - grip,
                                           y: sprite.midY)
                case .right:
                    strandAnchor = NSPoint(x: sprite.minX + grip,
                                           y: sprite.midY)
                case .top:
                    strandAnchor = NSPoint(x: sprite.midX,
                                           y: sprite.minY + grip)
                case .bottom:
                    strandAnchor = NSPoint(x: sprite.midX,
                                           y: sprite.maxY - grip)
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
                ownPID: ProcessInfo.processInfo.processIdentifier),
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
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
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
        let peek = appState.settings.petAutoPeek
            && !appState.perception.isAttached
            && !isHovered && !isDragging && !isMenuOpen && !confirmStop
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

    /// Transparent-area click-through: the panel only takes mouse events
    /// when the cursor is on the body, an open menu/bubble, or mid-drag /
    /// drop. Polling at tick rate (20Hz idle) bounds the cost; the hit
    /// rule itself is PresentationCore's.
    private func updateClickThrough(panel: NSPanel, appState: AppState) {
        let interactive: Bool
        if isDragging || isMenuOpen || confirmStop || isDropTargeted {
            interactive = true
        } else {
            let mouse = NSEvent.mouseLocation
            var onPet = false
            if let normalized = normalizedSpritePoint(mouse) {
                onPet = PetHitTest.isOnBody(normalizedX: normalized.x,
                                            normalizedY: normalized.y)
            }
            if !onPet, hasVisibleBubble(appState: appState) {
                // Bubble/menu zone above the sprite.
                let localX = mouse.x - panel.frame.origin.x
                let localY = mouse.y - panel.frame.origin.y
                onPet = localY > Self.spriteBottomPadding + Self.spriteHeight
                    && localX > 15 && localX < Self.panelWidth - 15
            }
            interactive = onPet
        }
        if panel.ignoresMouseEvents == interactive {
            panel.ignoresMouseEvents = !interactive
        }
        if isHovered != interactive && !isMenuOpen {
            // Hover follows body presence even though events pass through
            // elsewhere; the catcher still refines it while interactive.
            isHovered = interactive && !isDragging
        }
    }

    private func hasVisibleBubble(appState: AppState) -> Bool {
        if appState.perception.isAttached
            || appState.perception.notice != nil
            || appState.perception.previewLabel != nil {
            return true
        }
        guard let latest = appState.intelligence.liveSprouts.first else {
            return false
        }
        return dismissedSproutID != latest.id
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

private struct OctopusPetContainerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore
    @ObservedObject var perception: PerceptionStore

    private var l: L10n { settings.l10n }

    private var shouldPeek: Bool { controller.peekActive }

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            Spacer(minLength: 0)

            if controller.confirmStop {
                confirmStopMenu
                    .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
            } else if controller.isMenuOpen {
                quickMenu
                    .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
            } else if let preview = perception.previewLabel {
                attachChip(icon: "pin.fill", text: preview)
            } else if let notice = perception.notice {
                attachChip(icon: perception.isAttached ? "eye.fill" : "info.circle",
                           text: notice)
            } else if let latestSprout = intelligence.liveSprouts.first,
                      controller.dismissedSproutID != latestSprout.id {
                sproutBubble(latestSprout)
                    .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            } else if let attached = perception.attached {
                // Persistent watching indicator: while bound, the
                // pet always says which window it is looking at.
                attachChip(icon: "eye.fill",
                           text: l.tf("attach.watching", attached.sourceLabel))
            }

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
                    activityLively: PetActivityLevel.from(
                        rawValue: settings.petActivityLevel) == .lively
                )
                .frame(width: OctopusPetController.spriteWidth,
                       height: OctopusPetController.spriteHeight)
                .offset(x: shouldPeek ? 46 : 0)
                .opacity(shouldPeek ? 0.88 : 1.0)

                PetMouseCatcher(
                    controller: controller,
                    onSingleClick: {
                        perception.refreshPermissions()
                        controller.clearConfirmStop()
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                            controller.isMenuOpen.toggle()
                        }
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
                .offset(x: shouldPeek ? 46 : 0)
            }
            .onDrop(of: [.fileURL], isTargeted: $controller.isDropTargeted) { providers in
                controller.reactToDrop()
                return session.handleDroppedMediaProviders(providers)
            }
        }
        .padding(.bottom, 6)
        // Fixed size, never flexible: flexible root sizing inside a
        // hosting panel invites window content-size negotiation on
        // every graph change (see panel setup note).
        .frame(width: OctopusPetController.panelWidth,
               height: OctopusPetController.panelHeight)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: controller.isMenuOpen)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: shouldPeek)
    }

    private func attachChip(icon: String, text: String) -> some View {
        // Compact pill sized to its text (the fixed 210pt bar read as
        // a banner in the v0.14.0 screenshot).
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
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 5)
        .padding(.trailing, 11)
        .padding(.vertical, 5)
        .frame(maxWidth: 218)
        .background(.regularMaterial, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).stroke(Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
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
        .frame(width: 210, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.accentBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .onTapGesture {
            controller.dismissedSproutID = item.id
            controller.openMainWindow()
            session.returnToLiveSession()
        }
    }

    /// Accidental-stop guard: double-click during recording lands here
    /// instead of stopping; the explicit menu stop button is unchanged.
    private var confirmStopMenu: some View {
        VStack(spacing: 5) {
            Text(l.t("pet.confirmStop"))
                .font(.caption.weight(.semibold))
                .padding(.top, 4)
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
        .padding(8)
        .frame(width: 196)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
    }

    private var quickMenu: some View {
        VStack(spacing: 5) {
            if session.isActive {
                HStack(spacing: 8) {
                    Circle()
                        .fill(session.isRecording ? Theme.recordRed : Color.orange)
                        .frame(width: 7, height: 7)
                    LiveElapsedText(meter: session.meter)
                        .font(.caption.monospacedDigit().weight(.semibold))
                    Spacer()
                    Button {
                        session.togglePause()
                    } label: {
                        Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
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
                            .background(Theme.recordRed.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                if setup.hasMicrophoneDevice && intelligence.isConfigured {
                    petMenuRow(
                        title: session.isWhisperListening ? l.t("copilot.listening") : l.t("copilot.whisper"),
                        icon: session.isWhisperListening ? "waveform.circle.fill" : "sparkles",
                        color: session.isWhisperListening ? Theme.memoAccent : Theme.accent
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
                    disabled: !setup.hasMicrophoneDevice || session.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    session.toggleMemo()
                }
                petMenuRow(
                    title: l.t("import.button"),
                    icon: "square.and.arrow.down",
                    color: Theme.accentSecondary,
                    disabled: !setup.engineReady || session.isImportingMedia || session.isFinalizing
                ) {
                    controller.isMenuOpen = false
                    controller.openMainWindow()
                    session.chooseAndImportMedia()
                }
            }

            Divider().opacity(0.5)

            if let attached = perception.attached {
                HStack(spacing: 6) {
                    Image(systemName: "eye.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.accent)
                    Text(l.tf("attach.watching", attached.sourceLabel))
                        .font(.caption2.weight(.medium))
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                petMenuRow(
                    title: perception.isOCRRunning
                        ? l.t("attach.ocrRunning") : l.t("attach.ocr"),
                    icon: "text.viewfinder",
                    color: Theme.accent,
                    disabled: perception.isOCRRunning
                ) {
                    perception.captureScreenText()
                }
                if !perception.screenCaptureAuthorized {
                    petMenuRow(
                        title: l.t("attach.permissionOpen"),
                        icon: "lock.shield",
                        color: .orange
                    ) {
                        perception.openScreenCaptureSettings()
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
                Divider().opacity(0.5)
            } else {
                Text(l.t("attach.hint"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider().opacity(0.5)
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
        .padding(8)
        .frame(width: 196)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
    }

    private func petMenuRow(
        title: String,
        icon: String,
        color: Color,
        disabled: Bool = false,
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
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

/// 2.5D sticker-style illustrated Octopus (KuroCat-inspired crisp dark ink

// MARK: - Character rendering (design "C", procedural Canvas, no sprites)
//
// Indigo gradient dome, curled tentacles with lavender suckers, rosy
// cheeks, and the glowing cyan resonance headphone ring as the state
// indicator: idle breathing glow, recording glow pulsing with the live
// level (+ waveform ticks), Scout sprout flash, whisper lean toward one
// cup, thinking/sleeping/pat/dragged/drop expressions.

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
            previewEdge: perception.previewEdge,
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
            pokeCount: controller.pokeCount,
            patCount: controller.patCount,
            impactCount: controller.impactCount,
            impactNormal: controller.impactNormal,
            impactSpeed: controller.impactSpeed,
            impactIsFloor: controller.impactIsFloor,
            dropCount: controller.dropCount))
    }
}
