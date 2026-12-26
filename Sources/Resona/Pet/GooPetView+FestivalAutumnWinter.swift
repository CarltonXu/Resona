// GooPetView+FestivalAutumnWinter.swift — autumn/winter festival outfit drawing.
// Redesigned without duplicate moons/pumpkins or blocky rectangles.

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    func drawAutumnWinterFestivalOutfit(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, tilt: Double,
        elapsed: Double, pop: Double
    ) {
        let c = center, r = radius
        switch outfit {
        case .midAutumn:
            // Deep indigo cap + single pair of jade-rabbit ears + ONE glowing moon + osmanthus + stars.
            drawFestivalCapDome(
                outfitColor(0.24, 0.30, 0.68), baseX: baseX, domeY: domeY,
                tilt: tilt, hw: r * 0.86 * squeeze,
                height: r * 0.78 * squashY, pop: pop)
            hatBrim.fillColor = outfitColor(0.55, 0.65, 0.98)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.14)

            for (side, ear, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let flop = sin(clock * 1.8 + (side > 0 ? 0.9 : 0))
                    * (isSleeping ? 0.08 : 0.05) + (isSleeping ? 0.32 : 0)
                let root = PetPoint(
                    x: baseX + side * r * 0.38 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                let tipE = root + PetPoint(
                    x: side * r * (0.20 + flop) * squeeze,
                    y: r * 0.90 * pop)
                let earPath = CGMutablePath()
                earPath.move(to: pt(root + PetPoint(x: -side * r * 0.15, y: 0)))
                earPath.addQuadCurve(
                    to: pt(tipE),
                    control: pt(root + PetPoint(
                        x: -side * r * 0.20, y: r * 0.52 * pop)))
                earPath.addQuadCurve(
                    to: pt(root + PetPoint(x: side * r * 0.15, y: 0)),
                    control: pt(root + PetPoint(
                        x: side * r * 0.28, y: r * 0.52 * pop)))
                earPath.closeSubpath()
                ear.fillColor = outfitColor(1, 0.98, 0.96)
                ear.strokeColor = outfitColor(0.80, 0.78, 0.88)
                ear.lineWidth = 1
                ear.path = earPath

                let innerPath = CGMutablePath()
                let iRoot = root + PetPoint(x: 0, y: r * 0.10)
                let iTip = tipE + PetPoint(x: 0, y: -r * 0.15)
                innerPath.move(to: pt(iRoot + PetPoint(x: -side * r * 0.075, y: 0)))
                innerPath.addQuadCurve(
                    to: pt(iTip),
                    control: pt(iRoot + PetPoint(
                        x: -side * r * 0.10, y: r * 0.38 * pop)))
                innerPath.addQuadCurve(
                    to: pt(iRoot + PetPoint(x: side * r * 0.075, y: 0)),
                    control: pt(iRoot + PetPoint(
                        x: side * r * 0.14, y: r * 0.38 * pop)))
                innerPath.closeSubpath()
                inner.fillColor = outfitColor(0.99, 0.76, 0.82)
                inner.path = innerPath
            }

            // Single luminous full moon on upper right, with soft lunar craters.
            let moon = PetPoint(
                x: baseX + r * 0.98 * squeeze,
                y: domeY + r * 0.76 * squashY)
            bell.fillColor = outfitColor(1, 0.89, 0.56)
            bell.shadowColor = outfitColor(1, 0.85, 0.45)
            bell.shadowRadius = 6
            bell.shadowOpacity = isSleeping ? 0.35 : 0.65
            bell.path = ellipse(moon, r * 0.33 * pop, r * 0.33 * pop)
            let craters = CGMutablePath()
            for (dx, dy, cr) in [(-0.11, 0.09, 0.08), (0.12, -0.06, 0.06)]
                as [(Double, Double, Double)] {
                craters.addPath(ellipse(
                    moon + PetPoint(x: dx * r, y: dy * r), cr * r, cr * r))
            }
            detailA.fillColor = outfitColor(0.92, 0.74, 0.38, 0.65)
            detailA.path = craters

            // Tiny golden osmanthus blossoms on the brim.
            let flowers = CGMutablePath()
            for (dx, dy) in [(-0.52, 0.30), (0.48, 0.40)] as [(Double, Double)] {
                let p = PetPoint(x: baseX + dx * r * squeeze,
                                 y: domeY + dy * r * squashY)
                for k in 0..<5 {
                    let a = Double(k) / 5 * 2 * .pi
                    flowers.addPath(ellipse(
                        p + PetPoint(x: cos(a) * 2.4, y: sin(a) * 2.4),
                        1.8, 1.8))
                }
            }
            detailB.fillColor = outfitColor(1, 0.78, 0.30)
            detailB.path = flowers

            let stars = CGMutablePath()
            for i in 0..<5 {
                let seed = Double(i) * 57.3
                let twinkle = 0.65 + 0.35 * sin(clock * 2.6 + seed)
                stars.addPath(festivalStarPath(
                    PetPoint(x: c.x + sin(seed) * r * 1.15,
                             y: domeY + r * (0.45 + abs(cos(seed)) * 0.75)),
                    r * 0.08 * twinkle, seed))
            }
            particleLayer.fillColor = outfitColor(1, 0.92, 0.65, 0.85)
            particleLayer.path = stars

        case .nationalDay:
            // Festive crimson beret with single crisp golden 5-pointed star emblem.
            let red = outfitColor(0.87, 0.12, 0.12)
            let gold = outfitColor(1, 0.86, 0.28)
            drawFestivalCapDome(
                red, baseX: baseX, domeY: domeY, tilt: tilt,
                hw: r * 0.86 * squeeze, height: r * 0.82 * squashY, pop: pop)
            hatBrim.fillColor = outfitColor(0.72, 0.08, 0.08)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.14)
            bell.fillColor = gold
            bell.shadowColor = gold
            bell.shadowRadius = 4
            bell.shadowOpacity = 0.5
            bell.path = festivalStarPath(
                PetPoint(x: baseX + sin(tilt) * r * 0.22,
                         y: domeY + r * 0.44 * squashY),
                r * 0.22 * pop)

        case .halloween:
            // Floppy deep-violet velvet witch hat with golden buckle band + tiny bats
            // (paired cleanly with bat wings behind in Props; no duplicate pumpkins).
            let purple = outfitColor(0.24, 0.14, 0.42)
            let purpleEdge = outfitColor(0.14, 0.07, 0.26)
            let orange = outfitColor(0.95, 0.50, 0.12)
            let gold = outfitColor(1, 0.80, 0.26)

            // Wide curved witch brim.
            hatBrim.fillColor = purple
            hatBrim.strokeColor = purpleEdge
            hatBrim.lineWidth = 1.2
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 1.15 * squeeze * pop, r * 0.22)

            // Curved witch cone drooping playfully toward top-right.
            let tip = PetPoint(
                x: baseX + r * 0.58 * squeeze + sin(tilt) * r * 0.25,
                y: domeY + r * 1.20 * squashY * pop)
            let cone = smoothClosedPoints([
                PetPoint(x: baseX - r * 0.72 * squeeze, y: domeY),
                PetPoint(x: baseX - r * 0.22 * squeeze,
                         y: domeY + r * 0.85 * squashY * pop),
                tip,
                PetPoint(x: baseX + r * 0.28 * squeeze,
                         y: domeY + r * 0.65 * squashY * pop),
                PetPoint(x: baseX + r * 0.72 * squeeze, y: domeY),
            ])
            hatCone.fillColor = purple
            hatCone.strokeColor = purpleEdge
            hatCone.lineWidth = 1.2
            hatCone.lineJoin = .round
            hatCone.path = cone

            // Orange ribbon band + rounded golden buckle.
            detailA.fillColor = orange
            detailA.path = CGPath(
                roundedRect: CGRect(
                    x: baseX - r * 0.64 * squeeze,
                    y: domeY + r * 0.03,
                    width: r * 1.28 * squeeze, height: r * 0.18),
                cornerWidth: r * 0.08, cornerHeight: r * 0.08, transform: nil)
            bell.fillColor = nil
            bell.strokeColor = gold
            bell.lineWidth = 2.0
            bell.path = CGPath(
                roundedRect: CGRect(
                    x: baseX - r * 0.14, y: domeY + r * 0.01,
                    width: r * 0.28, height: r * 0.22),
                cornerWidth: r * 0.06, cornerHeight: r * 0.06, transform: nil)

            if !isSleeping {
                let bats = CGMutablePath()
                for i in 0..<2 {
                    let a = clock * (0.9 + Double(i) * 0.3) + Double(i) * 2.8
                    let p = PetPoint(
                        x: c.x + cos(a) * r * 1.25,
                        y: domeY + r * 0.75 + sin(a * 2.1) * r * 0.22)
                    let flap = sin(clock * 14 + Double(i) * 2) * r * 0.08
                    let s = r * 0.16
                    bats.move(to: pt(p))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: -s, y: flap)),
                        control: pt(p + PetPoint(x: -s * 0.5, y: s * 0.5 + flap)))
                    bats.addQuadCurve(
                        to: pt(p),
                        control: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.15)))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: s, y: flap)),
                        control: pt(p + PetPoint(x: s * 0.5, y: s * 0.5 + flap)))
                    bats.addQuadCurve(
                        to: pt(p),
                        control: pt(p + PetPoint(x: s * 0.4, y: -s * 0.15)))
                    bats.closeSubpath()
                }
                particleLayer.fillColor = outfitColor(0.18, 0.12, 0.30, 0.90)
                particleLayer.path = bats
            }

        case .thanksgiving:
            // Warm autumn amber knit beret + golden wheat stalks & curved maple brooch on brim.
            let amber = outfitColor(0.84, 0.44, 0.16)
            let cream = outfitColor(0.98, 0.90, 0.74)
            drawFestivalCapDome(
                amber, baseX: baseX, domeY: domeY, tilt: tilt,
                hw: r * 0.88 * squeeze, height: r * 0.82 * squashY, pop: pop)
            hatBrim.fillColor = cream
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.90 * squeeze, r * 0.15)
            // Golden wheat sprig tucked onto right side of beret.
            let origin = PetPoint(x: baseX + r * 0.58 * squeeze,
                                  y: domeY + r * 0.06)
            let wheat = CGMutablePath()
            let grains = CGMutablePath()
            for (angle, len) in [(0.55, 0.58), (0.88, 0.48), (0.25, 0.45)] {
                let tipW = origin + PetPoint(
                    x: cos(angle) * r * len * pop,
                    y: sin(angle) * r * len * pop)
                wheat.move(to: pt(origin))
                wheat.addQuadCurve(
                    to: pt(tipW),
                    control: pt(origin + PetPoint(
                        x: cos(angle + 0.18) * r * len * 0.5,
                        y: sin(angle + 0.18) * r * len * 0.5)))
                grains.addPath(ellipse(tipW, r * 0.065, r * 0.10))
            }
            detailA.strokeColor = outfitColor(0.95, 0.76, 0.28)
            detailA.lineWidth = 1.6
            detailA.lineCap = .round
            detailA.path = wheat
            detailB.fillColor = outfitColor(0.98, 0.82, 0.34)
            detailB.path = grains
            // Small red-orange maple leaf clasp at sprig root.
            bell.fillColor = outfitColor(0.86, 0.24, 0.14)
            bell.path = ellipse(origin, r * 0.14 * pop, r * 0.10 * pop)

        case .birthday:
            // Rounded pastel cone party hat with soft scalloped cream trim + single lit candle!
            let pink = outfitColor(0.98, 0.56, 0.74)
            let blue = outfitColor(0.45, 0.82, 1.0)
            let gold = outfitColor(1, 0.82, 0.28)
            let apex = PetPoint(
                x: baseX + sin(tilt) * r * 0.32,
                y: domeY + r * 1.15 * squashY * pop)
            let hat = smoothClosedPoints([
                PetPoint(x: baseX - r * 0.76 * squeeze, y: domeY - r * 0.04),
                PetPoint(x: baseX - r * 0.42 * squeeze,
                         y: domeY + r * 0.55 * squashY * pop),
                apex,
                PetPoint(x: baseX + r * 0.42 * squeeze,
                         y: domeY + r * 0.55 * squashY * pop),
                PetPoint(x: baseX + r * 0.76 * squeeze, y: domeY - r * 0.04),
                PetPoint(x: baseX, y: domeY + r * 0.10),
            ])
            hatCone.fillColor = pink
            hatCone.strokeColor = outfitColor(0.86, 0.34, 0.54)
            hatCone.lineWidth = 1.1
            hatCone.path = hat

            // Playful pastel stripes curving smoothly across the party cone.
            let stripes = CGMutablePath()
            for f in [0.30, 0.55] {
                let y = domeY + r * f * squashY * pop
                let w = r * (0.72 - f * 0.60) * squeeze
                stripes.move(to: pt(PetPoint(x: baseX - w, y: y)))
                stripes.addQuadCurve(
                    to: pt(PetPoint(x: baseX + w, y: y + r * 0.10)),
                    control: pt(PetPoint(x: baseX, y: y - r * 0.04)))
            }
            detailA.strokeColor = blue
            detailA.lineWidth = r * 0.09
            detailA.lineCap = .round
            detailA.path = stripes

            // Scalloped cream puffs round brim.
            let trim = CGMutablePath()
            for i in 0..<7 {
                let f = Double(i) / 6 - 0.5
                trim.addPath(ellipse(
                    PetPoint(x: baseX + f * r * 1.44 * squeeze,
                             y: domeY - r * 0.02 + abs(f) * r * -0.08),
                    r * 0.13, r * 0.10))
            }
            hatBrim.fillColor = outfitColor(1, 0.96, 0.90)
            hatBrim.path = trim

            // Single glowing birthday candle atop the party cone.
            let cRect = CGRect(
                x: apex.x - r * 0.06, y: apex.y - r * 0.04,
                width: r * 0.12, height: r * 0.28 * pop)
            bell.fillColor = outfitColor(0.45, 0.85, 1)
            bell.path = CGPath(roundedRect: cRect, cornerWidth: r * 0.04,
                               cornerHeight: r * 0.04, transform: nil)
            let flameTopY = apex.y + r * 0.24 * pop
            let flicker = isSleeping ? 0.55 : 1 + sin(clock * 11) * 0.14
            let flame = CGMutablePath()
            flame.move(to: pt(PetPoint(x: apex.x,
                                       y: flameTopY + r * 0.24 * flicker)))
            flame.addQuadCurve(
                to: pt(PetPoint(x: apex.x - r * 0.075,
                                y: flameTopY + r * 0.04)),
                control: pt(PetPoint(x: apex.x - r * 0.09,
                                     y: flameTopY + r * 0.15)))
            flame.addQuadCurve(
                to: pt(PetPoint(x: apex.x + r * 0.075,
                                y: flameTopY + r * 0.04)),
                control: pt(PetPoint(x: apex.x, y: flameTopY - r * 0.02)))
            flame.addQuadCurve(
                to: pt(PetPoint(x: apex.x,
                                y: flameTopY + r * 0.24 * flicker)),
                control: pt(PetPoint(x: apex.x + r * 0.09,
                                     y: flameTopY + r * 0.15)))
            flame.closeSubpath()
            lightLayers[0].fillColor = outfitColor(1, 0.74, 0.22)
            lightLayers[0].shadowColor = outfitColor(1, 0.62, 0.15)
            lightLayers[0].shadowRadius = 6
            lightLayers[0].shadowOpacity = isSleeping ? 0.4 : 0.9
            lightLayers[0].path = flame

            drawFestivalConfetti(
                domeY: domeY, elapsed: elapsed,
                colors: [pink, gold, blue], count: 14)

        default:
            break
        }
    }
}
