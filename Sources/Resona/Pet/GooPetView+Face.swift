// GooPetView+Face.swift — face, mouth, bits/scenes, sprout/badge drawing.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    // MARK: - Face (Tako's looks, Resona's colours)

    func drawFace() {
        let c = center, r = radius
        let pop = max(mood.pop, localPop)
        // Face sloshes inside the body under acceleration.
        let slosh = PetPoint(x: Double(state.faceSlosh.width) * 0.55,
                             y: -Double(state.faceSlosh.height) * 0.55)
        let eye = c + PetPoint(x: r * 0.08, y: r * 0.14) + slosh
        eyeCenter = eye
        let soft = state.outfit == .whale
        let wide = 1 + pop * 0.22 + (isDragged ? 0.12 : 0)
        func across(_ p: PetPoint) -> (PetPoint, Double) {
            let q = (p - c) * (1 / r)
            let t = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn)
            return (PetPoint(x: c.x + t.x * r, y: p.y), t.squeeze)
        }
        let (left, squeezeL) = across(eye + PetPoint(x: -r * 0.33, y: r * 0.02))
        let (right, squeezeR) = across(eye + PetPoint(x: r * 0.33, y: -r * 0.05))
        let lRX = r * 0.30 * wide * squeezeL, lRY = r * 0.37 * wide
        let rRX = r * 0.25 * wide * squeezeR, rRY = r * 0.32 * wide
        let happy = mood.isHappy && !mood.isDizzy
        if happy {
            // Pleased: eyes squeezed into two upward arcs.
            func arc(_ p: PetPoint, _ w: Double) -> CGPath {
                let q = CGMutablePath()
                q.move(to: pt(p + PetPoint(x: -w, y: -w * 0.2)))
                q.addQuadCurve(to: pt(p + PetPoint(x: w, y: -w * 0.2)),
                               control: pt(p + PetPoint(x: 0, y: w * 1.2)))
                q.addQuadCurve(to: pt(p + PetPoint(x: -w, y: -w * 0.2)),
                               control: pt(p + PetPoint(x: 0, y: w * 0.45)))
                q.closeSubpath()
                return q
            }
            eyeL.path = arc(left, lRX)
            eyeR.path = arc(right, rRX)
        } else if isSleeping {
            // Eyes shut: two soft downward curves.
            func shut(_ p: PetPoint, _ w: Double) -> CGPath {
                let q = CGMutablePath()
                q.move(to: pt(p + PetPoint(x: -w, y: 0)))
                q.addQuadCurve(to: pt(p + PetPoint(x: w, y: 0)),
                               control: pt(p + PetPoint(x: 0, y: -w * 0.7)))
                q.addQuadCurve(to: pt(p + PetPoint(x: -w, y: 0)),
                               control: pt(p + PetPoint(x: 0, y: -w * 0.32)))
                q.closeSubpath()
                return q
            }
            eyeL.path = shut(left, lRX)
            eyeR.path = shut(right, rRX)
        } else {
            eyeL.path = ellipse(left, lRX, max(0.7, lRY * lid))
            eyeR.path = ellipse(right, rRX, max(0.7, rRY * lid))
        }
        let open = !happy && !isSleeping
        let showing = lid > 0.3 && open && !mood.isDizzy
        // The lid's shadow in the eye.
        eyeShadeL.path = open ? ellipse(left, lRX, max(0.7, lRY * lid))
            .subtracting(ellipse(left + PetPoint(x: 0, y: -r * 0.07),
                                 lRX * 1.04, max(0.7, lRY * lid))) : nil
        eyeShadeR.path = open ? ellipse(right, rRX, max(0.7, rRY * lid))
            .subtracting(ellipse(right + PetPoint(x: 0, y: -r * 0.07),
                                 rRX * 1.04, max(0.7, rRY * lid))) : nil
        let pL = left + gaze * (lRX * 0.43)
        let pR = right + gaze * (rRX * 0.43)
        let pupilBoost = state.isDropTargeted ? 1.25 : 1.0
        let prL = lRX * 0.5 * pupilBoost, prR = rRX * 0.5 * pupilBoost
        pupilL.path = showing ? ellipse(pL, prL, prL) : nil
        pupilR.path = showing ? ellipse(pR, prR, prR) : nil
        func shine(_ p: PetPoint, _ pr: Double) -> CGPath {
            let big = ellipse(p + PetPoint(x: -pr * 0.32, y: pr * 0.36),
                              pr * 0.27, pr * 0.27)
            guard soft else { return big }
            let both = CGMutablePath()
            both.addPath(big)
            both.addPath(ellipse(p + PetPoint(x: pr * 0.34, y: -pr * 0.30),
                                 pr * 0.13, pr * 0.13))
            return both
        }
        sparkL.path = showing ? shine(pL, prL) : nil
        sparkR.path = showing ? shine(pR, prR) : nil

        // Dizzy: the pupils become spirals, slowly turning.
        if mood.isDizzy {
            let spin = CGMutablePath()
            for (p, size) in [(left, lRX), (right, rRX)] {
                var a = 0.0
                spin.move(to: pt(p))
                while a < 14 {
                    a += 0.45
                    let radiusHere = a * size * 0.06
                    spin.addLine(to: pt(p + PetPoint(
                        x: cos(a + clock * 5), y: sin(a + clock * 5))
                        * radiusHere))
                }
            }
            swirl.lineWidth = max(0.9, r * 0.055)
            swirl.path = spin
        } else {
            swirl.path = nil
        }

        // Heavy upper lids, only where they cover the white.
        func lidShape(_ p: PetPoint, _ rx: Double, _ ry: Double) -> CGPath? {
            guard heavy > 0.03, open, !mood.isDizzy else { return nil }
            let top = p.y + ry + 1.5
            let bottom = p.y + ry - ry * 2 * heavy
            let q = CGMutablePath()
            q.move(to: pt(PetPoint(x: p.x - rx - 1.5, y: top)))
            q.addLine(to: pt(PetPoint(x: p.x + rx + 1.5, y: top)))
            q.addLine(to: pt(PetPoint(x: p.x + rx + 1.5, y: bottom)))
            q.addQuadCurve(to: pt(PetPoint(x: p.x - rx - 1.5, y: bottom)),
                           control: pt(PetPoint(x: p.x, y: bottom - r * 0.04)))
            q.closeSubpath()
            return q.intersection(
                ellipse(p, rx + 0.8, max(0.7, ry * lid) + 0.8))
        }
        func liner(_ p: PetPoint, _ rx: Double, _ ry: Double,
                   _ out: Double) -> CGPath? {
            guard open, !mood.isDizzy, lid > 0.3 else { return nil }
            let white = ellipse(p, rx, max(0.7, ry * lid))
            return white.subtracting(ellipse(
                p + PetPoint(x: -out * r * 0.035, y: -r * 0.06),
                rx * 1.03, max(0.7, ry * lid)))
        }
        lidL.path = soft ? liner(left, lRX, lRY, -1)
            : lidShape(left, lRX, lRY)
        lidR.path = soft ? liner(right, rRX, rRY, 1)
            : lidShape(right, rRX, rRY)

        // Blush only when pleased (Tako is black and white; the
        // rosy cheek is Resona's, kept for happy/pat moments).
        let blushAlpha: Float = happy || state.isPatting ? 1 : 0
        blushL.opacity = blushAlpha
        blushR.opacity = blushAlpha
        if blushAlpha > 0 {
            blushL.path = ellipse(
                PetPoint(x: eye.x - r * 0.58, y: eye.y - r * 0.34),
                r * 0.15, r * 0.085)
            blushR.path = ellipse(
                PetPoint(x: eye.x + r * 0.58, y: eye.y - r * 0.34),
                r * 0.15, r * 0.085)
        }

        drawMouth(eye: eye, pop: pop)
    }

    private func drawMouth(eye: PetPoint, pop: Double) {
        let r = radius
        let q = (eye + PetPoint(x: 0, y: -r * 0.5) - center) * (1 / r)
        let turned = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn)
        let m = PetPoint(x: center.x + turned.x * r, y: eye.y - r * 0.5)
        mouthCenter = m
        let soft = state.outfit == .whale
        var plain = true
        let path = CGMutablePath()
        // Left resting on it for a moment, it starts nibbling the
        // cursor; a pop bares the teeth too.
        let chomp = hoverTime > 1
            ? abs(sin(clock * 11)) * 0.75 + 0.15 : pop
        if mood.isHappy {
            // A wide open smile.
            path.move(to: pt(m + PetPoint(x: -r * 0.24, y: r * 0.02)))
            path.addQuadCurve(to: pt(m + PetPoint(x: r * 0.24, y: r * 0.02)),
                              control: pt(m + PetPoint(x: 0, y: -r * 0.05)))
            path.addQuadCurve(to: pt(m + PetPoint(x: -r * 0.24, y: r * 0.02)),
                              control: pt(m + PetPoint(x: 0, y: -r * 0.36)))
            path.closeSubpath()
        } else if mood.isOops {
            plain = false
            // An awkward little frown.
            path.move(to: pt(m + PetPoint(x: -r * 0.15, y: -r * 0.08)))
            path.addQuadCurve(to: pt(m + PetPoint(x: r * 0.15, y: -r * 0.08)),
                              control: pt(m + PetPoint(x: 0, y: r * 0.04)))
            path.addQuadCurve(to: pt(m + PetPoint(x: -r * 0.15, y: -r * 0.08)),
                              control: pt(m + PetPoint(x: 0, y: -r * 0.04)))
            path.closeSubpath()
        } else if mood.isGuilty {
            plain = false
            // Whistling innocently, off to one side.
            path.addPath(ellipse(m + PetPoint(x: r * 0.2, y: -r * 0.04),
                                 r * 0.07, r * 0.08))
        } else if !soft && (armOut > 6 || mood.isSmirking) && chomp <= 0.14
                    && !state.isRecording {
            plain = false
            // The smirk.
            path.move(to: pt(m + PetPoint(x: -r * 0.2, y: -r * 0.05)))
            path.addQuadCurve(to: pt(m + PetPoint(x: r * 0.27, y: r * 0.09)),
                              control: pt(m + PetPoint(x: r * 0.08, y: -r * 0.1)))
            path.addQuadCurve(to: pt(m + PetPoint(x: -r * 0.2, y: -r * 0.05)),
                              control: pt(m + PetPoint(x: r * 0.08, y: -r * 0.19)))
            path.closeSubpath()
        } else if mood.isPuddle {
            plain = false
            path.addRect(CGRect(x: m.x - r * 0.16, y: m.y - 0.55,
                                width: r * 0.32, height: 1.1))
        } else if isSleeping {
            plain = false
            path.addPath(ellipse(
                m + PetPoint(x: 0, y: -r * 0.05), r * 0.07,
                r * 0.07 * (1 + 0.5 * sin(clock * 1.1))))
        } else if mood.isYawning {
            plain = false
            path.addPath(ellipse(m + PetPoint(x: 0, y: -r * 0.08),
                                 r * 0.16, r * 0.24))
        } else if mood.isDizzy {
            plain = false
            path.move(to: pt(m + PetPoint(x: -r * 0.24, y: 0)))
            for i in 1...4 {
                let up: Double = i % 2 == 0 ? 1 : -1
                path.addQuadCurve(
                    to: pt(m + PetPoint(x: -r * 0.24 + r * 0.12 * Double(i), y: 0)),
                    control: pt(m + PetPoint(
                        x: -r * 0.3 + r * 0.12 * Double(i), y: up * r * 0.1)))
            }
            for i in (0...3).reversed() {
                path.addLine(to: pt(m + PetPoint(
                    x: -r * 0.24 + r * 0.12 * Double(i), y: -r * 0.02)))
            }
            path.closeSubpath()
        } else if !soft && chomp > 0.14 && !state.isRecording {
            plain = false
            // Venom teeth.
            let w = r * (0.34 + chomp * 0.16)
            let h = r * (0.06 + chomp * 0.3)
            let teeth = 4
            let step = (w * 2) / Double(teeth)
            path.move(to: pt(m + PetPoint(x: -w, y: 0)))
            for i in 0..<teeth {
                path.addLine(to: pt(m + PetPoint(
                    x: -w + step * (Double(i) + 0.5), y: r * 0.07)))
                path.addLine(to: pt(m + PetPoint(
                    x: -w + step * (Double(i) + 1), y: 0)))
            }
            path.addQuadCurve(to: pt(m + PetPoint(x: -w, y: 0)),
                              control: pt(m + PetPoint(x: 0, y: -h * 2)))
            path.closeSubpath()
        } else if isDragged || isThrown {
            plain = false
            // Surprised O, wider the faster it flies.
            let speed = Double(hypot(state.velocity.width, state.velocity.height))
            let s = petClamp(speed / 900, 0.09, 0.2) * r
            path.addPath(ellipse(m + PetPoint(x: 0, y: -r * 0.05),
                                 s * 0.85, s))
        } else if state.isWhispering {
            plain = false
            path.addPath(ellipse(m + PetPoint(x: -r * 0.12, y: 0),
                                 r * 0.06, r * 0.07))
        } else if state.isRecording && !state.isPaused {
            plain = false
            // Listening: a small o that breathes with the voice.
            let s = r * (0.05 + 0.06 * min(1, state.level * 1.6))
            path.addPath(ellipse(m, s * 0.85, s))
        } else {
            // A smile as one soft stroke with round ends; smaller
            // and flatter while thinking.
            let w = r * (state.isThinking ? 0.1 : 0.19)
            let h = r * (state.isThinking ? 0.03 : 0.16)
            let arc = CGMutablePath()
            arc.move(to: pt(m + PetPoint(x: -w, y: 0)))
            arc.addQuadCurve(to: pt(m + PetPoint(x: w, y: 0)),
                             control: pt(m + PetPoint(x: 0, y: -h)))
            path.addPath(arc.copy(strokingWithWidth: max(1.1, r * 0.075),
                                  lineCap: .round, lineJoin: .round,
                                  miterLimit: 1))
        }
        if plain && soft {
            mouth.path = nil
            drawWhaleMouth(at: m, wide: mood.isHappy)
        } else {
            mouth.path = path
            clearWhaleMouth()
        }
    }

    func drawBitsAndScenes() {
        let bits = CGMutablePath()
        for drop in particles.drops {
            let stretch = 1 + min(1, drop.velocity.length / 500)
            bits.addPath(ellipse(drop.position,
                                 drop.radius / stretch.squareRoot(),
                                 drop.radius * stretch.squareRoot()))
        }
        for stain in particles.stains {
            let r = stain.radius * min(1, stain.life / 0.9)
            bits.addPath(ellipse(stain.position, r * 0.8, r * 1.5))
        }
        if state.isWatching, state.isRecording, strands.stuck[1] {
            // A bead of goo travels down the middle strand while
            // it reads the window.
            let p = (clock * 0.9).truncatingRemainder(dividingBy: 1)
            let anchor = anchorPoint(1, edge: state.attachedEdge)
            let bead = 1.2 + 2 * sin(p * .pi)
            bits.addPath(ellipse(petMix(anchor, center, p), bead, bead))
        }
        bitsLayer.path = bits.isEmpty ? nil : bits

        let ink = CGMutablePath()
        for puff in particles.ink {
            let size = puff.radius * min(1, puff.life / 0.45)
            ink.addPath(ellipse(puff.position, size, size))
        }
        inkLayer.path = ink.isEmpty ? nil : ink

        // Doodle scene: the arm draws, the line stays a moment.
        if mood.scene == .doodle {
            let points = doodlePoints()
            let progress = doodleProgress() * Double(max(1, points.count - 1))
            let count = min(points.count, Int(progress) + 1)
            let line = CGMutablePath()
            let fill = CGMutablePath()
            if let first = points.first {
                line.move(to: pt(first))
                for (i, p) in points.prefix(count).dropFirst().enumerated() {
                    line.addLine(to: pt(p))
                    fill.addPath(ellipse(
                        p, radius * (i % 2 == 0 ? 0.045 : 0.065),
                        radius * 0.05))
                }
                if count < points.count {
                    line.addLine(to: pt(doodlePoint()))
                }
            }
            idleLines.lineWidth = max(1, radius * 0.11)
            idleLines.path = line
            idleInk.path = fill
            let remaining = mood.sceneUntil - mood.clock
            idleLines.opacity = Float(petClamp(remaining / 1.5, 0, 1))
            idleInk.opacity = idleLines.opacity
        } else {
            idleLines.path = nil
            idleInk.path = nil
        }
    }

    func drawSproutAndBadge() {
        let c = center, r = radius
        if sproutPop > 0.03 && !isSleeping {
            let base = PetPoint(x: c.x, y: c.y + r * 1.02)
            let h = r * 0.42 * sproutPop
            let path = CGMutablePath()
            path.move(to: pt(base))
            path.addQuadCurve(
                to: CGPoint(x: base.x, y: base.y + h),
                control: CGPoint(x: base.x + 2, y: base.y + h * 0.6))
            for side in [-1.0, 1.0] {
                let tip = PetPoint(x: base.x + side * r * 0.30 * sproutPop,
                                   y: base.y + h + r * 0.10 * sproutPop)
                path.move(to: CGPoint(x: base.x, y: base.y + h * 0.92))
                path.addQuadCurve(
                    to: pt(tip),
                    control: CGPoint(x: base.x + side * r * 0.10,
                                     y: base.y + h + r * 0.16 * sproutPop))
                path.addQuadCurve(
                    to: CGPoint(x: base.x, y: base.y + h * 0.92),
                    control: CGPoint(x: base.x + side * r * 0.22 * sproutPop,
                                     y: base.y + h * 0.72))
            }
            sprout.path = path.copy(strokingWithWidth: 2.6, lineCap: .round,
                                    lineJoin: .round, miterLimit: 1)
        } else {
            sprout.path = nil
        }
        badge.path = state.hasUpdate
            ? ellipse(PetPoint(x: c.x + r * 0.95, y: c.y + r * 0.95), 4.5, 4.5)
            : nil
        // Sleeping: Z's rise, sway and grow, two taking turns.
        // Whale Girl blows soft dream bubbles in drawWhale instead.
        if isSleeping && state.outfit != .whale {
            let path = CGMutablePath()
            for k in 0..<2 {
                let age = (clock + Double(k) * 1.5)
                    .truncatingRemainder(dividingBy: 3)
                guard age < 2.2 else { continue }
                let start = c + PetPoint(x: r * 0.7, y: r * 0.8)
                let p = start + PetPoint(
                    x: (5.0 / 3) * (cos((2.2 - age) * 3) - cos(2.2 * 3)),
                    y: 11 * age)
                let s = 2 + age * 1.1
                path.move(to: pt(p + PetPoint(x: -s, y: s)))
                path.addLine(to: pt(p + PetPoint(x: s, y: s)))
                path.addLine(to: pt(p + PetPoint(x: -s, y: -s)))
                path.addLine(to: pt(p + PetPoint(x: s, y: -s)))
            }
            zLayer.path = path
            zLayer.opacity = 0.9
        } else {
            zLayer.path = nil
            zLayer.opacity = 0
        }
    }
}
