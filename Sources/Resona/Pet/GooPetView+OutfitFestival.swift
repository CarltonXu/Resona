// GooPetView+OutfitFestival.swift — spring/summer festival outfit drawing.
// Redesigned with clean focal silhouettes, smooth organic curves (zero addRect),
// and zero overlap with the face or adaptive headphone indicator.

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    func drawFestivalOutfit(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, tilt: Double,
        elapsed: Double
    ) {
        let c = center, r = radius
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0)
        switch outfit {
        case .springFestival:
            // Refined red-gold Tang crown hat, curved fluttering ear-wings,
            // plum blossom trim, warm glowing "福" medallion, soft entrance confetti.
            let red = outfitColor(0.84, 0.12, 0.14)
            let gold = outfitColor(0.98, 0.78, 0.25)
            drawFestivalCapDome(
                red, baseX: baseX, domeY: domeY, tilt: tilt,
                hw: r * 0.88 * squeeze, height: r * 0.90 * squashY, pop: pop)
            hatBrim.fillColor = gold
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.90 * squeeze, r * 0.15)
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.0 + (side > 0 ? 0.6 : 0))
                    * (isSleeping ? 0.02 : 0.08)
                let root = PetPoint(
                    x: baseX + side * r * 0.80 * squeeze,
                    y: domeY + r * 0.26 * squashY)
                let tipW = root + PetPoint(
                    x: side * r * 0.44 * squeeze,
                    y: r * (0.24 + flap) * pop)
                wings.move(to: pt(root))
                wings.addQuadCurve(
                    to: pt(tipW),
                    control: pt(root + PetPoint(
                        x: side * r * 0.24, y: r * 0.28)))
                wings.addQuadCurve(
                    to: pt(root + PetPoint(x: 0, y: -r * 0.24)),
                    control: pt(tipW + PetPoint(
                        x: -side * r * 0.08, y: -r * 0.28)))
                wings.closeSubpath()
            }
            earL.fillColor = red
            earL.strokeColor = gold
            earL.lineWidth = 1.4
            earL.lineJoin = .round
            earL.path = wings

            let med = PetPoint(
                x: baseX + sin(tilt) * r * 0.22,
                y: domeY + r * 0.48 * squashY)
            bell.fillColor = gold
            bell.shadowColor = gold
            bell.shadowRadius = 4
            bell.shadowOpacity = 0.55
            bell.path = ellipse(med, r * 0.28 * pop, r * 0.28 * pop)
            outfitText.string = "福"
            outfitText.font = NSFont.boldSystemFont(
                ofSize: r * 0.38).fontName as CFString
            outfitText.fontSize = r * 0.38
            outfitText.foregroundColor = red
            outfitText.contentsScale = window?.backingScaleFactor ?? 2
            outfitText.frame = CGRect(
                x: med.x - r * 0.28, y: med.y - r * 0.28,
                width: r * 0.56, height: r * 0.56)
            outfitText.isHidden = pop < 0.35

            let plum = CGMutablePath()
            for (dx, dy) in [(-0.54, 0.30), (0.56, 0.26)] as [(Double, Double)] {
                let p = PetPoint(
                    x: baseX + dx * r * squeeze,
                    y: domeY + dy * r * squashY)
                for k in 0..<5 {
                    let a = Double(k) / 5 * 2 * .pi
                    plum.addPath(ellipse(
                        p + PetPoint(x: cos(a) * 2.2, y: sin(a) * 2.2),
                        1.8, 1.8))
                }
            }
            detailA.fillColor = outfitColor(1, 0.80, 0.86, 0.92)
            detailA.path = plum
            drawFestivalConfetti(
                domeY: domeY, elapsed: elapsed,
                colors: [red, gold, outfitColor(1, 0.80, 0.86)], count: 12)

        case .valentine:
            // Soft rosy glow + gentle floating hearts (wings & hugged heart live in Props).
            let cheeks = CGMutablePath()
            for side in [-1.0, 1.0] {
                cheeks.addPath(ellipse(
                    PetPoint(x: baseX + side * r * 0.58 * squeeze,
                             y: c.y - r * 0.14 * squashY),
                    r * 0.15, r * 0.085))
            }
            detailC.fillColor = outfitColor(1, 0.52, 0.68, 0.50)
            detailC.shadowColor = outfitColor(1, 0.45, 0.62)
            detailC.shadowRadius = 3
            detailC.shadowOpacity = 0.7
            detailC.path = cheeks

            if !isSleeping {
                let hearts = CGMutablePath()
                for i in 0..<3 {
                    let u = (clock * 0.26 + Double(i) / 3)
                        .truncatingRemainder(dividingBy: 1)
                    let p = PetPoint(
                        x: c.x + sin(Double(i) * 2.5 + u * 3.5) * r * 1.05,
                        y: c.y + r * (0.4 + u * 1.5))
                    hearts.addPath(festivalHeartPath(
                        p, r * 0.11 * (1 - u * 0.35)))
                }
                particleLayer.fillColor = outfitColor(0.98, 0.48, 0.64, 0.72)
                particleLayer.path = hearts
            }

        case .labour:
            // Smooth rounded bright yellow hard hat with crest ridge + silver badge.
            let yellow = outfitColor(0.99, 0.78, 0.16)
            let warmGold = outfitColor(0.86, 0.58, 0.05)
            drawFestivalCapDome(
                yellow, baseX: baseX, domeY: domeY, tilt: tilt,
                hw: r * 0.90 * squeeze, height: r * 0.92 * squashY, pop: pop)
            // Front brim curving slightly forward.
            let brim = CGMutablePath()
            brim.addPath(ellipse(
                PetPoint(x: baseX + r * 0.04, y: domeY - r * 0.03),
                r * 0.98 * squeeze, r * 0.15))
            hatBrim.fillColor = warmGold
            hatBrim.path = brim
            // Smooth crest rib along center of safety helmet.
            let crest = CGMutablePath()
            crest.addPath(ellipse(
                PetPoint(x: baseX + sin(tilt) * r * 0.16,
                         y: domeY + r * 0.44 * squashY * pop),
                r * 0.14 * squeeze, r * 0.36 * squashY * pop))
            detailA.fillColor = outfitColor(1, 0.90, 0.48, 0.85)
            detailA.path = crest
            // Rounded front reflective crest emblem.
            let badgeRect = CGRect(
                x: baseX - r * 0.14, y: domeY + r * 0.20 * squashY,
                width: r * 0.28, height: r * 0.16)
            bell.fillColor = outfitColor(0.92, 0.96, 1)
            bell.strokeColor = outfitColor(0.35, 0.60, 0.90)
            bell.lineWidth = 1.2
            bell.path = CGPath(roundedRect: badgeRect, cornerWidth: r * 0.06,
                               cornerHeight: r * 0.06, transform: nil)

        case .children:
            // Pastel-blue beret with smooth rainbow arcs + compact spinning pinwheel inside bounds.
            drawFestivalCapDome(
                outfitColor(0.32, 0.72, 0.96),
                baseX: baseX, domeY: domeY, tilt: tilt,
                hw: r * 0.86 * squeeze, height: r * 0.88 * squashY, pop: pop)
            let stripeColors = [
                outfitColor(0.96, 0.38, 0.40),
                outfitColor(1, 0.82, 0.28),
                outfitColor(0.36, 0.86, 0.56),
            ]
            for (i, col) in stripeColors.enumerated() {
                let band = CGMutablePath()
                band.addArc(
                    center: pt(PetPoint(x: baseX, y: domeY - r * 0.08)),
                    radius: r * (0.58 - Double(i) * 0.15) * squeeze,
                    startAngle: .pi * 0.14, endAngle: .pi * 0.86,
                    clockwise: false)
                let layer = [detailA, detailB, detailC][i]
                layer.strokeColor = col
                layer.lineWidth = r * 0.10
                layer.lineCap = .round
                layer.path = band
            }
            hatBrim.fillColor = outfitColor(1, 0.82, 0.28)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.14)

            // Compact 4-blade pinwheel centered nicely within sprite bounds.
            let hub = PetPoint(
                x: baseX + r * 0.80 * squeeze,
                y: domeY + r * 0.82 * squashY)
            let stick = CGMutablePath()
            stick.move(to: pt(PetPoint(
                x: baseX + r * 0.54 * squeeze,
                y: domeY + r * 0.12)))
            stick.addLine(to: pt(hub))
            earL.strokeColor = outfitColor(0.55, 0.36, 0.20)
            earL.lineWidth = 2.2
            earL.lineCap = .round
            earL.path = stick

            let bladeColors = [
                outfitColor(0.96, 0.38, 0.40),
                outfitColor(1, 0.82, 0.28),
                outfitColor(0.36, 0.86, 0.56),
                outfitColor(0.42, 0.68, 1),
            ]
            let spin = isSleeping ? clock * 0.5 : clock * 5.2
            for i in 0..<4 {
                let a = spin + Double(i) * .pi / 2
                let tipB = hub + PetPoint(x: cos(a), y: sin(a))
                    * (r * 0.40 * pop)
                let blade = CGMutablePath()
                blade.move(to: pt(hub))
                blade.addQuadCurve(
                    to: pt(tipB),
                    control: pt(hub + PetPoint(
                        x: cos(a + 0.55), y: sin(a + 0.55))
                        * (r * 0.27 * pop)))
                blade.addQuadCurve(
                    to: pt(hub),
                    control: pt(hub + PetPoint(
                        x: cos(a - 0.35), y: sin(a - 0.35))
                        * (r * 0.16 * pop)))
                blade.closeSubpath()
                let layer = lightLayers[i]
                layer.fillColor = bladeColors[i]
                layer.opacity = 1
                layer.path = blade
            }
            bell.fillColor = outfitColor(1, 1, 1)
            bell.strokeColor = outfitColor(0.85, 0.16, 0.32)
            bell.lineWidth = 1.4
            bell.path = ellipse(hub, r * 0.09, r * 0.09)
            drawFestivalConfetti(
                domeY: domeY, elapsed: elapsed,
                colors: [outfitColor(1, 0.82, 0.28), outfitColor(0.96, 0.38, 0.40)],
                count: 10)

        case .dragonBoat:
            // Plump rounded bamboo-leaf zongzi hat + red fortune knot + rice edge.
            let leaf = outfitColor(0.22, 0.64, 0.34)
            let leafDark = outfitColor(0.12, 0.42, 0.20)
            let apex = PetPoint(
                x: baseX + sin(tilt) * r * 0.30,
                y: domeY + r * 0.96 * squashY * pop)
            let baseL = PetPoint(x: baseX - r * 0.88 * squeeze,
                                 y: domeY - r * 0.06)
            let baseR = PetPoint(x: baseX + r * 0.88 * squeeze,
                                 y: domeY - r * 0.06)
            let leafCap = smoothClosedPoints([
                baseL,
                PetPoint(x: baseX - r * 0.60 * squeeze,
                         y: domeY + r * 0.48 * squashY * pop),
                apex,
                PetPoint(x: baseX + r * 0.60 * squeeze,
                         y: domeY + r * 0.48 * squashY * pop),
                baseR,
                PetPoint(x: baseX, y: domeY + r * 0.08),
            ])
            hood.fillColor = leaf
            hood.strokeColor = leafDark
            hood.lineWidth = 1.2
            hood.lineJoin = .round
            hood.path = leafCap

            let veins = CGMutablePath()
            for f in [-0.45, 0.0, 0.45] {
                veins.move(to: pt(apex + PetPoint(x: 0, y: -r * 0.08)))
                veins.addQuadCurve(
                    to: pt(PetPoint(
                        x: baseX + f * r * 1.10 * squeeze,
                        y: domeY + r * 0.02)),
                    control: pt(PetPoint(
                        x: baseX + f * r * 0.72 * squeeze,
                        y: domeY + r * 0.46 * squashY)))
            }
            detailA.strokeColor = leafDark.copy(alpha: 0.55)
            detailA.lineWidth = 1.2
            detailA.lineCap = .round
            detailA.path = veins

            hatBrim.fillColor = outfitColor(1, 0.98, 0.92)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.04),
                r * 0.88 * squeeze, r * 0.14)

            let string = CGMutablePath()
            for at in [0.28, 0.48] {
                let y = domeY + r * at * squashY
                let half = r * (0.82 - at * 0.68) * squeeze
                string.move(to: pt(PetPoint(x: baseX - half, y: y)))
                string.addQuadCurve(
                    to: pt(PetPoint(x: baseX + half, y: y)),
                    control: pt(PetPoint(x: baseX, y: y - r * 0.08)))
            }
            detailC.strokeColor = outfitColor(0.88, 0.16, 0.14)
            detailC.lineWidth = 2.0
            detailC.lineCap = .round
            detailC.path = string
            bell.fillColor = outfitColor(0.88, 0.16, 0.14)
            bell.path = ellipse(
                PetPoint(x: baseX, y: domeY + r * 0.36 * squashY),
                r * 0.10, r * 0.10)

        case .midAutumn, .nationalDay, .halloween, .thanksgiving, .birthday:
            drawAutumnWinterFestivalOutfit(
                outfit, baseX: baseX, domeY: domeY,
                squeeze: squeeze, squashY: squashY,
                tilt: tilt, elapsed: elapsed, pop: pop)

        case .lantern, .womensDay, .qixi:
            // Intentional clean head — signature silhouette accents live in drawFestivalProps.
            break

        default:
            break
        }
    }

    func festivalHeartPath(_ p: PetPoint, _ s: Double) -> CGPath {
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

    func festivalStarPath(_ p: PetPoint, _ rad: Double,
                          _ rot: Double = 0) -> CGPath {
        let path = CGMutablePath()
        for i in 0..<10 {
            let a = Double.pi / 2 + rot + Double(i) * Double.pi / 5
            let rr = i % 2 == 0 ? rad : rad * 0.42
            let q = PetPoint(x: p.x + cos(a) * rr, y: p.y + sin(a) * rr)
            if i == 0 { path.move(to: pt(q)) }
            else { path.addLine(to: pt(q)) }
        }
        path.closeSubpath()
        return path
    }

    func drawFestivalCapDome(_ fill: CGColor, baseX: Double, domeY: Double,
                             tilt: Double, hw: Double, height: Double, pop: Double) {
        let r = radius
        let cap = CGMutablePath()
        cap.move(to: pt(PetPoint(x: baseX - hw, y: domeY - r * 0.10)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX + hw, y: domeY - r * 0.10)),
            control: pt(PetPoint(x: baseX + sin(tilt) * r * 0.4,
                                 y: domeY + height * pop)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX - hw, y: domeY - r * 0.10)),
            control: pt(PetPoint(x: baseX, y: domeY + r * 0.16)))
        cap.closeSubpath()
        hood.fillColor = fill
        hood.path = cap
    }

    func drawFestivalConfetti(domeY: Double, elapsed: Double,
                              colors: [CGColor], count: Int = 12) {
        let c = center, r = radius
        guard elapsed < 1.2, !colors.isEmpty else { return }
        let paths = (0..<min(2, colors.count)).map { _ in CGMutablePath() }
        for i in 0..<count {
            let seed = Double(i) * 47.3
            let u = petClamp(elapsed / 1.1, 0, 1)
            let x = c.x + sin(seed) * r * 1.25 + sin(clock * 5 + seed) * 2.5
            let y = domeY + r * 1.2 - u * r * 2.2 + cos(seed * 2) * r * 0.25
            let p = PetPoint(x: x, y: y)
            let rad = 2.0 * (1 - u * 0.35)
            paths[i % paths.count].addPath(ellipse(p, rad, rad))
        }
        let fade = Float(1 - petClamp((elapsed - 0.8) / 0.4, 0, 1))
        for (i, layer) in [particleLayer, splashLayer].enumerated() where i < paths.count {
            layer.fillColor = colors[i]
            layer.opacity = fade
            layer.path = paths[i]
        }
    }
}
