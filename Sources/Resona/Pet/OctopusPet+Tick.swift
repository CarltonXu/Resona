import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Tick loop (behaviour, physics, gaze, click-through)
    //
    // One timer, tiered by PetFramePolicy: 60Hz while dragged /
    // thrown / crawling / reacting, display-rate (120Hz) while an
    // attached window may be moving under the user's hand, 30Hz
    // attached idle, 20Hz free idle. Canvas redraws follow their
    // own tiers, so an idle pet stays cheap.

    func startTicking() {
        lastTick = Date()
        ensureTickRate(force: true)
    }

    func stopTicking() {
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

    func ensureTickRate(force: Bool = false) {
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
        let seatPinned = petChatSeated && chatOpen
            && chatPanel?.isVisible == true
        let action = seatPinned
            ? .none
            : machine.tick(dt: dt, context: context,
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
        if motion.behaviour != machine.state { motion.behaviour = machine.state }

        applyPanelLevels(appState: appState, forceLevelRefresh: false)
        updateDragSpring(dt: dt, panel: panel)
        updateLatch(panel: panel)
        updatePeek(appState: appState)
        updateAttachFollow(appState: appState, panel: panel, now: now)
        if !appState.perception.attachedOffSpace {
            if needsMakeRoomResettle,
               chatOpen,
               appState.perception.isAttached,
               !wasPressed,
               !appState.perception.followHeld,
               now.timeIntervalSince(lastAttachedFrameChangedAt) >= 0.08,
               now.timeIntervalSince(lastMakeRoomAt) > 0.7 {
                needsMakeRoomResettle = false
                resettleAttachedLayoutAfterWindowResize(appState: appState)
            }
            if chatOpen,
               let chatPanel, chatPanel.isVisible,
               appState.perception.isAttached,
               !appState.perception.followHeld {
                positionAttachedChatPanel(appState: appState, chatPanel: chatPanel)
            }
        }
        updateBorderPanel(appState: appState)
        if appState.perception.attachedOffSpace, !isDragging {
            hideAttachedPanelsForOffSpace()
            if panel.isVisible {
                updateClickThrough(panel: panel, appState: appState)
            }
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
        if motion.isPatting && now >= patUntil { motion.isPatting = false }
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
            panelOnActiveSpace: false)
        if wasOffSpace, !appState.perception.attachedOffSpace,
           appState.perception.isAttached {
            // Switch-back resume: restore ordered attach panels and
            // re-assert the exact stack above the target this tick.
            restoreAttachedPanelsFromOffSpace(appState: appState)
        }
        let allAttachedOnActiveSpace = panel.isOnActiveSpace
            && !(borderPanel?.isVisible == true && borderPanel?.isOnActiveSpace == false)
            && !(chatOpen && chatPanel?.isVisible == true && chatPanel?.isOnActiveSpace == false)
        if allAttachedOnActiveSpace { repinAttempted = false }
        if let frame = appState.perception.attachedWindowFrame,
           frame != lastAttachedWindowFrame {
            lastAttachedWindowFrame = frame
            lastAttachedFrameChangedAt = now
            if chatOpen && now.timeIntervalSince(lastMakeRoomAt) > 0.7 {
                needsMakeRoomResettle = true
            }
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
                    motion.behaviour = machine.state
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
                motion.strandDirection = CGSize(width: dir.x,
                                                height: dir.y)
                let base = 34.0
                let stretch = hypot(lag.x, lag.y)
                motion.strandLengths = [base + stretch * 0.8,
                                        base + stretch,
                                        base + stretch * 0.8]
            } else if strandAnchor == nil {
                motion.strandLengths = []
            }
        }
        if case .follow(let spriteOrigin) = action,
           !isDragging, !petChatSeated, latchTo == nil, machine.state != .thrown {
            var origin = panelOrigin(forSpriteOrigin: spriteOrigin)
            origin.x += lag.x
            origin.y += lag.y
            // Snap to integer points so mixed 1x external + 2x Retina displays
            // never quantize fractional origins differently and re-trigger setFrame.
            origin = NSPoint(x: origin.x.rounded(), y: origin.y.rounded())
            // Never re-issue setFrameOrigin when the exact same origin was already
            // commanded (prevents 1pt AppKit/WindowServer rounding loops across
            // mixed-DPI monitor seams).
            let alreadyCommanded = lastCommandedAttachOrigin.map {
                abs($0.x - origin.x) < 0.5 && abs($0.y - origin.y) < 0.5
            } ?? false
            let farFromActual = abs(origin.x - panel.frame.origin.x) > 1.5
                || abs(origin.y - panel.frame.origin.y) > 1.5
            if (!alreadyCommanded && (abs(origin.x - panel.frame.origin.x) > 0.5
                || abs(origin.y - panel.frame.origin.y) > 0.5))
                || farFromActual {
                lastCommandedAttachOrigin = origin
                panel.setFrameOrigin(origin)
                physics.position = PetPoint(x: origin.x, y: origin.y)
            } else if lastCommandedAttachOrigin == nil {
                lastCommandedAttachOrigin = origin
            }
        }
        // Target present here but an attach panel stayed on the
        // old desktop/display (window carried across Spaces, or
        // display Space binding lagged): bring all attach panels
        // to this Space once, then re-assert stack adjacency.
        let attachPanelsOnActiveSpace = panel.isOnActiveSpace
            && !(borderPanel?.isVisible == true && borderPanel?.isOnActiveSpace == false)
            && !(chatOpen && chatPanel?.isVisible == true && chatPanel?.isOnActiveSpace == false)
        if case .follow = action, !isDragging,
           !isCrossScreenLatching {
            _ = attachPanelsOnActiveSpace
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
        guard let from = latchFrom, var to = latchTo,
              let start = latchStart else { return }
        if petChatSeated, let chatPanel, chatOpen {
            to = seatOriginForChatPanel(chatPanel)
            latchTo = to
        }
        let elapsed = Date().timeIntervalSince(start)
        let hold = petChatSeated ? 0.04 : 0.14, slide = petChatSeated ? 0.36 : 0.46
        if elapsed < hold { return }
        let t = (elapsed - hold) / slide
        if t >= 1 {
            panel.setFrameOrigin(to)
            lastCommandedAttachOrigin = to
            physics.position = PetPoint(x: to.x, y: to.y)
            latchFrom = nil; latchTo = nil; latchStart = nil
            if petChatSeated {
                ensurePetAboveChatPanel()
            } else {
                if isCrossScreenLatching {
                    isCrossScreenLatching = false
                    if let appState { applyPanelLevels(appState: appState) }
                    stackCheckForced = true
                    if let appState { updateAttachStack(appState: appState, now: Date()) }
                }
                if appState?.perception.isAttached != true {
                    saveCurrentOrigin()
                }
            }
            return
        }
        let e = PetEasing.easeOutBack(t, overshoot: 1.5)
        let next = NSPoint(
            x: from.x + (to.x - from.x) * e,
            y: from.y + (to.y - from.y) * e)
        panel.setFrameOrigin(next)
        physics.position = PetPoint(x: next.x, y: next.y)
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
            motion.behaviour = machine.state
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
            motion.behaviour = machine.state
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
            && !petChatSeated
            && !isDragging && !isMenuOpen && !confirmStop
            && !isDropTargeted
            && !SessionPolicy.isSessionBusy(
                state: appState.session.state,
                isImportingMedia: appState.session.isImportingMedia)
            && motion.behaviour == .idle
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
            motion.petVelocity = .zero
            machine.finishCrawl()
            motion.behaviour = machine.state
            saveCurrentOrigin()
        } else {
            stepX = (delta > 0 ? speed : -speed) * dt
            panel.setFrameOrigin(NSPoint(x: currentX + stepX, y: nextY))
        }
        // Gait follows the ground it covers.
        motion.crawlPhase += abs(stepX) / (30 * 0.4) * .pi
        motion.petVelocity = CGSize(width: dt > 0 ? stepX / dt : 0, height: 0)
        physics.position = PetPoint(x: panel.frame.origin.x,
                                    y: panel.frame.origin.y)
    }

    private func updatePhysics(dt: Double, panel: NSPanel) {
        // Tentacle lag spring chases drag velocity (stretch while carried).
        let lagTarget = isDragging
            ? min(max(-dragVelocity.x * 0.016, -18), 18) : 0
        lagSpring.step(dt: dt, target: lagTarget)
        if abs(lagSpring.value - motion.tentacleLagX) > 0.05 {
            motion.tentacleLagX = lagSpring.value
        }
        // Per-tentacle ripple: tips chase phase-shifted lag targets.
        let targets = (0..<PetTentacleField.count).map { i in
            lagTarget * (0.55 + 0.16 * Double(i))
        }
        tentacleField.step(dt: dt, targets: targets)
        let offsets = (0..<PetTentacleField.count).map { tentacleField.offset($0) }
        if zip(offsets, motion.tentacleOffsets).contains(where: { abs($0 - $1) > 0.05 }) {
            motion.tentacleOffsets = offsets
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
        if abs(sloshSize.width - motion.faceSlosh.width) > 0.05
            || abs(sloshSize.height - motion.faceSlosh.height) > 0.05 {
            motion.faceSlosh = sloshSize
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
                    motion.petVelocity = .zero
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
            motion.petVelocity = CGSize(width: physics.velocity.x,
                                        height: physics.velocity.y)
            if let impact, impact.speed > 120 {
                motion.impactNormal = CGSize(width: impact.normal.x,
                                             height: impact.normal.y)
                motion.impactSpeed = impact.speed
                motion.impactIsFloor = impact.kind == .floor
                motion.impactCount += 1
                if impact.isSplat {
                    splatNormal = impact.normal
                    splatUntil = Date().addingTimeInterval(
                        impact.kind == .ceiling ? 0.9 : 2.3)
                    physics.velocity = .zero
                    standingPlatform = nil
                }
            }
            if physics.isResting {
                motion.petVelocity = .zero
                if floorY == nil { standingPlatform = nil }
                machine.landed()
                motion.behaviour = machine.state
                saveCurrentOrigin()
            }
        } else if !physics.squashSettled {
            physics.step(dt: dt, bounds: bounds) // squash spring only
        }
        if abs(physics.squash - motion.squash) > 0.002 {
            motion.squash = physics.squash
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
        if distance < 560, motion.behaviour != .sleeping {
            gaze = CGSize(width: min(max(dx / 90, -3.4), 3.4),
                          height: min(max(-dy / 110, -2.6), 2.6))
        } else {
            gaze = .zero
        }
        if abs(gaze.width - motion.gazeOffset.width) > 0.08
            || abs(gaze.height - motion.gazeOffset.height) > 0.08 {
            motion.gazeOffset = gaze
        }
        // Cursor offset from the body centre for lean / arm reach.
        let offset = distance < 320 && motion.behaviour != .sleeping
            ? CGSize(width: dx, height: dy) : .zero
        if abs(offset.width - motion.cursorOffset.width) > 1
            || abs(offset.height - motion.cursorOffset.height) > 1 {
            motion.cursorOffset = offset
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
                motion.behaviour = machine.state
                motion.isPatting = true
                motion.patCount += 1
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
}
