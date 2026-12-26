// GooPetView+Arm.swift — reaching arm and doodle scene.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    // MARK: - Reaching arm

    func armRest() -> PetPoint {
        if state.isWatching, let edge = state.attachedEdge {
            return center + contentDirection(edge) * (radius * 0.55)
        }
        return legPoints(armLeg)[2]
    }

    private func armGoal() -> PetPoint? {
        if state.isChatSeated || mood.isGuilty || isSleeping || mood.isPuddle { return nil }
        if let scene = mood.scene {
            switch scene {
            case .highFive:
                return center + PetPoint(x: mood.sceneSide * radius * 1.6,
                                         y: radius * 0.9)
            case .doodle:
                return doodlePoint()
            default:
                break
            }
        }
        if clock < armPatUntil, let goal = armPatGoal,
           state.activityLively, !state.isRecording { return goal }
        if state.isWatching, state.isRecording, let edge = state.attachedEdge {
            // Working the window: a limb in it, feeling about.
            let dir = contentDirection(edge)
            return center + dir * (radius * 1.9)
                + dir.normal * (sin(clock * 2.3) * 26
                                + cos(clock * 1.7) * 18)
        }
        if state.isWatching, state.isThinking, let edge = state.attachedEdge {
            let dir = contentDirection(edge)
            return center + dir * (radius * 1.6)
                + dir.normal * (sin(clock * 0.9) * 14)
        }
        // The cursor has gone quiet nearby: go for it (lively,
        // idle, not recording — the same gate as idle play).
        let o = PetPoint(x: Double(state.cursorOffset.width),
                         y: Double(state.cursorOffset.height))
        if state.activityLively, behaviourIsResting, !state.isRecording,
           !state.isMenuOpen, !state.isWatching, mood.scene == nil,
           cursorStillTime > 2.5, o.length > radius + 14, o.length < 260 {
            return center + o
        }
        return nil
    }

    func stepArm(dt: Double) {
        var goal = armGoal()
        let rest = armRest()
        // Moved while the arm is out: caught. It was never doing
        // anything.
        if armOut > 12, cursorStillTime < 0.05, behaviourIsResting,
           !state.isWatching, mood.scene == nil, !mood.isGuilty {
            mood.caughtReaching()
            goal = nil
            armArrived = false
        }
        if let goal {
            if armOut < 2 {
                armLeg = goal.x >= center.x ? 3 : 0
            }
            let to = goal - armTip
            armTipV = armTipV + (to * 90 - armTipV * 13) * dt
            let quick = mood.scene != nil ? 170.0 : 62.0
            if armTipV.length > quick {
                armTipV = armTipV.unit * quick
            }
            if to.length <= 4, !armArrived {
                armArrived = true
                localPop = max(localPop, 0.5)
                if mood.scene == .highFive, !highFiveTouched {
                    // Wait for the cursor to meet it (checked below).
                }
            }
        } else {
            // Let go, it snaps home like elastic.
            let back = rest - armTip
            armTipV = armTipV + (back * 320 - armTipV * 15) * dt
            armArrived = false
        }
        armTip = armTip + armTipV * dt
        if goal == nil, (armTip - rest).length < 8, armTipV.length < 300 {
            armTip = rest
            armTipV = .zero
        }
        let wasOut = armOut
        armOut = (armTip - rest).length
        if goal == nil, wasOut > 10, armOut <= 10, armTipV.length > 120 {
            skin?.kickAll(strength: min(armTipV.length * 0.06, 70),
                          phase: Double.random(in: 0...6.28))
        }
        // Thinned while it moves fast, fills out when it stops.
        let thinGoal = 1 - petClamp(armTipV.length / 1100, 0, 0.32)
        armThickV += ((thinGoal - armThick) * 280 - armThickV * 8) * dt
        armThick = petClamp(armThick + armThickV * dt, 0.55, 1.35)

        // High-five: the cursor meets the raised limb.
        if mood.scene == .highFive, !highFiveTouched {
            let goalPoint = center + PetPoint(
                x: mood.sceneSide * radius * 1.6, y: radius * 0.9)
            let cursor = center + PetPoint(
                x: Double(state.cursorOffset.width),
                y: Double(state.cursorOffset.height))
            if cursorStillTime < 0.25,
               (cursor - goalPoint).length < radius * 0.65 {
                highFiveTouched = true
                mood.celebrate()
                localPop = max(localPop, 0.6)
                particles.spray(at: goalPoint, count: 7, speed: 110,
                                along: PetPoint(x: mood.sceneSide, y: 1),
                                randoms: randoms(7))
            }
        }
        if mood.scene == .doodle, !doodleDone,
           mood.clock > 0, doodleProgress() >= 1 {
            doodleDone = true
            if doodleShape % 2 == 0 { mood.celebrate() } else { mood.fumble() }
        }
    }

    // MARK: - Doodle scene

    private func doodleOrigin() -> PetPoint {
        center + PetPoint(x: mood.sceneSide * radius * 2.2, y: radius * 1.1)
    }

    func doodlePoints() -> [PetPoint] {
        let r = radius, origin = doodleOrigin()
        let shape: [(Double, Double)]
        switch doodleShape {
        case 0: shape = [(-1, 0), (0, 0.7), (1, 0), (0, -0.7), (-1, 0),
                         (-1.4, 0.6), (-1, 0), (-1.4, -0.6)]
        case 1: shape = [(0, 1), (0.25, 0.25), (1, 0.2), (0.4, -0.2),
                         (0.65, -0.9), (0, -0.45), (-0.65, -0.9),
                         (-0.4, -0.2), (-1, 0.2), (-0.25, 0.25), (0, 1)]
        case 2: shape = [(-0.7, 0), (-0.5, 0.6), (0, 0.8), (0.6, 0.5),
                         (0.7, -0.2), (0, -0.7), (-0.7, 0), (-0.25, 0),
                         (0, -0.2), (0.3, 0)]
        default: shape = [(-0.8, 0), (-0.25, -0.65), (0.9, 0.8)]
        }
        return shape.map {
            origin + PetPoint(x: $0.0 * r * 0.88 * mood.sceneSide,
                              y: $0.1 * r * 0.88)
        }
    }

    func doodleProgress() -> Double {
        // Scene runs 4.8s; drawing takes the first 2s. The mood
        // machine owns the deadline; progress derives from it.
        let remaining = mood.sceneUntil - mood.clock
        return petClamp((4.8 - remaining) / 2, 0, 1)
    }

    func doodlePoint() -> PetPoint {
        let points = doodlePoints()
        guard points.count > 1 else { return center }
        let progress = doodleProgress() * Double(points.count - 1)
        let i = min(points.count - 2, Int(progress))
        return petMix(points[i], points[i + 1], progress - Double(i))
    }
}
