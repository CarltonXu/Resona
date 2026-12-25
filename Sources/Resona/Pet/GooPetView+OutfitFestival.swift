// GooPetView+OutfitFestival.swift — festival outfit drawing.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    /// Festival outfits, each its own construction at the
    /// Tako outfits' fidelity bar (2026-12-24 cut):标志物,
    /// material shading, its own motion and entrance
    /// particles. Kept: Spring Festival, Lantern, Valentine,
    /// Children, Dragon Boat, Mid-Autumn, Halloween, Birthday.
    /// Deleted as not drawable this finely (or duplicative /
    /// solemn / weak-motif): flower crown, Qingming willow,
    /// labour cap, Qixi star crown, National Day cap,
    /// Thanksgiving feather — menu/settings/L10n/calendar
    /// cleaned with them.
    func drawFestivalOutfit(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, tilt: Double,
        elapsed: Double) {
        let c = center, r = radius
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0)
        let sway = sin(clock * 2.4) * (isSleeping ? 0.4 : 1.4)
        func heartPath(_ p: PetPoint, _ s: Double) -> CGPath {
            let path = CGMutablePath()
            path.move(to: pt(p + PetPoint(x: 0, y: -s)))
            path.addCurve(
                to: pt(p + PetPoint(x: -s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.2)),
                control2: pt(p + PetPoint(x: -s * 1.1, y: s * 0.7)))
            path.addCurve(
                to: pt(p + PetPoint(x: 0, y: s * 0.55)),
                control1: pt(p + PetPoint(x: -s * 0.55, y: s * 1.05)),
                control2: pt(p + PetPoint(x: -s * 0.2, y: s * 0.75)))
            path.addCurve(
                to: pt(p + PetPoint(x: s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: s * 0.2, y: s * 0.75)),
                control2: pt(p + PetPoint(x: s * 0.55, y: s * 1.05)))
            path.addCurve(
                to: pt(p + PetPoint(x: 0, y: -s)),
                control1: pt(p + PetPoint(x: s * 1.1, y: s * 0.7)),
                control2: pt(p + PetPoint(x: s * 0.4, y: -s * 0.2)))
            path.closeSubpath()
            return path
        }
        func starPath(_ p: PetPoint, _ rad: Double,
                      _ rot: Double = 0) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<10 {
                let a = Double.pi / 2 + rot
                    + Double(i) * Double.pi / 5
                let rr = i % 2 == 0 ? rad : rad * 0.45
                let q = PetPoint(x: p.x + cos(a) * rr,
                                 y: p.y + sin(a) * rr)
                if i == 0 { path.move(to: pt(q)) }
                else { path.addLine(to: pt(q)) }
            }
            path.closeSubpath()
            return path
        }
        func capDome(_ fill: CGColor, _ hw: Double,
                     _ height: Double) {
            let cap = CGMutablePath()
            cap.move(to: pt(PetPoint(x: baseX - hw,
                                     y: domeY - r * 0.10)))
            cap.addQuadCurve(
                to: pt(PetPoint(x: baseX + hw,
                                y: domeY - r * 0.10)),
                control: pt(PetPoint(
                    x: baseX + sin(tilt) * r * 0.4,
                    y: domeY + height * pop)))
            cap.addQuadCurve(
                to: pt(PetPoint(x: baseX - hw,
                                y: domeY - r * 0.10)),
                control: pt(PetPoint(x: baseX,
                                     y: domeY + r * 0.16)))
            cap.closeSubpath()
            hood.fillColor = fill
            hood.path = cap
        }
        func confetti(colors: [CGColor], count: Int = 16) {
            guard elapsed < 1.2 else { return }
            let paths = (0..<2).map { _ in CGMutablePath() }
            for i in 0..<count {
                let seed = Double(i) * 47.3
                let u = petClamp(elapsed / 1.1, 0, 1)
                let x = c.x + sin(seed) * r * 1.5
                    + sin(clock * 6 + seed) * 3
                let y = domeY + r * 1.35 - u * r * 2.6
                    + cos(seed * 2) * r * 0.3
                let s = 2.6
                let a = clock * 5 + seed
                let p = PetPoint(x: x, y: y)
                paths[i % 2].move(
                    to: pt(p + PetPoint(x: cos(a) * s,
                                        y: sin(a) * s)))
                paths[i % 2].addLine(
                    to: pt(p + PetPoint(x: -sin(a) * s * 0.5,
                                        y: cos(a) * s * 0.5)))
                paths[i % 2].addLine(
                    to: pt(p + PetPoint(x: -cos(a) * s,
                                        y: -sin(a) * s)))
                paths[i % 2].addLine(
                    to: pt(p + PetPoint(x: sin(a) * s * 0.5,
                                        y: -cos(a) * s * 0.5)))
                paths[i % 2].closeSubpath()
            }
            // Two spare front layers, never the light layers:
            // birthday flames / pinwheel blades own those.
            for (i, layer) in [particleLayer, tongueLayer]
                .enumerated() where i < colors.count {
                layer.fillColor = colors[i]
                layer.opacity = Float(1 - petClamp(
                    (elapsed - 0.8) / 0.4, 0, 1))
                layer.path = paths[i]
            }
        }
        switch outfit {
        case .springFestival:
            // Tang hat: red dome, gold trim, two flapping side
            // wings, gold fu medallion, knot collar, a string
            // of firecrackers with entrance sparks, plum dots.
            let red = outfitColor(0.82, 0.10, 0.12)
            let gold = outfitColor(0.98, 0.78, 0.25)
            capDome(red, r * 0.86 * squeeze, r * 0.95 * squashY)
            let trim = CGMutablePath()
            trim.addPath(ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.17))
            hatBrim.fillColor = gold
            hatBrim.path = trim
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.2 + (side > 0 ? 0.6 : 0))
                    * (isSleeping ? 0.02 : 0.10)
                let root = PetPoint(
                    x: baseX + side * r * 0.80 * squeeze,
                    y: domeY + r * 0.28 * squashY)
                let tipW = root + PetPoint(
                    x: side * r * 0.52 * squeeze,
                    y: r * (0.30 + flap) * pop)
                wings.move(to: pt(root))
                wings.addQuadCurve(
                    to: pt(tipW),
                    control: pt(root + PetPoint(
                        x: side * r * 0.30, y: r * 0.34)))
                wings.addQuadCurve(
                    to: pt(root + PetPoint(x: 0, y: -r * 0.30)),
                    control: pt(tipW + PetPoint(
                        x: -side * r * 0.10, y: -r * 0.34)))
                wings.closeSubpath()
            }
            earL.fillColor = red
            earL.strokeColor = gold
            earL.lineWidth = 1.4
            earL.path = wings
            // Fu medallion: gold disc, red glyph.
            let med = PetPoint(x: baseX + sin(tilt) * r * 0.25,
                               y: domeY + r * 0.52 * squashY)
            bell.fillColor = gold
            bell.shadowColor = gold
            bell.shadowRadius = 4
            bell.shadowOpacity = 0.6
            bell.path = ellipse(med, r * 0.30 * pop, r * 0.30 * pop)
            outfitText.string = "福"
            outfitText.font = NSFont.boldSystemFont(
                ofSize: r * 0.42).fontName as CFString
            outfitText.fontSize = r * 0.42
            outfitText.foregroundColor = red
            outfitText.contentsScale = window?.backingScaleFactor ?? 2
            outfitText.frame = CGRect(
                x: med.x - r * 0.30, y: med.y - r * 0.30,
                width: r * 0.60, height: r * 0.60)
            outfitText.isHidden = pop < 0.3
            // Knot collar + plum blossom dots.
            scarf.fillColor = red
            scarf.path = ellipse(
                PetPoint(x: baseX, y: c.y - r * 0.74 * squashY),
                r * 0.80 * squeeze, r * 0.16)
            let plum = CGMutablePath()
            for (dx, dy) in [(-0.55, 0.30), (0.58, 0.22),
                             (-0.30, 0.62), (0.34, 0.66)]
                as [(Double, Double)] {
                let p = PetPoint(x: baseX + dx * r * squeeze,
                                 y: domeY + dy * r * squashY)
                for k in 0..<5 {
                    let a = Double(k) / 5 * 2 * .pi
                    plum.addPath(ellipse(
                        p + PetPoint(x: cos(a) * 2.6,
                                     y: sin(a) * 2.6), 2.2, 2.2))
                }
            }
            detailA.fillColor = outfitColor(0.99, 0.72, 0.80, 0.95)
            detailA.path = plum
            // Firecracker string hanging at one side.
            let crackers = CGMutablePath()
            let caps = CGMutablePath()
            let stringX = baseX + r * 1.02 * squeeze + sway
            for i in 0..<5 {
                let y = domeY + r * 0.30 - Double(i) * r * 0.30
                crackers.addRect(CGRect(
                    x: stringX - r * 0.10, y: y - r * 0.13,
                    width: r * 0.20, height: r * 0.26))
                caps.addRect(CGRect(
                    x: stringX - r * 0.10, y: y + r * 0.09,
                    width: r * 0.20, height: r * 0.045))
            }
            detailB.fillColor = outfitColor(0.88, 0.14, 0.12)
            detailB.path = crackers
            detailC.fillColor = gold
            detailC.path = caps
            confetti(colors: [red, gold,
                              outfitColor(0.99, 0.72, 0.80),
                              outfitColor(0.30, 0.80, 0.45)])
        case .lantern:
            // Two ribbed lanterns swinging at the sides, a
            // small glowing one on top, tassels, warm halo.
            let red = outfitColor(0.85, 0.16, 0.14)
            let gold = outfitColor(1, 0.82, 0.35)
            capDome(outfitColor(0.55, 0.08, 0.16),
                    r * 0.82 * squeeze, r * 0.80 * squashY)
            hatBrim.fillColor = gold
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.84 * squeeze, r * 0.15)
            for (side, layer, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let swingA = sin(clock * 2.1
                                 + (side > 0 ? 1.2 : 0))
                    * (isSleeping ? 0.03 : 0.14)
                let anchor = PetPoint(
                    x: baseX + side * r * 0.78 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                let lp = anchor + PetPoint(
                    x: sin(swingA) * r * 0.55 + side * r * 0.22,
                    y: -cos(swingA) * r * 0.55)
                let lw = r * 0.34 * pop, lh = r * 0.42 * pop
                let body = CGMutablePath()
                body.move(to: pt(anchor))
                body.addLine(to: pt(lp + PetPoint(x: 0, y: lh)))
                body.addPath(ellipse(lp, lw, lh))
                layer.fillColor = red
                layer.strokeColor = outfitColor(0.45, 0.05, 0.05)
                layer.lineWidth = 1
                layer.shadowColor = outfitColor(1, 0.55, 0.25)
                layer.shadowRadius = 3.5
                layer.shadowOpacity = isSleeping ? 0.25 : 0.45
                layer.path = body
                let ribs = CGMutablePath()
                for k in -2...2 {
                    let f = Double(k) / 2
                    ribs.move(to: pt(lp + PetPoint(
                        x: f * lw * 0.25, y: lh * 0.95)))
                    ribs.addQuadCurve(
                        to: pt(lp + PetPoint(
                            x: f * lw * 0.25, y: -lh * 0.95)),
                        control: pt(lp + PetPoint(
                            x: f * lw * 1.05, y: 0)))
                }
                // Gold caps + tassel strands.
                ribs.addRect(CGRect(x: lp.x - lw * 0.42,
                                    y: lp.y + lh * 0.92,
                                    width: lw * 0.84,
                                    height: r * 0.09))
                ribs.addRect(CGRect(x: lp.x - lw * 0.42,
                                    y: lp.y - lh * 0.92 - r * 0.09,
                                    width: lw * 0.84,
                                    height: r * 0.09))
                for k in -2...2 {
                    ribs.move(to: pt(PetPoint(
                        x: lp.x + Double(k) * 2.2,
                        y: lp.y - lh - r * 0.09)))
                    ribs.addLine(to: pt(PetPoint(
                        x: lp.x + Double(k) * 3.0 + sway,
                        y: lp.y - lh - r * 0.42)))
                }
                inner.strokeColor = gold
                inner.fillColor = gold
                inner.lineWidth = 1.2
                inner.path = ribs
            }
            // Top lantern, glowing.
            let top = PetPoint(x: baseX + sin(tilt) * r * 0.3,
                               y: domeY + r * 0.86 * squashY)
            bell.fillColor = outfitColor(1, 0.62, 0.22)
            bell.shadowColor = outfitColor(1, 0.62, 0.22)
            bell.shadowRadius = 4
            bell.shadowOpacity = isSleeping ? 0.3
                : Float(0.45 + 0.15 * sin(clock * 4))
            bell.path = ellipse(top, r * 0.30 * pop, r * 0.36 * pop)
            detailA.strokeColor = gold
            detailA.lineWidth = 1.3
            let topRibs = CGMutablePath()
            for k in -1...1 {
                topRibs.move(to: pt(top + PetPoint(
                    x: Double(k) * r * 0.08, y: r * 0.34 * pop)))
                topRibs.addQuadCurve(
                    to: pt(top + PetPoint(
                        x: Double(k) * r * 0.08,
                        y: -r * 0.34 * pop)),
                    control: pt(top + PetPoint(
                        x: Double(k) * r * 0.30 * pop, y: 0)))
            }
            detailA.path = topRibs
        case .valentine:
            // Pink hood, one big glossy heart on the dome,
            // bow at the neck, little hearts floating up.
            let pink = outfitColor(0.96, 0.45, 0.62)
            let deep = outfitColor(0.85, 0.12, 0.30)
            capDome(pink, r * 0.86 * squeeze, r * 0.88 * squashY)
            hatBrim.fillColor = outfitColor(1, 0.85, 0.90)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.16)
            let heartAt = PetPoint(
                x: baseX + sin(tilt) * r * 0.3,
                y: domeY + r * 0.72 * squashY
                    + sin(clock * 2.6) * (isSleeping ? 0.5 : 2))
            bell.fillColor = deep
            bell.shadowColor = deep
            bell.shadowRadius = 5
            bell.shadowOpacity = 0.55
            bell.path = heartPath(heartAt, r * 0.46 * pop)
            detailA.fillColor = outfitColor(1, 1, 1, 0.75)
            detailA.path = ellipse(
                heartAt + PetPoint(x: -r * 0.13, y: r * 0.16),
                r * 0.09, r * 0.13)
            // Bow at the neck.
            let bow = CGMutablePath()
            let bowAt = PetPoint(x: baseX,
                                 y: c.y - r * 0.72 * squashY)
            for side in [-1.0, 1.0] {
                bow.move(to: pt(bowAt))
                bow.addQuadCurve(
                    to: pt(bowAt + PetPoint(
                        x: side * r * 0.52 * squeeze,
                        y: r * 0.20)),
                    control: pt(bowAt + PetPoint(
                        x: side * r * 0.30, y: r * 0.30)))
                bow.addQuadCurve(
                    to: pt(bowAt + PetPoint(
                        x: side * r * 0.52 * squeeze,
                        y: -r * 0.20)),
                    control: pt(bowAt + PetPoint(
                        x: side * r * 0.34, y: -r * 0.26)))
                bow.closeSubpath()
            }
            bow.addPath(ellipse(bowAt, r * 0.13, r * 0.13))
            scarf.fillColor = deep
            scarf.path = bow
            // Floating hearts.
            if !isSleeping {
                let hearts = CGMutablePath()
                for i in 0..<5 {
                    let u = (clock * 0.28 + Double(i) / 5)
                        .truncatingRemainder(dividingBy: 1)
                    let p = PetPoint(
                        x: c.x + sin(Double(i) * 2.4 + u * 4)
                            * r * 1.15,
                        y: c.y + r * (0.2 + u * 1.7))
                    hearts.addPath(heartPath(
                        p, r * 0.13 * (1 - u * 0.4)))
                }
                particleLayer.fillColor = outfitColor(
                    0.98, 0.45, 0.62, 0.75)
                particleLayer.path = hearts
            }
            confetti(colors: [pink, deep,
                              outfitColor(1, 0.85, 0.90),
                              outfitColor(1, 1, 1)], count: 12)
        case .children:
            // Rainbow-striped cap, a spinning pinwheel on a
            // stick, star confetti on entrance.
            capDome(outfitColor(0.30, 0.70, 0.95),
                    r * 0.86 * squeeze, r * 0.88 * squashY)
            let stripes = CGMutablePath()
            for (i, col) in [outfitColor(0.95, 0.35, 0.35),
                             outfitColor(1, 0.80, 0.25),
                             outfitColor(0.35, 0.85, 0.55)]
                .enumerated() {
                let band = CGMutablePath()
                band.addArc(
                    center: pt(PetPoint(x: baseX,
                                        y: domeY - r * 0.10)),
                    radius: r * (0.62 - Double(i) * 0.17) * squeeze,
                    startAngle: .pi * 0.08, endAngle: .pi * 0.92,
                    clockwise: false)
                let layer = [detailA, detailB, detailC][i]
                layer.strokeColor = col
                layer.lineWidth = r * 0.13
                layer.lineCap = .round
                layer.path = band
                _ = stripes
            }
            hatBrim.fillColor = outfitColor(1, 0.80, 0.25)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.15)
            // Pinwheel: stick from the cap side, four blades.
            let hub = PetPoint(
                x: baseX + r * 0.98 * squeeze,
                y: domeY + r * 0.72 * squashY)
            let stick = CGMutablePath()
            stick.move(to: pt(PetPoint(
                x: baseX + r * 0.62 * squeeze,
                y: domeY + r * 0.05)))
            stick.addLine(to: pt(hub))
            earL.strokeColor = outfitColor(0.55, 0.36, 0.20)
            earL.lineWidth = 2.4
            earL.lineCap = .round
            earL.path = stick
            let bladeColors = [outfitColor(0.95, 0.35, 0.35),
                               outfitColor(1, 0.80, 0.25),
                               outfitColor(0.35, 0.85, 0.55),
                               outfitColor(0.40, 0.65, 1)]
            let spin = isSleeping ? clock * 0.6 : clock * 5.5
            for i in 0..<4 {
                let a = spin + Double(i) * .pi / 2
                let tipB = hub + PetPoint(x: cos(a), y: sin(a))
                    * (r * 0.52 * pop)
                let blade = CGMutablePath()
                blade.move(to: pt(hub))
                blade.addQuadCurve(
                    to: pt(tipB),
                    control: pt(hub + PetPoint(
                        x: cos(a + 0.55), y: sin(a + 0.55))
                        * (r * 0.34 * pop)))
                blade.addQuadCurve(
                    to: pt(hub),
                    control: pt(hub + PetPoint(
                        x: cos(a - 0.35), y: sin(a - 0.35))
                        * (r * 0.20 * pop)))
                blade.closeSubpath()
                let layer = lightLayers[i]
                layer.fillColor = bladeColors[i]
                layer.opacity = 1
                layer.path = blade
            }
            bell.fillColor = outfitColor(1, 1, 1)
            bell.strokeColor = outfitColor(0.85, 0.12, 0.30)
            bell.lineWidth = 1.4
            bell.path = ellipse(hub, r * 0.10, r * 0.10)
            // Star confetti (entrance only; pinwheel owns the
            // light layers afterwards).
            if elapsed < 1.2 {
                let stars = CGMutablePath()
                for i in 0..<10 {
                    let seed = Double(i) * 39.1
                    let u = petClamp(elapsed / 1.1, 0, 1)
                    stars.addPath(starPath(
                        PetPoint(x: c.x + sin(seed) * r * 1.4,
                                 y: domeY + r * 1.3
                                     - u * r * 2.4),
                        r * 0.11, clock * 3 + seed))
                }
                particleLayer.fillColor = outfitColor(
                    1, 0.80, 0.25, 0.95)
                particleLayer.path = stars
            }
        case .dragonBoat:
            // Zongzi hat: leaf-green pyramid with veins, rice
            // peeking at the base, red string wrap and knot,
            // blue wave scallops at the neck.
            let leaf = outfitColor(0.20, 0.62, 0.32)
            let leafDark = outfitColor(0.12, 0.42, 0.20)
            let apex = PetPoint(
                x: baseX + sin(tilt) * r * 0.35,
                y: domeY + r * 1.05 * squashY * pop)
            let baseL = PetPoint(x: baseX - r * 0.88 * squeeze,
                                 y: domeY - r * 0.08)
            let baseR = PetPoint(x: baseX + r * 0.88 * squeeze,
                                 y: domeY - r * 0.08)
            let tri = CGMutablePath()
            tri.move(to: pt(baseL))
            tri.addQuadCurve(to: pt(apex),
                             control: pt(PetPoint(
                                 x: baseX - r * 0.55 * squeeze,
                                 y: domeY + r * 0.55 * squashY)))
            tri.addQuadCurve(to: pt(baseR),
                             control: pt(PetPoint(
                                 x: baseX + r * 0.55 * squeeze,
                                 y: domeY + r * 0.55 * squashY)))
            tri.addQuadCurve(to: pt(baseL),
                             control: pt(PetPoint(
                                 x: baseX, y: domeY + r * 0.14)))
            tri.closeSubpath()
            hood.fillColor = leaf
            hood.strokeColor = leafDark
            hood.lineWidth = 1.2
            hood.path = tri
            // Leaf veins from apex to base + centre fold shade.
            let veins = CGMutablePath()
            for f in [-0.7, -0.35, 0.0, 0.35, 0.7] {
                veins.move(to: pt(apex))
                veins.addQuadCurve(
                    to: pt(PetPoint(
                        x: baseX + f * r * 1.15 * squeeze,
                        y: domeY - r * 0.02)),
                    control: pt(PetPoint(
                        x: baseX + f * r * 0.75 * squeeze,
                        y: domeY + r * 0.50 * squashY)))
            }
            detailA.strokeColor = leafDark.copy(alpha: 0.65)
            detailA.lineWidth = 1.3
            detailA.path = veins
            let fold = CGMutablePath()
            fold.move(to: pt(apex))
            fold.addLine(to: pt(PetPoint(
                x: baseX + r * 0.88 * squeeze, y: domeY - r * 0.08)))
            fold.addLine(to: pt(PetPoint(x: baseX,
                                         y: domeY - r * 0.08)))
            fold.closeSubpath()
            detailB.fillColor = leafDark.copy(alpha: 0.30)
            detailB.path = fold
            // Rice peeking under the leaf + red string.
            hatBrim.fillColor = outfitColor(1, 0.98, 0.92)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.06),
                r * 0.90 * squeeze, r * 0.17)
            let string = CGMutablePath()
            for at in [0.30, 0.52] {
                let y = domeY + r * at * squashY
                let half = r * (0.88 - at * 0.75) * squeeze
                string.move(to: pt(PetPoint(x: baseX - half, y: y)))
                string.addQuadCurve(
                    to: pt(PetPoint(x: baseX + half, y: y)),
                    control: pt(PetPoint(x: baseX,
                                         y: y - r * 0.10)))
            }
            detailC.strokeColor = outfitColor(0.88, 0.14, 0.12)
            detailC.lineWidth = 2.2
            detailC.lineCap = .round
            detailC.path = string
            bell.fillColor = outfitColor(0.88, 0.14, 0.12)
            bell.path = ellipse(
                PetPoint(x: baseX, y: domeY + r * 0.40 * squashY),
                r * 0.11, r * 0.11)
            // Wave scallops at the neck.
            let waves = CGMutablePath()
            for i in 0..<7 {
                let f = Double(i) / 6 - 0.5
                waves.addPath(ellipse(
                    PetPoint(x: baseX + f * r * 1.55 * squeeze,
                             y: c.y - r * 0.76 * squashY
                                 + sin(clock * 3 + Double(i)) * 1.2),
                    r * 0.17, r * 0.11))
            }
            scarf.fillColor = outfitColor(0.25, 0.60, 0.92, 0.92)
            scarf.path = waves
        case .midAutumn:
            // Jade-rabbit ears (long, pink inner, gentle flop),
            // glowing moon with craters, osmanthus clusters,
            // twinkling stars, navy cap.
            capDome(outfitColor(0.25, 0.32, 0.72),
                    r * 0.84 * squeeze, r * 0.78 * squashY)
            hatBrim.fillColor = outfitColor(0.55, 0.65, 0.98)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.86 * squeeze, r * 0.15)
            for (side, ear, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let flop = sin(clock * 1.8
                               + (side > 0 ? 0.9 : 0))
                    * (isSleeping ? 0.10 : 0.05)
                    + (isSleeping ? 0.35 : 0)
                let root = PetPoint(
                    x: baseX + side * r * 0.40 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                let tipE = root + PetPoint(
                    x: side * r * (0.22 + flop) * squeeze,
                    y: r * 0.95 * pop)
                let earPath = CGMutablePath()
                earPath.move(to: pt(root + PetPoint(
                    x: -side * r * 0.16, y: 0)))
                earPath.addQuadCurve(
                    to: pt(tipE),
                    control: pt(root + PetPoint(
                        x: -side * r * 0.22, y: r * 0.55 * pop)))
                earPath.addQuadCurve(
                    to: pt(root + PetPoint(x: side * r * 0.16, y: 0)),
                    control: pt(root + PetPoint(
                        x: side * r * 0.30, y: r * 0.55 * pop)))
                earPath.closeSubpath()
                ear.fillColor = outfitColor(1, 0.98, 0.96)
                ear.strokeColor = outfitColor(0.80, 0.78, 0.88)
                ear.lineWidth = 1
                ear.path = earPath
                let innerPath = CGMutablePath()
                let iRoot = root + PetPoint(x: 0, y: r * 0.10)
                let iTip = tipE + PetPoint(x: 0, y: -r * 0.16)
                innerPath.move(to: pt(iRoot + PetPoint(
                    x: -side * r * 0.08, y: 0)))
                innerPath.addQuadCurve(
                    to: pt(iTip),
                    control: pt(iRoot + PetPoint(
                        x: -side * r * 0.11, y: r * 0.42 * pop)))
                innerPath.addQuadCurve(
                    to: pt(iRoot + PetPoint(x: side * r * 0.08, y: 0)),
                    control: pt(iRoot + PetPoint(
                        x: side * r * 0.15, y: r * 0.42 * pop)))
                innerPath.closeSubpath()
                inner.fillColor = outfitColor(0.99, 0.76, 0.82)
                inner.path = innerPath
            }
            // Moon at the side, glowing, craters.
            let moon = PetPoint(
                x: baseX + r * 1.02 * squeeze,
                y: domeY + r * 0.78 * squashY)
            bell.fillColor = outfitColor(1, 0.88, 0.55)
            bell.shadowColor = outfitColor(1, 0.85, 0.45)
            bell.shadowRadius = 4
            bell.shadowOpacity = isSleeping ? 0.35 : 0.55
            bell.path = ellipse(moon, r * 0.34 * pop, r * 0.34 * pop)
            let craters = CGMutablePath()
            for (dx, dy, cr) in [(-0.12, 0.10, 0.09),
                                 (0.14, -0.06, 0.07),
                                 (0.02, 0.20, 0.05)]
                as [(Double, Double, Double)] {
                craters.addPath(ellipse(
                    moon + PetPoint(x: dx * r, y: dy * r),
                    cr * r, cr * r))
            }
            detailA.fillColor = outfitColor(0.92, 0.74, 0.38, 0.8)
            detailA.path = craters
            // Osmanthus clusters on the cap.
            let flowers = CGMutablePath()
            for (dx, dy) in [(-0.58, 0.34), (0.52, 0.46),
                             (-0.18, 0.60)] as [(Double, Double)] {
                let p = PetPoint(x: baseX + dx * r * squeeze,
                                 y: domeY + dy * r * squashY)
                for k in 0..<6 {
                    let a = Double(k) / 6 * 2 * .pi
                    flowers.addPath(ellipse(
                        p + PetPoint(x: cos(a) * 3.2,
                                     y: sin(a) * 3.2), 2.4, 2.4))
                }
            }
            detailB.fillColor = outfitColor(1, 0.78, 0.30)
            detailB.path = flowers
            // Twinkling stars.
            let stars = CGMutablePath()
            for i in 0..<8 {
                let seed = Double(i) * 51.7
                let twinkle = 0.6 + 0.4 * sin(clock * 3 + seed)
                stars.addPath(starPath(
                    PetPoint(x: c.x + sin(seed) * r * 1.45,
                             y: domeY + r * (0.5
                                 + abs(cos(seed)) * 0.9)),
                    r * 0.09 * twinkle, seed))
            }
            particleLayer.fillColor = outfitColor(1, 0.92, 0.65, 0.9)
            particleLayer.path = stars
        case .halloween:
            // Pumpkin cap: ribbed orange dome, curled stem,
            // carved glowing face, bats fluttering round.
            let orange = outfitColor(0.95, 0.52, 0.12)
            capDome(orange, r * 0.92 * squeeze, r * 0.92 * squashY)
            let ribs = CGMutablePath()
            for k in -3...3 {
                let f = Double(k) / 3
                ribs.move(to: pt(PetPoint(
                    x: baseX + f * r * 0.30 * squeeze,
                    y: domeY + r * 0.78 * squashY)))
                ribs.addQuadCurve(
                    to: pt(PetPoint(
                        x: baseX + f * r * 0.88 * squeeze,
                        y: domeY - r * 0.06)),
                    control: pt(PetPoint(
                        x: baseX + f * r * 1.02 * squeeze,
                        y: domeY + r * 0.38 * squashY)))
            }
            detailA.strokeColor = outfitColor(0.72, 0.34, 0.05, 0.65)
            detailA.lineWidth = 1.6
            detailA.path = ribs
            // Curled stem.
            let stem = CGMutablePath()
            let stemBase = PetPoint(
                x: baseX + sin(tilt) * r * 0.3,
                y: domeY + r * 0.80 * squashY)
            stem.move(to: pt(stemBase + PetPoint(x: -r * 0.09, y: 0)))
            stem.addQuadCurve(
                to: pt(stemBase + PetPoint(x: r * 0.16,
                                           y: r * 0.34 * pop)),
                control: pt(stemBase + PetPoint(x: -r * 0.04,
                                                y: r * 0.26)))
            stem.addQuadCurve(
                to: pt(stemBase + PetPoint(x: r * 0.30,
                                           y: r * 0.22 * pop)),
                control: pt(stemBase + PetPoint(x: r * 0.34,
                                                y: r * 0.42)))
            stem.addQuadCurve(
                to: pt(stemBase + PetPoint(x: r * 0.10, y: 0)),
                control: pt(stemBase + PetPoint(x: r * 0.16,
                                                y: r * 0.12)))
            stem.closeSubpath()
            bell.fillColor = outfitColor(0.30, 0.55, 0.25)
            bell.path = stem
            // Carved face, glowing from inside.
            let glow = CGMutablePath()
            for side in [-1.0, 1.0] {
                let eye = PetPoint(
                    x: baseX + side * r * 0.34 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                glow.move(to: pt(eye + PetPoint(x: 0, y: r * 0.14)))
                glow.addLine(to: pt(eye + PetPoint(
                    x: -side * r * 0.15, y: -r * 0.10)))
                glow.addLine(to: pt(eye + PetPoint(
                    x: side * r * 0.15, y: -r * 0.10)))
                glow.closeSubpath()
            }
            let grinY = domeY + r * 0.10 * squashY
            glow.move(to: pt(PetPoint(
                x: baseX - r * 0.52 * squeeze, y: grinY)))
            for i in 0...6 {
                let f = Double(i) / 6
                let x = baseX + (f - 0.5) * r * 1.04 * squeeze
                let y = grinY - sin(f * .pi) * r * 0.16
                    + (i % 2 == 0 ? 0 : r * 0.09)
                glow.addLine(to: pt(PetPoint(x: x, y: y)))
            }
            for i in stride(from: 6, through: 0, by: -1) {
                let f = Double(i) / 6
                let x = baseX + (f - 0.5) * r * 1.04 * squeeze
                let y = grinY - sin(f * .pi) * r * 0.16
                    - r * 0.10 + (i % 2 == 0 ? r * 0.05 : 0)
                glow.addLine(to: pt(PetPoint(x: x, y: y)))
            }
            glow.closeSubpath()
            detailB.fillColor = outfitColor(1, 0.82, 0.30)
            detailB.shadowColor = outfitColor(1, 0.70, 0.20)
            detailB.shadowRadius = 6
            detailB.shadowOpacity = isSleeping ? 0.35
                : Float(0.75 + 0.25 * sin(clock * 6))
            detailB.path = glow
            hatBrim.fillColor = outfitColor(0.72, 0.34, 0.05)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.06),
                r * 0.94 * squeeze, r * 0.14)
            // Bats fluttering round the dome.
            if !isSleeping {
                let bats = CGMutablePath()
                for i in 0..<3 {
                    let a = clock * (0.9 + Double(i) * 0.23)
                        + Double(i) * 2.2
                    let p = PetPoint(
                        x: c.x + cos(a) * r * 1.45,
                        y: domeY + r * 0.75 + sin(a * 2.3) * r * 0.28)
                    let flap = sin(clock * 14 + Double(i) * 2)
                        * r * 0.10
                    let s = r * 0.20
                    bats.move(to: pt(p))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: -s, y: flap)),
                        control: pt(p + PetPoint(
                            x: -s * 0.5, y: s * 0.55 + flap)))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: -s * 0.35, y: -s * 0.3)),
                        control: pt(p + PetPoint(
                            x: -s * 0.7, y: -s * 0.1)))
                    bats.addLine(to: pt(p + PetPoint(
                        x: 0, y: -s * 0.45)))
                    bats.addLine(to: pt(p + PetPoint(
                        x: s * 0.35, y: -s * 0.3)))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: s, y: flap)),
                        control: pt(p + PetPoint(
                            x: s * 0.7, y: -s * 0.1)))
                    bats.addQuadCurve(
                        to: pt(p),
                        control: pt(p + PetPoint(
                            x: s * 0.5, y: s * 0.55 + flap)))
                    bats.closeSubpath()
                }
                particleLayer.fillColor = outfitColor(
                    0.16, 0.12, 0.28, 0.92)
                particleLayer.path = bats
            }
        case .birthday:
            // Cake hat: two tiers with icing drips and
            // sprinkles, three striped candles with flickering
            // flames, confetti on entrance.
            let cakeBase = PetPoint(x: baseX, y: domeY - r * 0.02)
            let tier1 = CGMutablePath()
            tier1.addRect(CGRect(
                x: cakeBase.x - r * 0.78 * squeeze,
                y: cakeBase.y,
                width: r * 1.56 * squeeze,
                height: r * 0.42 * pop))
            hood.fillColor = outfitColor(0.98, 0.72, 0.82)
            hood.path = tier1
            let icing = CGMutablePath()
            icing.addRect(CGRect(
                x: cakeBase.x - r * 0.80 * squeeze,
                y: cakeBase.y + r * 0.34 * pop,
                width: r * 1.60 * squeeze,
                height: r * 0.12 * pop))
            for i in 0..<8 {
                let f = Double(i) / 7 - 0.5
                icing.addPath(ellipse(
                    PetPoint(x: cakeBase.x
                                 + f * r * 1.5 * squeeze,
                             y: cakeBase.y + r * 0.34 * pop),
                    r * 0.09, r * (0.10 + Double(i % 3) * 0.035)))
            }
            hatBrim.fillColor = outfitColor(1, 0.96, 0.90)
            hatBrim.path = icing
            let tier2 = CGMutablePath()
            tier2.addRect(CGRect(
                x: cakeBase.x - r * 0.54 * squeeze,
                y: cakeBase.y + r * 0.46 * pop,
                width: r * 1.08 * squeeze,
                height: r * 0.36 * pop))
            detailA.fillColor = outfitColor(0.72, 0.85, 0.98)
            detailA.path = tier2
            let icing2 = CGMutablePath()
            icing2.addRect(CGRect(
                x: cakeBase.x - r * 0.56 * squeeze,
                y: cakeBase.y + r * 0.74 * pop,
                width: r * 1.12 * squeeze,
                height: r * 0.11 * pop))
            for i in 0..<6 {
                let f = Double(i) / 5 - 0.5
                icing2.addPath(ellipse(
                    PetPoint(x: cakeBase.x
                                 + f * r * 1.02 * squeeze,
                             y: cakeBase.y + r * 0.74 * pop),
                    r * 0.08, r * 0.10))
            }
            detailB.fillColor = outfitColor(1, 0.96, 0.90)
            detailB.path = icing2
            // Sprinkles.
            let sprinkles = CGMutablePath()
            for i in 0..<18 {
                let seed = Double(i) * 29.7
                let x = cakeBase.x + sin(seed) * r * 0.68 * squeeze
                let y = cakeBase.y + r * (0.10
                    + abs(cos(seed * 1.7)) * 0.24) * pop
                sprinkles.move(to: pt(PetPoint(x: x, y: y)))
                sprinkles.addLine(to: pt(PetPoint(
                    x: x + cos(seed) * 3.4, y: y + sin(seed) * 3.4)))
            }
            detailC.strokeColor = outfitColor(0.85, 0.12, 0.30)
            detailC.lineWidth = 2
            detailC.lineCap = .round
            detailC.path = sprinkles
            // Candles + flames.
            let candleColors = [outfitColor(0.95, 0.35, 0.45),
                                outfitColor(0.40, 0.80, 1),
                                outfitColor(0.45, 0.90, 0.55)]
            for i in 0..<3 {
                let x = cakeBase.x + Double(i - 1) * r * 0.34
                    * squeeze
                let topY = cakeBase.y + r * (0.85 + 0.34) * pop
                let candle = CGMutablePath()
                candle.addRect(CGRect(
                    x: x - r * 0.055, y: cakeBase.y + r * 0.85 * pop,
                    width: r * 0.11, height: r * 0.34 * pop))
                let layer = [earL, earR, bell][i]
                layer.fillColor = candleColors[i]
                layer.path = candle
                let flicker = isSleeping ? 0.55
                    : 1 + sin(clock * 11 + Double(i) * 2.3) * 0.16
                let flame = CGMutablePath()
                flame.move(to: pt(PetPoint(x: x,
                                           y: topY + r * 0.30
                                               * flicker)))
                flame.addQuadCurve(
                    to: pt(PetPoint(x: x - r * 0.085,
                                    y: topY + r * 0.05)),
                    control: pt(PetPoint(x: x - r * 0.10,
                                         y: topY + r * 0.20)))
                flame.addQuadCurve(
                    to: pt(PetPoint(x: x + r * 0.085,
                                    y: topY + r * 0.05)),
                    control: pt(PetPoint(x: x,
                                         y: topY - r * 0.03)))
                flame.addQuadCurve(
                    to: pt(PetPoint(x: x,
                                    y: topY + r * 0.30 * flicker)),
                    control: pt(PetPoint(x: x + r * 0.10,
                                         y: topY + r * 0.20)))
                flame.closeSubpath()
                let flameLayer = lightLayers[i]
                flameLayer.fillColor = outfitColor(1, 0.72, 0.22)
                flameLayer.shadowColor = outfitColor(1, 0.62, 0.15)
                flameLayer.shadowRadius = 6
                flameLayer.shadowOpacity = isSleeping ? 0.4 : 0.9
                flameLayer.opacity = 1
                flameLayer.path = flame
            }
            confetti(colors: [outfitColor(0.95, 0.35, 0.45),
                              outfitColor(1, 0.80, 0.25),
                              outfitColor(0.40, 0.80, 1),
                              outfitColor(0.45, 0.90, 0.55)],
                     count: 18)
        default:
            break
        }
    }
}
