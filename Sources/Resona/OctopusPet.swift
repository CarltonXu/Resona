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

    func beginDrag() {
        latchFrom = nil; latchTo = nil; latchStart = nil
        if let panel {
            dragSpring = PetDragSpring(
                position: PetPoint(x: panel.frame.origin.x,
                                   y: panel.frame.origin.y))
            dragTargetOrigin = panel.frame.origin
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
        // Attach preview (blueprint §2.9): while carrying the pet,
        // show which window edge it would snap to on release. Judged
        // at the cursor's target origin, not the spring-lagged panel:
        // the chip must promise where release will actually attach.
        if let appState, let panel {
            _ = appState.perception.previewSnap(
                spriteFrame: spriteScreenFrame(panel: panel,
                                               origin: dragTargetOrigin),
                ownPID: ProcessInfo.processInfo.processIdentifier)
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
            let clamped = clampedOrigin(intendedOrigin)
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
              let target = dragTargetOrigin else { return }
        spring.step(dt: dt, target: PetPoint(x: target.x, y: target.y))
        dragSpring = spring
        panel.setFrameOrigin(NSPoint(x: spring.position.x,
                                     y: spring.position.y))
        physics.position = spring.position
    }

    private func updateLatch(panel: NSPanel) {
        guard let from = latchFrom, let to = latchTo,
              let start = latchStart else { return }
        let duration = 0.38
        let t = Date().timeIntervalSince(start) / duration
        if t >= 1 {
            panel.setFrameOrigin(to)
            latchFrom = nil; latchTo = nil; latchStart = nil
            saveCurrentOrigin()
            return
        }
        let e = PetEasing.easeOutBack(t)
        panel.setFrameOrigin(NSPoint(
            x: from.x + (to.x - from.x) * e,
            y: from.y + (to.y - from.y) * e))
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
        let distance = Double.random(in: 130...280)
        var target = panel.frame.origin.x + direction * distance
        // Near an edge, crawl inward instead of grinding the wall; the
        // floor of the visible frame is the Dock-side perch line.
        if target < bounds.minX + 30 || target > bounds.maxX - 30 {
            target = panel.frame.origin.x - direction * distance
        }
        crawlTargetX = min(max(target, bounds.minX), bounds.maxX)
        crawlStartX = Double(panel.frame.origin.x)
    }

    private func updateCrawl(dt: Double, panel: NSPanel) {
        guard case .crawling = machine.state, let target = crawlTargetX,
              let bounds = originBounds() else { return }
        crawlPhase += dt * 11
        let total = max(abs(target - crawlStartX), 1)
        let progress = 1 - abs(target - Double(panel.frame.origin.x)) / total
        let speed = 66.0 * PetEasing.crawlSpeedFactor(progress: progress)
        let currentX = Double(panel.frame.origin.x)
        let delta = target - currentX
        // Settle onto the floor line while crawling (Dock-side perch).
        let floorY = bounds.minY
        let currentY = Double(panel.frame.origin.y)
        let nextY = currentY + min(max(floorY - currentY, -speed * dt), speed * dt)
        if abs(delta) <= speed * dt {
            panel.setFrameOrigin(NSPoint(x: target, y: nextY))
            crawlTargetX = nil
            machine.finishCrawl()
            behaviour = machine.state
            saveCurrentOrigin()
        } else {
            let nextX = currentX + (delta > 0 ? speed : -speed) * dt
            panel.setFrameOrigin(NSPoint(x: nextX, y: nextY))
        }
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
            physics.step(dt: dt, bounds: bounds)
            panel.setFrameOrigin(NSPoint(x: physics.position.x,
                                         y: physics.position.y))
            if physics.isResting {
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
                    gazeOffset: controller.gazeOffset,
                    squash: controller.squash,
                    tentacleLagX: controller.tentacleLagX,
                    faceSlosh: controller.faceSlosh,
                    tentacleOffsets: controller.tentacleOffsets,
                    crawlPhase: controller.crawlPhase
                )
                .frame(width: OctopusPetController.spriteWidth,
                       height: OctopusPetController.spriteHeight)
                .scaleEffect(controller.isDragging ? 1.06 : (controller.isHovered ? 1.03 : 1.0))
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    let gazeOffset: CGSize
    let squash: Double
    let tentacleLagX: Double
    var faceSlosh: CGSize = .zero
    var tentacleOffsets: [Double] = []
    let crawlPhase: Double

    private var isSleeping: Bool { behaviour == .sleeping }
    private var isDragged: Bool { behaviour == .dragged || behaviour == .thrown }
    private var isCrawling: Bool {
        if case .crawling = behaviour { return true }
        return false
    }

    var body: some View {
        let interval = PetFramePolicy.canvasInterval(
            behaviour: behaviour, isRecording: isRecording,
            isHovered: isHovered, isDropTargeted: isDropTargeted)
        TimelineView(.animation(minimumInterval: interval)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let level = isRecording ? max(meter.systemLevel, meter.micLevel) : 0
            Canvas { ctx, size in
                draw(ctx: ctx, size: size, t: t, level: level)
            }
        }
    }

    // Palette: deep indigo goo with a cyan resonance ring. Volume
    // comes from a radial light (upper-left) + rim + crescent gloss,
    // not a flat fill with an ellipse stuck on (v0.14.0 screenshot).
    private static let gooLight = Color(red: 0.45, green: 0.42, blue: 0.98)
    private static let gooMid = Color(red: 0.27, green: 0.24, blue: 0.86)
    private static let gooDeep = Color(red: 0.13, green: 0.11, blue: 0.52)
    private static let gooShade = Color(red: 0.08, green: 0.07, blue: 0.38)
    private static let sucker = Color(red: 0.72, green: 0.68, blue: 1.0)
    private static let ringCyan = Color(red: 0.42, green: 0.96, blue: 1.0)
    private static let ink = Color(red: 0.07, green: 0.06, blue: 0.26)

    private func draw(ctx: GraphicsContext, size: CGSize, t: Double, level: Double) {
        var ctx = ctx
        let cx = size.width / 2
        let lean = isWhispering ? 0.06 : (isCrawling ? sin(crawlPhase) * 0.025 : 0)
        if lean != 0 {
            ctx.translateBy(x: cx, y: size.height * 0.74)
            ctx.rotate(by: .radians(lean))
            ctx.translateBy(x: -cx, y: -size.height * 0.74)
        }

        let breathing = isSleeping ? sin(t * 1.1) * 0.014 : sin(t * 1.7) * 0.016
        let squashY = CGFloat(squash) * (1 + CGFloat(breathing))
        let squashX = 1 + (1 - CGFloat(squash)) * 0.6
        let bob: CGFloat = isCrawling
            ? abs(sin(crawlPhase)) * -2
            : (isDragged ? 0 : sin(t * (isRecording ? 2.8 : 1.7)) * 1.4)
        let bodyW: CGFloat = 94 * squashX
        let bodyH: CGFloat = 86 * squashY
        let center = CGPoint(x: cx, y: size.height * 0.43 + bob)

        // Soft contact shadow.
        let airLift: CGFloat = isDragged ? 0.6 : 1
        let shadowRect = CGRect(x: cx - 40 * airLift, y: size.height * 0.905,
                                width: 80 * airLift, height: 10)
        ctx.fill(Path(ellipseIn: shadowRect),
                 with: .radialGradient(
                    Gradient(colors: [.black.opacity(0.24 * Double(airLift)), .clear]),
                    center: CGPoint(x: shadowRect.midX, y: shadowRect.midY),
                    startRadius: 3, endRadius: 42))

        let glow = ringGlow(t: t, level: level)
        drawRing(ctx: ctx, center: center, bodyW: bodyW, glow: glow)
        drawTentacles(ctx: ctx, center: center, bodyW: bodyW, bodyH: bodyH,
                      t: t, level: level)

        // Dome: radial light from upper-left, deep shade lower-right.
        let headRect = CGRect(x: center.x - bodyW / 2, y: center.y - bodyH / 2,
                              width: bodyW, height: bodyH)
        let headPath = domePath(in: headRect)
        ctx.fill(headPath, with: .radialGradient(
            Gradient(colors: [Self.gooLight, Self.gooMid, Self.gooDeep, Self.gooShade]),
            center: CGPoint(x: center.x - bodyW * 0.20, y: center.y - bodyH * 0.28),
            startRadius: 4, endRadius: bodyW * 0.92))
        // Rim light along the upper-left skin.
        var rim = Path()
        rim.addArc(center: CGPoint(x: center.x, y: center.y + bodyH * 0.04),
                   radius: bodyW * 0.485,
                   startAngle: .degrees(196), endAngle: .degrees(292),
                   clockwise: false)
        ctx.stroke(rim, with: .color(.white.opacity(0.38)),
                   style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        // Wet crescent gloss hugging the skin (not a floating ellipse).
        ctx.fill(crescentGloss(center: center, bodyW: bodyW, bodyH: bodyH),
                 with: .color(.white.opacity(0.5)))

        drawEarCup(ctx: ctx, at: CGPoint(x: center.x - bodyW * 0.50, y: center.y + 3),
                   glow: glow, emphasized: isWhispering, flip: false)
        drawEarCup(ctx: ctx, at: CGPoint(x: center.x + bodyW * 0.50, y: center.y + 3),
                   glow: glow, emphasized: false, flip: true)

        drawFace(ctx: ctx, center: center, bodyW: bodyW, t: t)
        if hasSprout && !isSleeping {
            drawSprout(ctx: ctx, center: center, bodyH: bodyH, t: t)
        }
        if isRecording {
            drawWaveformTicks(ctx: ctx, center: center, bodyW: bodyW,
                              bodyH: bodyH, t: t, level: level)
        }
        if isThinking && !isRecording {
            drawThinkingDots(ctx: ctx, center: center, bodyH: bodyH, t: t)
        }
        if isSleeping {
            drawSleepZs(ctx: ctx, center: center, bodyW: bodyW, bodyH: bodyH, t: t)
        }
        if hasUpdate && !isRecording && !hasSprout {
            let badge = CGRect(x: center.x + bodyW * 0.40,
                               y: center.y - bodyH * 0.52, width: 13, height: 13)
            ctx.fill(Path(ellipseIn: badge), with: .color(.green))
            ctx.stroke(Path(ellipseIn: badge), with: .color(.white), lineWidth: 2)
        }
    }

    /// Thin crescent just inside the upper-left skin, swelling in the
    /// middle and tapering to points at both ends.
    private func crescentGloss(center: CGPoint, bodyW: CGFloat, bodyH: CGFloat) -> Path {
        var outer: [CGPoint] = []
        var inner: [CGPoint] = []
        let steps = 16
        for k in 0...steps {
            let u = Double(k) / Double(steps)
            let angle = (205 + u * 78) * .pi / 180
            let thick = 0.055 * sin(u * .pi)
            outer.append(CGPoint(
                x: center.x + CGFloat(cos(angle)) * bodyW * 0.455,
                y: center.y + bodyH * 0.04 + CGFloat(sin(angle)) * bodyH * 0.455))
            inner.append(CGPoint(
                x: center.x + CGFloat(cos(angle)) * bodyW * (0.455 - CGFloat(thick)),
                y: center.y + bodyH * 0.04
                    + CGFloat(sin(angle)) * bodyH * (0.455 - CGFloat(thick))))
        }
        var path = Path()
        path.move(to: outer[0])
        for point in outer.dropFirst() { path.addLine(to: point) }
        for point in inner.reversed() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }

    private func ringGlow(t: Double, level: Double) -> Double {
        if isSleeping { return 0.16 + 0.06 * sin(t * 1.1) }
        if isRecording {
            return min(1.25, 0.62 + level * 0.75 + 0.10 * sin(t * 6))
        }
        if isWatching { return 0.95 + 0.20 * sin(t * 2.6) }
        if hasSprout { return 0.75 + 0.35 * sin(t * 7) }
        if isWhispering { return 0.85 + 0.15 * sin(t * 4) }
        if isThinking { return 0.55 + 0.25 * sin(t * 3.4) }
        if isPaused { return 0.35 }
        return 0.5 + 0.16 * sin(t * 1.5)
    }

    private func drawRing(ctx: GraphicsContext, center: CGPoint,
                          bodyW: CGFloat, glow: Double) {
        // Headband with thickness: dark band body + cyan light core +
        // bloom, so it reads as a glowing object, not a wire outline.
        var arc = Path()
        arc.addArc(center: CGPoint(x: center.x, y: center.y + 5),
                   radius: bodyW * 0.545,
                   startAngle: .degrees(180), endAngle: .degrees(0),
                   clockwise: false)
        ctx.stroke(arc, with: .color(Self.gooShade.opacity(0.9)),
                   style: StrokeStyle(lineWidth: 9, lineCap: .round))
        for (width, alpha) in [(15.0, 0.10), (9.0, 0.18), (5.0, 0.5), (2.8, 0.98)] {
            ctx.stroke(arc, with: .color(Self.ringCyan.opacity(alpha * glow)),
                       style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        // Bright core offset toward the light.
        var core = Path()
        core.addArc(center: CGPoint(x: center.x - 1, y: center.y + 3.4),
                    radius: bodyW * 0.545,
                    startAngle: .degrees(196), endAngle: .degrees(300),
                    clockwise: false)
        ctx.stroke(core, with: .color(.white.opacity(0.55 * glow)),
                   style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }

    private func drawEarCup(ctx: GraphicsContext, at point: CGPoint,
                            glow: Double, emphasized: Bool, flip: Bool) {
        // Cushion body with volume: deep shell, cyan face, inner pad.
        let rect = CGRect(x: point.x - 11, y: point.y - 19, width: 22, height: 38)
        let shell = Path(roundedRect: rect, cornerRadius: 11)
        ctx.fill(shell, with: .linearGradient(
            Gradient(colors: [Color(red: 0.20, green: 0.55, blue: 0.95),
                              Color(red: 0.10, green: 0.32, blue: 0.78)]),
            startPoint: CGPoint(x: rect.minX, y: rect.minY),
            endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
        ctx.stroke(shell, with: .color(Self.ringCyan.opacity(0.30 * glow)),
                   lineWidth: emphasized ? 8 : 5)
        let face = CGRect(x: point.x - 7.5, y: point.y - 15, width: 15, height: 30)
        ctx.fill(Path(roundedRect: face, cornerRadius: 7.5),
                 with: .linearGradient(
                    Gradient(colors: [Self.ringCyan.opacity(0.95),
                                      Color(red: 0.25, green: 0.72, blue: 1.0).opacity(0.92)]),
                    startPoint: CGPoint(x: face.minX, y: face.minY),
                    endPoint: CGPoint(x: face.maxX, y: face.maxY)))
        let pad = CGRect(x: point.x - 3.6, y: point.y - 9.5, width: 7.2, height: 19)
        ctx.fill(Path(roundedRect: pad, cornerRadius: 3.6),
                 with: .color(.white.opacity(0.75)))
        // Specular dot on the shell.
        let spec = CGRect(x: point.x + (flip ? 2.5 : -6.5), y: point.y - 14,
                          width: 4, height: 7)
        ctx.fill(Path(ellipseIn: spec), with: .color(.white.opacity(0.5)))
    }

    private func domePath(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - rect.height * 0.14))
        path.addCurve(to: CGPoint(x: rect.midX, y: rect.minY),
                      control1: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.16),
                      control2: CGPoint(x: rect.minX + rect.width * 0.20, y: rect.minY))
        path.addCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - rect.height * 0.14),
                      control1: CGPoint(x: rect.maxX - rect.width * 0.20, y: rect.minY),
                      control2: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.16))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - rect.height * 0.14),
                          control: CGPoint(x: rect.midX, y: rect.maxY + rect.height * 0.06))
        path.closeSubpath()
        return path
    }

    /// Six tapered, filled tentacles spreading from under the dome —
    /// same goo gradient as the body so they read as one creature,
    /// tips curling outward, suckers as soft discs along the inner
    /// edge (not scattered white dots).
    private func drawTentacles(ctx: GraphicsContext, center: CGPoint,
                               bodyW: CGFloat, bodyH: CGFloat,
                               t: Double, level: Double) {
        let specs: [(root: Double, length: Double, curl: Double, phase: Double)] = [
            (-0.44, 34, -1, 0.0), (-0.27, 40, -1, 0.9), (-0.09, 43, -1, 1.8),
            (0.09, 43, 1, 2.7), (0.27, 40, 1, 3.6), (0.44, 34, 1, 4.5),
        ]
        let energy = isRecording ? 1 + level * 1.4
            : (isCrawling ? 1.4 : (isDragged ? 1.2 : 0.5))
        for (index, spec) in specs.enumerated() {
            let rootX = center.x + CGFloat(spec.root) * bodyW
            let rootY = center.y + bodyH * 0.30
            let sway = sin(t * (isRecording ? 4.6 : 2.0) + spec.phase) * 3.4 * energy
            let crawlLift = isCrawling
                ? max(0, sin(crawlPhase + spec.phase)) * 6 : 0
            let spring = index < tentacleOffsets.count ? tentacleOffsets[index] : 0
            let tipX = rootX + CGFloat(spec.curl) * 15 + CGFloat(sway)
                + CGFloat(spring) + CGFloat(tentacleLagX) * 0.35
            let tipY = rootY + CGFloat(spec.length) - CGFloat(crawlLift)
                + (isDragged ? 9 : 0)
            // Tapered ribbon: wide root, narrow tip, curl at the end.
            let rootHalf: CGFloat = 10.5
            let tipHalf: CGFloat = 4.2
            let midX = (rootX + tipX) / 2 + CGFloat(spec.curl) * 3
            let midY = (rootY + tipY) / 2
            var path = Path()
            path.move(to: CGPoint(x: rootX - rootHalf, y: rootY))
            path.addCurve(to: CGPoint(x: tipX - tipHalf, y: tipY),
                          control1: CGPoint(x: rootX - rootHalf, y: rootY + 15),
                          control2: CGPoint(x: midX - 7, y: midY))
            path.addQuadCurve(to: CGPoint(x: tipX + tipHalf, y: tipY),
                              control: CGPoint(x: tipX + CGFloat(spec.curl) * 7,
                                               y: tipY + 5))
            path.addCurve(to: CGPoint(x: rootX + rootHalf, y: rootY),
                          control1: CGPoint(x: midX + 7, y: midY),
                          control2: CGPoint(x: rootX + rootHalf, y: rootY + 15))
            path.closeSubpath()
            ctx.fill(path, with: .linearGradient(
                Gradient(colors: [Self.gooMid, Self.gooDeep, Self.gooShade]),
                startPoint: CGPoint(x: rootX, y: rootY),
                endPoint: CGPoint(x: tipX, y: tipY)))
            // Rim light on the outer edge.
            var edge = Path()
            edge.move(to: CGPoint(x: rootX + CGFloat(spec.curl) * rootHalf, y: rootY + 2))
            edge.addCurve(to: CGPoint(x: tipX + CGFloat(spec.curl) * tipHalf, y: tipY),
                          control1: CGPoint(x: midX + CGFloat(spec.curl) * 8, y: midY - 4),
                          control2: CGPoint(x: tipX + CGFloat(spec.curl) * 5, y: tipY - 8))
            ctx.stroke(edge, with: .color(.white.opacity(0.16)),
                       style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            // Suckers: soft lavender discs shrinking toward the tip.
            for i in 1...3 {
                let f = CGFloat(i) / 4
                let sx = rootX + (tipX - rootX) * f - CGFloat(spec.curl) * 2.5
                let sy = rootY + (tipY - rootY) * f + 2
                let r: CGFloat = 3.6 - f * 1.5
                ctx.fill(Path(ellipseIn: CGRect(x: sx - r, y: sy - r,
                                                width: r * 2, height: r * 2)),
                         with: .radialGradient(
                            Gradient(colors: [Self.sucker.opacity(0.9),
                                              Self.sucker.opacity(0.25)]),
                            center: CGPoint(x: sx, y: sy),
                            startRadius: 0.5, endRadius: r))
            }
        }
    }

    private func drawFace(ctx: GraphicsContext, center: CGPoint,
                          bodyW: CGFloat, t: Double) {
        // Face sloshes inside the dome; gaze adds on top.
        let faceCenter = CGPoint(
            x: center.x + faceSlosh.width + gazeOffset.width * 0.55,
            y: center.y + 7 + faceSlosh.height + gazeOffset.height * 0.4)
        let lid = isSleeping || isPatting ? 0.0 : PetBlink.lidFactor(time: t)
        let closed = lid < 0.25
        for sign in [-1.0, 1.0] {
            let ex = faceCenter.x + CGFloat(sign) * bodyW * 0.205
            let ey = faceCenter.y
            if closed {
                var arc = Path()
                arc.move(to: CGPoint(x: ex - 8, y: ey))
                arc.addQuadCurve(to: CGPoint(x: ex + 8, y: ey),
                                 control: CGPoint(x: ex,
                                                  y: ey + (isPatting || isSleeping ? -7 : 6)))
                ctx.stroke(arc, with: .color(Self.ink),
                           style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
            } else {
                // Big wet eyes: white, shaded top, pupil, twin sparkle.
                let ew: CGFloat = isDragged ? 17 : 15.5
                let eh: CGFloat = (isDragged ? 20 : 18.5) * CGFloat(max(lid, 0.12))
                let eyeRect = CGRect(x: ex - ew / 2, y: ey - eh / 2,
                                     width: ew, height: eh)
                ctx.fill(Path(ellipseIn: eyeRect), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(
                    x: eyeRect.minX, y: eyeRect.minY,
                    width: ew, height: eh * 0.42)),
                    with: .color(Color(red: 0.82, green: 0.84, blue: 0.98).opacity(0.8)))
                let px = ex + gazeOffset.width * 0.85
                let py = ey + gazeOffset.height * 0.7 + (isThinking ? -2 : 0)
                let pr: CGFloat = 4.6
                ctx.fill(Path(ellipseIn: CGRect(x: px - pr, y: py - pr,
                                                width: pr * 2, height: pr * 2)),
                         with: .color(Self.ink))
                ctx.fill(Path(ellipseIn: CGRect(x: px - 2.6, y: py - 3.2,
                                                width: 3.4, height: 3.4)),
                         with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: px + 1.6, y: py + 1.8,
                                                width: 1.8, height: 1.8)),
                         with: .color(.white.opacity(0.9)))
            }
            // Soft blush, lower and wider than before.
            let cheek = CGRect(x: ex + CGFloat(sign) * 8 - 8.5, y: ey + 11,
                               width: 17, height: 8)
            ctx.fill(Path(ellipseIn: cheek),
                     with: .radialGradient(
                        Gradient(colors: [Color(red: 1.0, green: 0.52, blue: 0.70)
                                            .opacity(isPatting ? 0.65 : 0.42),
                                          .clear]),
                        center: CGPoint(x: cheek.midX, y: cheek.midY),
                        startRadius: 1, endRadius: 9))
        }

        let mx = faceCenter.x
        let my = faceCenter.y + 16
        if isDropTargeted {
            let mouth = CGRect(x: mx - 9, y: my - 4, width: 18, height: 20)
            ctx.fill(Path(ellipseIn: mouth), with: .color(Self.ink))
            ctx.fill(Path(ellipseIn: CGRect(x: mx - 5, y: my + 7,
                                            width: 10, height: 7)),
                     with: .color(Color(red: 1.0, green: 0.55, blue: 0.68)))
        } else if isDragged {
            ctx.fill(Path(ellipseIn: CGRect(x: mx - 4.5, y: my - 2,
                                            width: 9, height: 11)),
                     with: .color(Self.ink))
        } else if isPatting || behaviour == .reacting {
            var smile = Path()
            smile.move(to: CGPoint(x: mx - 8, y: my - 1))
            smile.addQuadCurve(to: CGPoint(x: mx + 8, y: my - 1),
                               control: CGPoint(x: mx, y: my + 10))
            smile.addQuadCurve(to: CGPoint(x: mx - 8, y: my - 1),
                               control: CGPoint(x: mx, y: my + 3))
            ctx.fill(smile, with: .color(Self.ink))
        } else if isSleeping {
            ctx.fill(Path(ellipseIn: CGRect(x: mx - 3.4, y: my,
                                            width: 6.8, height: 6.8)),
                     with: .color(Self.ink.opacity(0.85)))
        } else {
            var smile = Path()
            smile.move(to: CGPoint(x: mx - 6.5, y: my))
            smile.addQuadCurve(to: CGPoint(x: mx + 6.5, y: my),
                               control: CGPoint(x: mx, y: my + 7))
            ctx.stroke(smile, with: .color(Self.ink),
                       style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
        }
    }

    private func drawSprout(ctx: GraphicsContext, center: CGPoint,
                            bodyH: CGFloat, t: Double) {
        let bounce = sin(t * 5) * 1.6
        let base = CGPoint(x: center.x + 13, y: center.y - bodyH * 0.47 + bounce)
        var stem = Path()
        stem.move(to: base)
        stem.addQuadCurve(to: CGPoint(x: base.x, y: base.y - 12),
                          control: CGPoint(x: base.x + 3, y: base.y - 6))
        ctx.stroke(stem, with: .color(Color(red: 0.25, green: 0.72, blue: 0.34)),
                   style: StrokeStyle(lineWidth: 3, lineCap: .round))
        for sign in [-1.0, 1.0] {
            var leaf = Path()
            let tip = CGPoint(x: base.x + CGFloat(sign) * 12, y: base.y - 18)
            leaf.move(to: CGPoint(x: base.x, y: base.y - 11))
            leaf.addQuadCurve(to: tip,
                              control: CGPoint(x: base.x + CGFloat(sign) * 4,
                                               y: base.y - 20))
            leaf.addQuadCurve(to: CGPoint(x: base.x, y: base.y - 11),
                              control: CGPoint(x: base.x + CGFloat(sign) * 10,
                                               y: base.y - 9))
            ctx.fill(leaf, with: .linearGradient(
                Gradient(colors: [Color(red: 0.45, green: 0.90, blue: 0.48),
                                  Color(red: 0.22, green: 0.68, blue: 0.32)]),
                startPoint: CGPoint(x: base.x, y: base.y - 20),
                endPoint: CGPoint(x: base.x, y: base.y - 9)))
        }
    }

    private func drawWaveformTicks(ctx: GraphicsContext, center: CGPoint,
                                   bodyW: CGFloat, bodyH: CGFloat,
                                   t: Double, level: Double) {
        for i in 0..<5 {
            let x = center.x + bodyW * 0.58 + CGFloat(i) * 6
            let h = 5 + CGFloat(level) * 22
                * CGFloat(0.55 + 0.45 * sin(t * 9 + Double(i) * 1.3))
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: center.y - bodyH * 0.30 - h / 2))
            tick.addLine(to: CGPoint(x: x, y: center.y - bodyH * 0.30 + h / 2))
            ctx.stroke(tick, with: .color(Self.ringCyan.opacity(0.9)),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    private func drawThinkingDots(ctx: GraphicsContext, center: CGPoint,
                                  bodyH: CGFloat, t: Double) {
        for i in 0..<3 {
            let phase = (t * 1.4 + Double(i) * 0.33).truncatingRemainder(dividingBy: 1)
            let alpha = 0.25 + 0.75 * sin(phase * .pi)
            let rect = CGRect(x: center.x - 16 + CGFloat(i) * 13,
                              y: center.y - bodyH * 0.62, width: 7, height: 7)
            ctx.fill(Path(ellipseIn: rect),
                     with: .color(Self.ringCyan.opacity(alpha)))
        }
    }

    private func drawSleepZs(ctx: GraphicsContext, center: CGPoint,
                             bodyW: CGFloat, bodyH: CGFloat, t: Double) {
        for i in 0..<3 {
            let phase = (t * 0.35 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
            let x = center.x + bodyW * 0.34 + CGFloat(phase) * 14
            let y = center.y - bodyH * 0.42 - CGFloat(phase) * 26
            let size = 9 + CGFloat(i) * 4
            ctx.draw(Text("z")
                        .font(.system(size: size, weight: .bold, design: .rounded))
                        .foregroundColor(Self.ringCyan.opacity(0.85 * (1 - phase))),
                     at: CGPoint(x: x, y: y))
        }
    }
}
