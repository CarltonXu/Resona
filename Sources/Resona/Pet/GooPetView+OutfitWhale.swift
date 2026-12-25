// GooPetView+OutfitWhale.swift — whale outfit drawing.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    /// Whale girl after Tako's Whale.swift: black forked tail
    /// low on her back, lifting/wagging by mood; white lace
    /// apron low on her front with the little blue whale;
    /// pink blush strokes; spout when pleased; hearts when
    /// stroked, bubbles while thinking/asleep.
    func drawWhale(baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let black = outfitColor(0.055, 0.055, 0.09)
        // Tail: springs out at 0.7 s, root tucked behind the
        // goo, fluke forked with a notch; seen from the front
        // it peeks round the side opposite the face turn.
        let tailIn = PetOutfitEntrance.popIn(
            elapsed: elapsed, at: PetOutfitEntrance.whaleTailAt)
        if tailIn > 0.02 {
            let side: Double = turn > 0.08 ? -1 : 1
            let wag = sin(wagPhase) * r * 0.14
                * (0.4 + abs(tailLift))
            let liftY = tailLift * r * 0.55
            let rootTop = PetPoint(x: c.x + side * r * 0.50,
                                   y: c.y - r * 0.18 * squashY)
            let rootBottom = PetPoint(x: c.x + side * r * 0.60,
                                      y: c.y - r * 0.74 * squashY)
            let stem = PetPoint(
                x: c.x + side * r * (0.55 + 0.72 * tailIn),
                y: c.y - r * 0.52 * squashY + liftY + wag)
            let flukeTop = PetPoint(
                x: c.x + side * r * (0.55 + 1.30 * tailIn),
                y: stem.y + r * 0.82 * tailIn)
            let notch = PetPoint(
                x: c.x + side * r * (0.55 + 0.86 * tailIn),
                y: stem.y)
            let flukeBottom = PetPoint(
                x: c.x + side * r * (0.55 + 1.30 * tailIn),
                y: stem.y - r * 0.82 * tailIn)
            let tail = CGMutablePath()
            tail.move(to: pt(rootTop))
            tail.addCurve(to: pt(flukeTop),
                          control1: pt(stem + PetPoint(
                              x: 0, y: r * 0.38)),
                          control2: pt(PetPoint(
                              x: flukeTop.x - side * r * 0.30,
                              y: flukeTop.y - r * 0.10)))
            tail.addQuadCurve(
                to: pt(notch),
                control: pt(PetPoint(
                    x: stem.x + side * r * 0.52,
                    y: stem.y + r * 0.22)))
            tail.addQuadCurve(
                to: pt(flukeBottom),
                control: pt(PetPoint(
                    x: stem.x + side * r * 0.52,
                    y: stem.y - r * 0.22)))
            tail.addCurve(to: pt(rootBottom),
                          control1: pt(PetPoint(
                              x: flukeBottom.x - side * r * 0.30,
                              y: flukeBottom.y + r * 0.10)),
                          control2: pt(stem + PetPoint(
                              x: 0, y: -r * 0.38)))
            tail.closeSubpath()
            outfitBack.fillColor = black
            outfitBack.path = tail
            // Pale rim light along the fluke's top edge.
            let rim = CGMutablePath()
            rim.move(to: pt(stem + PetPoint(x: 0, y: r * 0.30)))
            rim.addQuadCurve(
                to: pt(flukeTop - PetPoint(x: side * r * 0.06,
                                           y: r * 0.08)),
                control: pt(PetPoint(
                    x: (stem.x + flukeTop.x) / 2,
                    y: flukeTop.y - r * 0.16)))
            detailA.strokeColor = outfitColor(0.75, 0.85, 1, 0.55)
            detailA.lineWidth = 1.6
            detailA.lineCap = .round
            detailA.path = rim
        }
        // Apron: pops on at 0.35 s from its middle, lace
        // scallops round the hem, straps over the shoulders,
        // little blue whale with eye and spout dots.
        let apronIn = PetOutfitEntrance.popIn(
            elapsed: elapsed, at: PetOutfitEntrance.whaleApronAt)
        if apronIn > 0.02, !mood.isPuddle {
            let ac = PetPoint(x: baseX, y: c.y - r * 0.92 * squashY)
            let aw = r * 0.84 * squeeze * apronIn
            let ah = r * 0.47 * squashY * apronIn
            let bib = CGMutablePath()
            bib.addPath(ellipse(ac, aw, ah))
            for k in 0..<9 {
                let f = Double(k) / 8 - 0.5
                bib.addPath(ellipse(
                    PetPoint(x: ac.x + f * aw * 1.9,
                             y: ac.y - ah + abs(f) * ah * 0.9),
                    r * 0.10 * apronIn, r * 0.10 * apronIn))
            }
            // Shoulder straps.
            for side in [-1.0, 1.0] {
                bib.move(to: pt(PetPoint(
                    x: ac.x + side * aw * 0.72, y: ac.y + ah * 0.55)))
                bib.addQuadCurve(
                    to: pt(PetPoint(
                        x: ac.x + side * aw * 0.95,
                        y: ac.y + ah * 2.1)),
                    control: pt(PetPoint(
                        x: ac.x + side * aw * 1.05,
                        y: ac.y + ah * 1.3)))
                bib.addLine(to: pt(PetPoint(
                    x: ac.x + side * aw * 0.62,
                    y: ac.y + ah * 2.1)))
                bib.addQuadCurve(
                    to: pt(PetPoint(
                        x: ac.x + side * aw * 0.45,
                        y: ac.y + ah * 0.55)),
                    control: pt(PetPoint(
                        x: ac.x + side * aw * 0.72,
                        y: ac.y + ah * 1.3)))
                bib.closeSubpath()
            }
            apron.fillColor = outfitColor(1, 1, 1, 0.97)
            apron.strokeColor = outfitColor(0.72, 0.80, 0.92, 0.9)
            apron.lineWidth = 1
            apron.path = bib
            // Lace dots along the hem.
            let lace = CGMutablePath()
            for k in 0..<11 {
                let f = Double(k) / 10 - 0.5
                lace.addPath(ellipse(
                    PetPoint(x: ac.x + f * aw * 1.85,
                             y: ac.y - ah * 0.92 + abs(f) * ah * 0.8),
                    1.3, 1.3))
            }
            detailB.fillColor = outfitColor(0.55, 0.75, 0.98, 0.9)
            detailB.path = lace
            // The little blue whale.
            let mark = CGMutablePath()
            let mw = r * 0.26 * squeeze * apronIn
            let mh = r * 0.17 * apronIn
            mark.addPath(ellipse(ac, mw, mh))
            mark.move(to: pt(ac + PetPoint(x: mw * 0.85, y: mh * 0.2)))
            mark.addLine(to: pt(ac + PetPoint(x: mw * 1.55,
                                              y: mh * 1.05)))
            mark.addLine(to: pt(ac + PetPoint(x: mw * 1.30, y: 0)))
            mark.addLine(to: pt(ac + PetPoint(x: mw * 1.55,
                                              y: -mh * 1.05)))
            mark.closeSubpath()
            apronMark.fillColor = outfitColor(0.25, 0.55, 0.95)
            apronMark.path = mark
            let eye = CGMutablePath()
            eye.addPath(ellipse(
                ac + PetPoint(x: -mw * 0.45, y: mh * 0.25),
                1.6, 1.6))
            for (dx, dy) in [(-0.2, 1.5), (0.15, 1.9), (0.5, 1.5)]
                as [(Double, Double)] {
                eye.addPath(ellipse(
                    ac + PetPoint(x: dx * mw, y: dy * mh),
                    1.4, 1.9))
            }
            detailC.fillColor = outfitColor(0.08, 0.16, 0.38)
            detailC.path = eye
        }
        // Pink blush strokes with a glow (Tako whale cheeks).
        let petted = state.isHovered && !isDragged
        let blush = CGMutablePath(), glow = CGMutablePath()
        for side in [-1.0, 1.0] {
            for dx in [0.55, 0.69] {
                let p = PetPoint(
                    x: baseX + side * dx * r * squeeze,
                    y: c.y - r * 0.10 * squashY)
                blush.move(to: pt(p + PetPoint(x: -r * 0.03,
                                               y: r * 0.035)))
                blush.addLine(to: pt(p + PetPoint(x: r * 0.03,
                                                  y: -r * 0.035)))
            }
            glow.addPath(ellipse(
                PetPoint(x: baseX + side * r * 0.62 * squeeze,
                         y: c.y - r * 0.10 * squashY),
                r * 0.18, r * 0.10))
        }
        earInnerL.strokeColor = outfitColor(
            0.95, 0.60, 0.59, petted ? 1 : 0.85)
        earInnerL.lineWidth = r * 0.062
        earInnerL.lineCap = .round
        earInnerL.shadowColor = outfitColor(1, 0.45, 0.45)
        earInnerL.shadowRadius = 2.5
        earInnerL.shadowOpacity = 0.5
        earInnerL.path = blush
        earInnerR.fillColor = outfitColor(0.97, 0.45, 0.50, 0.16)
        earInnerR.path = glow
        // Spout: separate arcing streams, not a solid column.
        // Droplets shoot up narrow from the crown, separate
        // into lanes, arc under gravity and fall back round
        // her head; a thin central jet ties them together.
        let height = PetOutfitEntrance.spoutHeight(
            elapsed: clock - spoutAt, power: spoutPower)
        if height > 0.01, !mood.isPuddle, !isSleeping {
            let base = PetPoint(x: baseX, y: domeY + r * 0.30)
            let power = 0.55 + 0.45 * spoutPower
            let sway = sin(clock * 7) * 0.035
            let streams = CGMutablePath()
            let drops = CGMutablePath()
            for lane in -2...2 {
                var prev: PetPoint?
                for step in 0...10 {
                    let phase = Double(step) / 10
                    guard let d = PetWhaleWater.spoutDrop(
                        lane: lane, phase: phase,
                        height: height * power) else { continue }
                    let p = PetPoint(
                        x: base.x + (d.x + sway * phase) * r,
                        y: base.y + d.y * r * 1.35)
                    if phase < 0.55 {
                        if let prev {
                            streams.move(to: pt(prev))
                            streams.addLine(to: pt(p))
                        }
                        prev = p
                    }
                    if step % 2 == 0 || phase > 0.6 {
                        drops.addPath(ellipse(
                            p, r * d.r * 0.8, r * d.r * 1.35))
                    }
                }
            }
            // Crown foam where the jet leaves her head.
            drops.addPath(ellipse(base, r * 0.16, r * 0.07))
            spout.fillColor = nil
            spout.strokeColor = outfitColor(0.45, 0.85, 1, 0.75)
            spout.lineWidth = 2.4
            spout.lineCap = .round
            spout.opacity = Float(min(1, height * 2.5))
            spout.path = streams
            waterLayer.fillColor = outfitColor(0.55, 0.90, 1, 0.95)
            waterLayer.strokeColor = outfitColor(0.25, 0.65, 1, 0.85)
            waterLayer.lineWidth = 0.8
            waterLayer.opacity = Float(min(1, height * 2.5))
            waterLayer.path = drops
        }
        // Hearts when stroked; bubbles while thinking/asleep.
        let particles = CGMutablePath()
        if petted, !isSleeping {
            for i in 0..<3 {
                let u = (clock * 0.7 + Double(i) / 3)
                    .truncatingRemainder(dividingBy: 1)
                let p = PetPoint(
                    x: baseX + r * (0.85 + sin(u * 5) * 0.10),
                    y: c.y + r * (0.35 + u * 0.85))
                let s = r * 0.16 * (0.5 + u * 0.7)
                particles.move(to: pt(p + PetPoint(x: 0, y: -s)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: -s, y: s * 0.35)),
                    control1: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.2)),
                    control2: pt(p + PetPoint(x: -s * 1.1, y: s * 0.7)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: 0, y: s * 0.55)),
                    control1: pt(p + PetPoint(x: -s * 0.55, y: s * 1.05)),
                    control2: pt(p + PetPoint(x: -s * 0.2, y: s * 0.75)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: s, y: s * 0.35)),
                    control1: pt(p + PetPoint(x: s * 0.2, y: s * 0.75)),
                    control2: pt(p + PetPoint(x: s * 0.55, y: s * 1.05)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: 0, y: -s)),
                    control1: pt(p + PetPoint(x: s * 1.1, y: s * 0.7)),
                    control2: pt(p + PetPoint(x: s * 0.4, y: -s * 0.2)))
                particles.closeSubpath()
            }
            particleLayer.fillColor = outfitColor(0.98, 0.45, 0.60, 0.9)
            particleLayer.path = particles
        } else if state.isThinking || isSleeping {
            for i in 0..<5 {
                let u = (clock * 0.35 + Double(i) / 5)
                    .truncatingRemainder(dividingBy: 1)
                let p = PetPoint(
                    x: baseX + sin(clock * 3 + Double(i) * 2.1)
                        * r * 0.22,
                    y: domeY + r * (0.45 + u * 1.15))
                let br = r * (0.06 + u * 0.10)
                particles.addPath(ellipse(p, br, br))
                particles.addPath(ellipse(
                    p + PetPoint(x: -br * 0.35, y: br * 0.35),
                    br * 0.32, br * 0.32))
            }
            particleLayer.strokeColor = outfitColor(
                0.55, 0.85, 1, 0.85)
            particleLayer.fillColor = outfitColor(
                0.70, 0.92, 1, 0.18)
            particleLayer.lineWidth = 1.2
            particleLayer.path = particles
        }
    }
}
