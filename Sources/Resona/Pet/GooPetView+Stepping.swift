// GooPetView+Stepping.swift — stepping, idle acts, gaze/lean vectors.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    // MARK: - Stepping

    func step(dt: Double) {
        if skin == nil {
            skin = GooSkin(center: center, radius: radius)
            armTip = armRest()
        }
        localPop = max(0, localPop - dt * 1.3)
        hoverTime = state.isHovered && !isDragged ? hoverTime + dt : 0
        let cursorMoved = hypot(state.cursorOffset.width - lastCursorOffset.width,
                                state.cursorOffset.height - lastCursorOffset.height) > 2
        cursorStillTime = cursorMoved ? 0 : cursorStillTime + dt
        lastCursorOffset = state.cursorOffset
        if mood.isPuddle, state.isHovered || cursorNear(radius + 40) {
            if mood.disturbPuddle() {
                startHop(velocity: 240)
                skin?.kickAll(strength: 70, phase: Double.random(in: 0...6.28))
                particles.squirt(from: center,
                                 awayFrom: center + PetPoint(
                                    x: Double(state.cursorOffset.width),
                                    y: Double(state.cursorOffset.height)),
                                 randoms: randoms(32))
            }
        }

        // Mood and idle mischief. Eligibility is the boundary:
        // lively only, never while recording / menu / dragged.
        let free = state.activityLively && behaviourIsResting
            && !state.isRecording && !state.isMenuOpen
            && !state.isHovered && !state.isDropTargeted
            && !state.isWatching && !state.isChatSeated
            && !state.isThinking && !state.isWhispering
        let attached = state.activityLively && state.isWatching
            && !state.isChatSeated
            && !state.isRecording && !state.isMenuOpen && !isDragged
        if let act = mood.tick(
            dt: dt,
            context: PetMoodContext(mayPlayFree: free,
                                    mayPlayAttached: attached,
                                    isSleeping: isSleeping,
                                    playForbidden: state.isRecording
                                        || !state.activityLively),
            randomUnit: Double.random(in: 0..<1)) {
            perform(act)
        }
        if isDragged, mood.feedDragVelocityX(Double(state.velocity.width)) {
            particles.spray(at: center, count: 3, speed: 230,
                            along: PetPoint(x: Double(state.velocity.width),
                                            y: 0).unit,
                            randoms: randoms(3))
            skin?.kickAll(strength: 120, phase: Double.random(in: 0...6.28))
        }

        // Hop offset (visual; the panel stays put).
        if hopOffset > 0 || hopVelocity > 0 {
            hopVelocity -= 1700 * dt
            hopOffset += hopVelocity * dt
            if hopOffset <= 0 {
                hopOffset = 0
                hopVelocity = 0
                skin?.kickAll(strength: 46, phase: Double.random(in: 0...6.28))
            }
        }
        // Peek: sidle toward an edge, duck further when hovered.
        let peekTarget = mood.isPeeking
            ? peekSide * radius * (state.isHovered ? 1.5 : 0.8) : 0
        peekOffset += (peekTarget - peekOffset) * min(1, dt * 6)
        // Splat amount ramps in fast, out slow.
        let splatGoal = clock < splatUntil || mood.isPuddle ? 1.0 : 0.0
        splatAmount += (splatGoal - splatAmount)
            * min(1, dt * (splatGoal > splatAmount ? 26 : 6))
        if mood.isPuddle { splatNormal = PetPoint(x: 0, y: 1) }
        // Creep ramps with crawling.
        creep += ((isCrawling ? 1 : 0) - creep) * min(1, dt * 3)
        // Head turn: side-on to the held window, a little toward
        // the crawl direction, facing out otherwise.
        let turnGoal: Double
        if state.isChatSeated {
            turnGoal = 0
        } else if state.isWatching, let edge = state.attachedEdge {
            turnGoal = contentDirection(edge).x * PetFaceTurn.sideTurn
        } else if isCrawling {
            turnGoal = crawlDirection * 0.25
        } else {
            turnGoal = 0
        }
        turn += (turnGoal - turn) * min(1, dt * 5)

        // Skin rest outline.
        let breath = 1 + (isSleeping ? 0.04 * sin(clock * 1.1)
                          : 0.018 * sin(clock * 1.5))
        let swell = state.isRecording && !state.isPaused
            ? 1 + 0.05 * min(1, state.level * 1.6) : 1
        let lean = leanVector()
        let tall = mood.isYawning ? 1.0 : 0.0
        let bob = creep * 0.1 * sin(clock * 7)
        let rest = GooSkin.restPoints(
            center: center, radius: radius,
            squashY: state.squash, breath: breath,
            lean: lean, swell: swell, tall: tall,
            splatNormal: splatNormal, splatAmount: splatAmount,
            puddle: mood.isPuddle, bob: bob)
        skin!.step(dt: dt, rest: rest, radius: radius,
                   tremble: state.isThinking ? 26 : 0, clock: clock)

        // Strands: snap when pulled past their limits.
        let snapped = strands.step(dt: dt, clock: clock,
                                   lengths: state.strandLengths)
        for i in snapped {
            particles.stain(at: anchorPoint(i, edge: state.attachedEdge))
            particles.spray(at: anchorPoint(i, edge: state.attachedEdge),
                            count: 3, speed: 150,
                            along: PetPoint(x: -Double(state.strandDirection.width),
                                            y: -Double(state.strandDirection.height)),
                            randoms: randoms(3))
            skin?.kickAll(strength: 55, phase: Double.random(in: 0...6.28))
        }
        particles.step(dt: dt)
        stepOutfit(dt: dt)
        stepArm(dt: dt)

        // Blink: irregular, lids sweeping (Tako: blink decays at 8/s).
        if clock > nextBlink, !isSleeping {
            blink = 1
            nextBlink = clock + Double.random(in: 2.4...6.5)
        }
        blink = max(0, blink - dt * 8)
        let lidGoal = blink > 0 ? abs(cos(blink * .pi))
            : (mood.isYawning ? 0.4 : 1)
        lid += (lidGoal - lid) * min(1, dt * 22)
        let heavyGoal = mood.heavyGoal(reaching: armOut > 6,
                                       reading: state.isWatching
                                           && state.isRecording)
        heavy += (heavyGoal - heavy) * min(1, dt * 12)

        // Sprout pop spring.
        let sproutTarget = state.hasSprout ? 1.0 : 0.0
        sproutPopV += ((sproutTarget - sproutPop) * 260 - sproutPopV * 15) * dt
        sproutPop += sproutPopV * dt

        if let start = grabStart,
           clock - start > PetCharGrab.totalDuration + 0.1 {
            grabStart = nil
            grabChars = []
            localPop = max(localPop, 0.35)   // absorbed: a gulp
        }
        // Gaze spring toward the look vector.
        let look = lookVector()
        gaze = petMix(gaze, look, min(1, dt * (mood.isDizzy ? 40 : 11)))
    }

    private func cursorNear(_ distance: Double) -> Bool {
        let o = state.cursorOffset
        return (o.width != 0 || o.height != 0)
            && Double(hypot(o.width, o.height)) < distance
    }

    private func perform(_ act: PetIdleAct) {
        switch act {
        case .hop:
            startHop(velocity: 210)
            skin?.kickAll(strength: 70, phase: Double.random(in: 0...6.28))
        case .peek:
            peekSide = Double(state.cursorOffset.width) > 0 ? -1 : 1
        case .highFive:
            highFiveTouched = false
        case .doodle:
            doodleShape = (doodleShape + 1) % 4
            doodleDone = false
        case .attachedKick:
            skin?.kickAll(strength: 55, phase: Double.random(in: 0...6.28))
        case .attachedPat:
            armPatUntil = clock + 1.1
            if let edge = state.attachedEdge {
                let dir = contentDirection(edge)
                let along = dir.normal
                armPatGoal = center + dir * (radius * 1.7)
                    + along * Double.random(in: -24...24)
            }
        case .yawnStretch, .glance, .smirk, .puddle,
             .attachedGlance, .attachedSmirk:
            break   // timers live in the mood machine
        }
    }

    /// Lean bulge toward the cursor; shy of leaning while grabbed,
    /// sleeping, recording (the swell speaks instead) or attached.
    private func leanVector() -> PetPoint {
        if isDragged || isSleeping || state.isWatching || state.isChatSeated
            || state.isRecording || mood.isPuddle {
            leanCurrent = petMix(leanCurrent,
                                 PetPoint(x: state.isWhispering ? -0.16 : 0,
                                          y: 0),
                                 0.2)
            return leanCurrent
        }
        // PetLeanPolicy is continuous through the centre (no
        // sign-flip bulge); smoothing here absorbs the tick-rate
        // steps in cursorOffset so hover never shakes sideways.
        let target = PetLeanPolicy.vector(
            cursorOffset: PetPoint(
                x: Double(state.cursorOffset.width),
                y: Double(state.cursorOffset.height)),
            gazeOffset: PetPoint(
                x: Double(state.gazeOffset.width),
                y: Double(state.gazeOffset.height)))
        leanCurrent = petMix(leanCurrent, target, 0.18)
        return leanCurrent
    }

    private func lookVector() -> PetPoint {
        if mood.isDizzy {
            return PetPoint(x: cos(clock * 11), y: sin(clock * 11))
        }
        if mood.isGuilty {
            // Looks anywhere but at you.
            let away = PetPoint(x: -Double(state.cursorOffset.width),
                                y: -Double(state.cursorOffset.height))
            return (away.unit + PetPoint(x: 0, y: 0.5)).unit
        }
        if mood.isOops { return PetPoint(x: -0.8, y: -0.5) }
        if state.isThinking {
            return PetPoint(x: sin(clock * 2.4) * 0.7, y: 1)
        }
        if state.isWhispering { return PetPoint(x: -0.8, y: 0.2) }
        if let edge = state.previewEdge, isDragged {
            return contentDirection(edge)
        }
        if armOut > 6 {
            let to = armTip - center
            if to.length > 2 { return to.unit }
        }
        if state.isWatching && state.isRecording && !state.isChatSeated, let edge = state.attachedEdge {
            // Reading the window it holds, scanning a little.
            let dir = contentDirection(edge)
            return dir + dir.normal * (sin(clock * 2) * 0.4)
        }
        if mood.isLookingAside {
            if state.isWatching, let edge = state.attachedEdge {
                return contentDirection(edge)
            }
            return mood.lookDirection
        }
        if isDragged, hypot(state.velocity.width, state.velocity.height) > 90 {
            return PetPoint(x: -Double(state.velocity.width),
                            y: -Double(state.velocity.height)).unit
        }
        if isThrown {
            return PetPoint(x: Double(state.velocity.width),
                            y: Double(state.velocity.height)).unit
        }
        if let glance = PetHoverLook.look(
            hoverTime: hoverTime,
            cursorSide: Double(state.cursorOffset.width)) {
            // Close up it won't meet your eye for long: one
            // smooth glance aside and back (the old sign-of-sine
            // square wave snapped the eyes left/right ~3x/s).
            return glance
        }
        if isCrawling {
            return PetPoint(x: crawlDirection, y: 0.15)
        }
        return PetPoint(
            x: petClamp(Double(state.gazeOffset.width) / 3.4, -1, 1),
            y: petClamp(-Double(state.gazeOffset.height) / 2.6, -1, 1))
    }
}
