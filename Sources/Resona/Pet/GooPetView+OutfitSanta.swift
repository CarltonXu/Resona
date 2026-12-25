// GooPetView+OutfitSanta.swift — Santa outfit drawing.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    /// Santa after Tako's Christmas.swift: velvet hat on a
    /// bent spine (sheen outside the bend, shade + creases
    /// inside), fur-puff brim/pom, gold bell swinging under
    /// the pom, knitted scarf with knot and two lagging
    /// fringed tails, fairy lights on a wire twinkling (or
    /// chasing while it works), snow settling while asleep.
    func drawSanta(baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let red = outfitColor(0.84, 0.12, 0.14)
        let redBright = outfitColor(0.93, 0.25, 0.27)
        let redDeep = outfitColor(0.55, 0.05, 0.09)
        let cream = outfitColor(1, 0.97, 0.91)
        let green = outfitColor(0.10, 0.47, 0.29)
        let gold = outfitColor(1, 0.77, 0.20)
        // Entrance: the hat drops on from above, then settles.
        let drop = (1 - PetOutfitEntrance.popIn(elapsed: elapsed,
                                                at: 0.05)) * r * 1.1
        let hatY = domeY + drop
        let swing = hatSwing + tilt * 0.6
        // Bent spine: up out of the brim, flopping to the left.
        // Bend flops the tip sideways/down; swing lags it
        // behind body motion (separate springs, Tako).
        let tip = PetPoint(
            x: baseX - r * (0.18 + 0.72 * santaBend) * squeeze
                + sin(swing) * r * 0.55,
            y: hatY + r * (1.28 - 0.42 * santaBend) * squashY)
        let spineBase = PetPoint(x: baseX + r * 0.08, y: hatY)
        func spine(_ t: Double) -> (p: PetPoint, w: Double) {
            let u = 1 - t
            let c1 = spineBase + PetPoint(x: 0, y: r * 0.72)
            let c2 = tip + PetPoint(x: r * 0.42, y: r * 0.10)
            let p = spineBase * (u * u * u) + c1 * (3 * u * u * t)
                + c2 * (3 * u * t * t) + tip * (t * t * t)
            return (p, r * (0.05 + 0.80 * pow(u, 1.15)) * squeeze)
        }
        func band(_ from: Double, _ to: Double,
                  _ inner: Double, _ outer: Double) -> CGPath {
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in 0...12 {
                let t = from + (to - from) * Double(i) / 12
                let (p, w) = spine(t)
                let (q, _) = spine(min(1, t + 0.02))
                let d = (q - p).unit
                let n = PetPoint(x: -d.y, y: d.x)
                left.append(pt(p + n * (w * inner)))
                right.append(pt(p + n * (w * outer)))
            }
            let path = CGMutablePath()
            path.addLines(between: left + right.reversed())
            path.closeSubpath()
            return path
        }
        hatCone.fillColor = red
        hatCone.strokeColor = redDeep
        hatCone.lineWidth = 1
        hatCone.lineJoin = .round
        hatCone.path = band(0, 1, -1, 1)
        detailA.fillColor = redBright.copy(alpha: 0.55)
        detailA.path = band(0.06, 0.62, 0.25, 0.72)
        detailB.fillColor = redDeep.copy(alpha: 0.45)
        let creases = CGMutablePath()
        creases.addPath(band(0.04, 0.96, -1.0, -0.45))
        creases.addPath(band(0.44, 0.68, -0.98, -0.55))
        detailB.path = creases
        // Fur brim: overlapping puffs, shaded underneath.
        let brim = CGMutablePath(), brimShade = CGMutablePath()
        for i in 0...8 {
            let f = Double(i) / 8 - 0.5
            let x = baseX + f * r * 1.72 * squeeze
            let y = hatY + r * (0.10 - abs(f) * 0.16)
            let pr = r * (i % 2 == 0 ? 0.20 : 0.17)
            brim.addPath(ellipse(PetPoint(x: x, y: y), pr, pr * 0.9))
            brimShade.addPath(ellipse(
                PetPoint(x: x, y: y - pr * 0.45), pr * 0.9, pr * 0.5))
        }
        hatBrim.fillColor = cream
        hatBrim.path = brim
        scarfStripe.fillColor = outfitColor(0.78, 0.80, 0.88, 0.65)
        scarfStripe.path = brimShade
        // Pompom puffs at the tip.
        let pom = CGMutablePath()
        pom.addPath(ellipse(tip, r * 0.17, r * 0.17))
        for k in 0..<7 {
            let a = Double(k) / 7 * 2 * .pi + 0.3
            pom.addPath(ellipse(
                tip + PetPoint(x: cos(a), y: sin(a)) * (r * 0.11),
                r * 0.11, r * 0.11))
        }
        hatPom.fillColor = cream
        hatPom.path = pom
        // Gold bell hanging under the pom, swinging on its own
        // spring (hatSwing), with slot, clapper dot and shine.
        let bellAt = tip + PetPoint(
            x: sin(bellSwing) * r * 0.34,
            y: -r * (0.30 - 0.05 * cos(bellSwing)))
        let bs = r * 0.24
        let bellPath = CGMutablePath()
        bellPath.move(to: pt(bellAt + PetPoint(x: 0, y: bs * 0.5)))
        bellPath.addCurve(
            to: pt(bellAt + PetPoint(x: bs * 0.55, y: -bs * 0.35)),
            control1: pt(bellAt + PetPoint(x: bs * 0.38, y: bs * 0.5)),
            control2: pt(bellAt + PetPoint(x: bs * 0.5, y: bs * 0.05)))
        bellPath.addQuadCurve(
            to: pt(bellAt + PetPoint(x: bs * 0.68, y: -bs * 0.62)),
            control: pt(bellAt + PetPoint(x: bs * 0.62, y: -bs * 0.55)))
        bellPath.addLine(to: pt(bellAt + PetPoint(x: -bs * 0.68,
                                                  y: -bs * 0.62)))
        bellPath.addQuadCurve(
            to: pt(bellAt + PetPoint(x: -bs * 0.55, y: -bs * 0.35)),
            control: pt(bellAt + PetPoint(x: -bs * 0.62, y: -bs * 0.55)))
        bellPath.addCurve(
            to: pt(bellAt + PetPoint(x: 0, y: bs * 0.5)),
            control1: pt(bellAt + PetPoint(x: -bs * 0.5, y: bs * 0.05)),
            control2: pt(bellAt + PetPoint(x: -bs * 0.38, y: bs * 0.5)))
        bellPath.closeSubpath()
        bell.fillColor = gold
        bell.strokeColor = outfitColor(0.58, 0.36, 0.04)
        bell.lineWidth = 0.8
        bell.path = bellPath
        let bellMark = CGMutablePath()
        bellMark.move(to: pt(bellAt + PetPoint(x: -bs * 0.4,
                                               y: -bs * 0.42)))
        bellMark.addLine(to: pt(bellAt + PetPoint(x: bs * 0.4,
                                                  y: -bs * 0.42)))
        bellMark.addPath(ellipse(
            bellAt + PetPoint(x: 0, y: -bs * 0.72),
            bs * 0.14, bs * 0.14))
        detailC.strokeColor = outfitColor(0.45, 0.26, 0.02)
        detailC.lineWidth = 1.4
        detailC.lineCap = .round
        detailC.fillColor = outfitColor(0.45, 0.26, 0.02)
        detailC.path = bellMark
        // Knitted scarf: band low on the head, knot to one
        // side, two tails lagging behind the swing, cream
        // stripes and fringe.
        let neckY = c.y - r * 0.72 * squashY
        let bandW = r * 0.86 * squeeze
        scarf.fillColor = green
        scarf.path = ellipse(PetPoint(x: baseX, y: neckY),
                             bandW, r * 0.20)
        let ribs = CGMutablePath()
        for i in 0...16 {
            let f = Double(i) / 16 - 0.5
            let x = baseX + f * bandW * 1.9
            ribs.move(to: pt(PetPoint(x: x, y: neckY + r * 0.13)))
            ribs.addLine(to: pt(PetPoint(x: x + 1,
                                         y: neckY - r * 0.13)))
        }
        earInnerL.strokeColor = outfitColor(0.03, 0.25, 0.13, 0.55)
        earInnerL.lineWidth = 1.2
        earInnerL.path = ribs
        let knot = PetPoint(x: baseX + bandW * 0.55, y: neckY)
        let lag = scarfSwing * r * 0.85
            - leanCurrent.x * r * 0.4 + sin(clock * 2.2) * 1.4
        let tails = CGMutablePath()
        let fringe = CGMutablePath()
        let stripes = CGMutablePath()
        for (dx, len, wid) in [(0.0, 0.78, 0.20), (0.30, 0.58, 0.17)]
            as [(Double, Double, Double)] {
            let root = knot + PetPoint(x: dx * r * squeeze,
                                       y: -r * 0.06)
            let tipT = root + PetPoint(x: lag + dx * r * 0.4,
                                       y: -len * r * squashY)
            let w = wid * r
            tails.move(to: pt(root + PetPoint(x: -w, y: 0)))
            tails.addQuadCurve(
                to: pt(tipT + PetPoint(x: -w * 0.9, y: 0)),
                control: pt(PetPoint(x: root.x - w + lag * 0.4,
                                     y: (root.y + tipT.y) / 2)))
            tails.addLine(to: pt(tipT + PetPoint(x: w * 0.9, y: 0)))
            tails.addQuadCurve(
                to: pt(root + PetPoint(x: w, y: 0)),
                control: pt(PetPoint(x: root.x + w + lag * 0.4,
                                     y: (root.y + tipT.y) / 2)))
            tails.closeSubpath()
            for at in [0.55, 0.75] {
                let y = root.y + (tipT.y - root.y) * at
                let x = root.x + (tipT.x - root.x) * at
                stripes.addRect(CGRect(x: x - w * 0.92, y: y,
                                       width: w * 1.84,
                                       height: r * 0.07))
            }
            for k in 0..<4 {
                let fx = tipT.x + (Double(k) - 1.5) * w * 0.5
                fringe.move(to: pt(PetPoint(x: fx, y: tipT.y)))
                fringe.addLine(to: pt(PetPoint(
                    x: fx + sin(clock * 3 + Double(k)) * 1.2,
                    y: tipT.y - r * 0.12)))
            }
        }
        scarfTail.fillColor = green
        scarfTail.path = tails
        apronMark.fillColor = cream
        apronMark.path = stripes
        apron.strokeColor = cream
        apron.lineWidth = 1.6
        apron.lineCap = .round
        apron.path = fringe
        // Rosy cold cheeks.
        let cheeks = CGMutablePath()
        for side in [-1.0, 1.0] {
            cheeks.addPath(ellipse(
                PetPoint(x: baseX + side * r * 0.64 * squeeze,
                         y: c.y - r * 0.14 * squashY),
                r * 0.17, r * 0.10))
        }
        earInnerR.fillColor = outfitColor(1, 0.45, 0.50, 0.55)
        earInnerR.shadowColor = outfitColor(1, 0.40, 0.48)
        earInnerR.shadowRadius = 3
        earInnerR.shadowOpacity = 0.8
        earInnerR.path = cheeks
        // Fairy lights on a wire: nestled in the brim, wound
        // round the scarf. Twinkle at rest, chase while
        // working (watching/recording), still when asleep.
        let bulbColors = [outfitColor(1, 0.30, 0.28),
                          outfitColor(1, 0.80, 0.24),
                          outfitColor(0.27, 0.88, 0.47),
                          outfitColor(0.38, 0.67, 1)]
        var bulbPoints: [PetPoint] = []
        for k in 0..<7 {
            let f = Double(k) / 6 - 0.5
            bulbPoints.append(PetPoint(
                x: baseX + f * r * 1.66 * squeeze,
                y: hatY + r * (0.16 - abs(f) * 0.18)))
        }
        for k in 0..<5 {
            let f = Double(k) / 4 - 0.5
            bulbPoints.append(PetPoint(
                x: baseX + f * bandW * 1.8,
                y: neckY + sin(f * .pi) * r * 0.06))
        }
        let wire = CGMutablePath()
        for (i, p) in bulbPoints.enumerated() {
            if i == 0 || i == 7 {
                wire.move(to: pt(p))
            } else {
                let prev = bulbPoints[i - 1]
                wire.addQuadCurve(
                    to: pt(p),
                    control: pt(PetPoint(
                        x: (prev.x + p.x) / 2,
                        y: min(prev.y, p.y) - r * 0.07)))
            }
        }
        earL.strokeColor = outfitColor(0.16, 0.50, 0.28, 0.9)
        earL.lineWidth = 1.1
        earL.path = wire
        let working = state.isWatching || state.isRecording
        let bulbPaths = (0..<4).map { _ in CGMutablePath() }
        for (i, p) in bulbPoints.enumerated() {
            bulbPaths[i % 4].addPath(ellipse(p, 2.6, 3.1))
            bulbPaths[i % 4].addPath(ellipse(
                p + PetPoint(x: -0.8, y: 1.0), 0.8, 0.8))
        }
        for (index, layer) in lightLayers.enumerated() {
            layer.fillColor = bulbColors[index]
            layer.shadowColor = bulbColors[index]
            layer.shadowRadius = 4
            layer.shadowOpacity = 0.95
            layer.path = bulbPaths[index]
            if isSleeping {
                layer.opacity = 0.35
            } else if working {
                let chase = sin(clock * 9 - Double(index) * 1.57)
                layer.opacity = Float(0.45 + 0.55 * max(0, chase))
            } else {
                layer.opacity = Float(0.65 + 0.35 * sin(
                    clock * 5 + Double(index) * 1.7))
            }
        }
        // Asleep: snow falls round it and settles on the hat;
        // the entrance throws a puff of stars and snow.
        let particles = CGMutablePath()
        if isSleeping {
            for i in 0..<22 {
                let seed = Double(i) * 37.7
                let x = c.x + sin(seed) * r * 1.5
                let fall = (clock * (9 + Double(i % 5) * 2)
                            + seed * 3)
                    .truncatingRemainder(dividingBy: r * 3.4)
                let y = domeY + r * 1.5 - fall
                particles.addPath(ellipse(
                    PetPoint(x: x + sin(clock + seed) * 3, y: y),
                    1.6, 1.6))
            }
            // Settled cap along brim and pom.
            for i in 0...7 {
                let f = Double(i) / 7 - 0.5
                particles.addPath(ellipse(
                    PetPoint(x: baseX + f * r * 1.6 * squeeze,
                             y: hatY + r * (0.26 - abs(f) * 0.14)),
                    r * 0.13, r * 0.07))
            }
            particles.addPath(ellipse(
                tip + PetPoint(x: 0, y: r * 0.18),
                r * 0.14, r * 0.08))
            particleLayer.fillColor = outfitColor(0.99, 1, 1, 0.95)
            particleLayer.path = particles
        } else if elapsed < 1.4 {
            // Star/snow puff from the pom as the hat lands.
            let u = petClamp((elapsed - 0.4) / 0.9, 0, 1)
            if u > 0 {
                for i in 0..<12 {
                    let a = Double(i) / 12 * 2 * .pi
                    let dist = u * r * (0.7 + Double(i % 3) * 0.25)
                    let p = tip + PetPoint(
                        x: cos(a) * dist,
                        y: sin(a) * dist - u * u * r * 0.4)
                    let s = r * 0.09 * (1 - u * 0.6)
                    particles.move(to: pt(p + PetPoint(x: 0, y: s)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: s * 0.3, y: s * 0.3)))
                    particles.addLine(to: pt(p + PetPoint(x: s, y: 0)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: s * 0.3, y: -s * 0.3)))
                    particles.addLine(to: pt(p + PetPoint(x: 0, y: -s)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: -s * 0.3, y: -s * 0.3)))
                    particles.addLine(to: pt(p + PetPoint(x: -s, y: 0)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: -s * 0.3, y: s * 0.3)))
                    particles.closeSubpath()
                }
                particleLayer.fillColor = outfitColor(
                    1, 0.92, 0.60, 0.95 * (1 - u))
                particleLayer.path = particles
            }
        }
    }
}
