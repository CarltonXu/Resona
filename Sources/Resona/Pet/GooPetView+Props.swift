// GooPetView+Props.swift — festival props and character-grab drawing.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    /// Silhouette-changing festival props (2026-12-24 deep
    /// redesign, Carlton: "not all hats"). Back layer:
    /// lion mane, cupid/bat wings, cape, cloud, balloons,
    /// fireworks, magpie bridge. Front layer: held lantern,
    /// hugged heart/moon, bouquet, wrench, paddle+boat,
    /// flag, cornucopia, cake. Each has idle motion and an
    /// entrance beat; particles ride particleLayer only
    /// when the base outfit is not already using it.
    func drawFestivalProps(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, elapsed: Double) {
        let c = center, r = radius
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0.05)
        guard pop > 0.02, !mood.isPuddle else { return }
        let sway = isSleeping ? 0.15 : 1.0
        func heart(_ p: PetPoint, _ s: Double) -> CGPath {
            let path = CGMutablePath()
            path.move(to: pt(p + PetPoint(x: 0, y: -s)))
            path.addCurve(to: pt(p + PetPoint(x: -s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.2)),
                control2: pt(p + PetPoint(x: -s * 1.1, y: s * 0.7)))
            path.addCurve(to: pt(p + PetPoint(x: 0, y: s * 0.55)),
                control1: pt(p + PetPoint(x: -s * 0.55, y: s * 1.05)),
                control2: pt(p + PetPoint(x: -s * 0.2, y: s * 0.75)))
            path.addCurve(to: pt(p + PetPoint(x: s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: s * 0.2, y: s * 0.75)),
                control2: pt(p + PetPoint(x: s * 0.55, y: s * 1.05)))
            path.addCurve(to: pt(p + PetPoint(x: 0, y: -s)),
                control1: pt(p + PetPoint(x: s * 1.1, y: s * 0.7)),
                control2: pt(p + PetPoint(x: s * 0.4, y: -s * 0.2)))
            path.closeSubpath(); return path
        }
        func star(_ p: PetPoint, _ rad: Double) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<10 {
                let a = Double.pi / 2 + Double(i) * Double.pi / 5
                let rr = i % 2 == 0 ? rad : rad * 0.45
                let q = PetPoint(x: p.x + cos(a) * rr,
                                 y: p.y + sin(a) * rr)
                if i == 0 { path.move(to: pt(q)) }
                else { path.addLine(to: pt(q)) }
            }
            path.closeSubpath(); return path
        }
        switch outfit {
        case .springFestival:
            // Lion-dance mane: scalloped red/gold ring round
            // the face, beard tassels, red packets raining.
            let mane = CGMutablePath(), trim = CGMutablePath()
            for i in 0..<14 {
                let a = Double(i) / 14 * 2 * .pi
                    + sin(clock * 2.4) * 0.03 * sway
                let rr = r * (1.08 + 0.06 * sin(clock * 3 + Double(i))) * pop
                let p = PetPoint(x: c.x + cos(a) * rr * squeeze,
                                 y: c.y + r * 0.12 + sin(a) * rr * squashY)
                mane.addPath(ellipse(p, r * 0.30, r * 0.30))
                trim.addPath(ellipse(p, r * 0.13, r * 0.13))
            }
            propBack.fillColor = outfitColor(0.85, 0.10, 0.12)
            propBack.strokeColor = outfitColor(0.98, 0.78, 0.25)
            propBack.lineWidth = 2; propBack.path = mane
            propBackDetail.fillColor = outfitColor(1, 0.85, 0.35)
            propBackDetail.path = trim
            let packets = CGMutablePath(), dots = CGMutablePath()
            for i in 0..<9 {
                let seed = Double(i) * 39.7
                let u = (clock * 0.22 + Double(i) / 9)
                    .truncatingRemainder(dividingBy: 1)
                let x = c.x + sin(seed) * r * 1.45
                    + sin(clock * 3 + seed) * 3
                let y = domeY + r * 1.5 - u * r * 3.1
                packets.addRect(CGRect(x: x - 4, y: y - 6,
                                       width: 8, height: 12))
                dots.addPath(ellipse(PetPoint(x: x, y: y), 2, 2))
            }
            propFront.fillColor = outfitColor(0.88, 0.12, 0.14, 0.95)
            propFront.path = packets
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.30)
            propFrontDetail.path = dots
        case .lantern:
            // Held lantern on a stick, pendulum sway, warm
            // glow; tangyuan bowl low in front.
            let grip = PetPoint(x: c.x + r * 0.82 * squeeze,
                                y: c.y - r * 0.25)
            let ang = sin(clock * 1.9) * 0.22 * sway
            let lamp = grip + PetPoint(x: sin(ang) * r * 1.15 + r * 0.35,
                                       y: r * 0.95 * pop)
            let stick = CGMutablePath()
            stick.move(to: pt(grip)); stick.addLine(to: pt(lamp))
            stick.move(to: pt(lamp + PetPoint(x: 0, y: -r * 0.42)))
            stick.addLine(to: pt(lamp + PetPoint(
                x: sin(clock * 2.6) * 3, y: -r * 0.78)))
            propFront.strokeColor = outfitColor(0.45, 0.28, 0.12)
            propFront.lineWidth = 2.4; propFront.lineCap = .round
            propFront.path = stick
            let body = CGMutablePath()
            body.addPath(ellipse(lamp, r * 0.46, r * 0.40))
            propFrontDetail.fillColor = outfitColor(0.92, 0.22, 0.16)
            propFrontDetail.strokeColor = outfitColor(1, 0.80, 0.35)
            propFrontDetail.lineWidth = 1.6
            propFrontDetail.shadowColor = outfitColor(1, 0.65, 0.25)
            propFrontDetail.shadowRadius = 9
            propFrontDetail.shadowOpacity = Float(
                0.65 + 0.3 * sin(clock * 2.2))
            propFrontDetail.path = body
            let bowl = CGMutablePath()
            bowl.addPath(ellipse(PetPoint(x: baseX, y: c.y - r * 1.05),
                                 r * 0.52, r * 0.20))
            for dx in [-0.28, 0.0, 0.28] {
                bowl.addPath(ellipse(PetPoint(
                    x: baseX + dx * r,
                    y: c.y - r * 0.92 + abs(sin(clock * 3 + dx * 8)) * 2),
                    r * 0.15, r * 0.13))
            }
            propBack.fillColor = outfitColor(0.35, 0.55, 0.95)
            propBack.path = bowl
        case .valentine:
            // Cupid wings behind, big hugged heart beating.
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.4) * 0.16 * sway
                for k in 0..<3 {
                    let root = PetPoint(x: c.x + side * r * 0.55,
                                        y: c.y + r * (0.45 - Double(k) * 0.28))
                    let tip = root + PetPoint(
                        x: side * r * (1.15 - Double(k) * 0.16) * pop,
                        y: r * (0.55 - Double(k) * 0.30 + flap))
                    wings.move(to: pt(root))
                    wings.addQuadCurve(to: pt(tip), control: pt(
                        root + PetPoint(x: side * r * 0.6, y: r * 0.42)))
                    wings.addQuadCurve(to: pt(root + PetPoint(
                        x: side * r * 0.18, y: -r * 0.24)),
                        control: pt(tip + PetPoint(
                            x: -side * r * 0.3, y: -r * 0.34)))
                    wings.closeSubpath()
                }
            }
            propBack.fillColor = outfitColor(1, 0.92, 0.96, 0.97)
            propBack.strokeColor = outfitColor(0.96, 0.65, 0.78)
            propBack.lineWidth = 1.4; propBack.path = wings
            let beat = 1 + 0.07 * pow(max(0, sin(clock * 5.2)), 3)
            propFront.fillColor = outfitColor(0.96, 0.28, 0.45)
            propFront.strokeColor = outfitColor(0.78, 0.10, 0.28)
            propFront.lineWidth = 1.6
            propFront.path = heart(PetPoint(
                x: baseX, y: c.y - r * 0.72), r * 0.52 * beat * pop)
            let shine = CGMutablePath()
            shine.addPath(ellipse(PetPoint(
                x: baseX - r * 0.20, y: c.y - r * 0.48),
                r * 0.10, r * 0.16))
            propFrontDetail.fillColor = outfitColor(1, 1, 1, 0.55)
            propFrontDetail.path = shine
        case .womensDay:
            // Bouquet of mimosa + tulips held in front,
            // petals drifting. No stereotypes.
            let stems = CGMutablePath(), blooms = CGMutablePath()
            let tulips = CGMutablePath()
            let hold = PetPoint(x: baseX, y: c.y - r * 1.02)
            for i in 0..<7 {
                let f = Double(i) / 6 - 0.5
                let top = PetPoint(
                    x: baseX + f * r * 1.25 * squeeze,
                    y: c.y - r * 0.18 + (0.5 - abs(f)) * r * 0.42)
                stems.move(to: pt(hold))
                stems.addQuadCurve(to: pt(top), control: pt(
                    PetPoint(x: (hold.x + top.x) / 2,
                             y: (hold.y + top.y) / 2)))
                if i % 2 == 0 {
                    for k in 0..<5 {
                        blooms.addPath(ellipse(top + PetPoint(
                            x: sin(Double(k) * 2.4) * 4,
                            y: cos(Double(k) * 2.4) * 4), 3.4, 3.4))
                    }
                } else {
                    tulips.addPath(ellipse(top, r * 0.13, r * 0.19))
                }
            }
            propFront.strokeColor = outfitColor(0.25, 0.62, 0.35)
            propFront.lineWidth = 2.2; propFront.lineCap = .round
            propFront.path = stems
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.25)
            propFrontDetail.path = blooms
            propBack.fillColor = outfitColor(0.92, 0.42, 0.62)
            propBack.path = tulips
        case .labour:
            // Reflective vest + big wrench + sweat drops.
            let vest = CGMutablePath()
            vest.addPath(ellipse(PetPoint(x: c.x, y: c.y - r * 0.78),
                                 r * 0.92 * squeeze, r * 0.52 * squashY))
            propBack.fillColor = outfitColor(0.98, 0.48, 0.10)
            propBack.path = vest
            let stripes = CGMutablePath()
            for dy in [-0.62, -0.92] {
                stripes.addRect(CGRect(
                    x: c.x - r * 0.82 * squeeze, y: c.y + dy * r,
                    width: r * 1.64 * squeeze, height: r * 0.11))
            }
            propBackDetail.fillColor = outfitColor(0.88, 0.92, 0.97)
            propBackDetail.path = stripes
            let grip = PetPoint(x: c.x + r * 0.95, y: c.y - r * 0.35)
            let ang = -0.7 + sin(clock * 2.8) * 0.18 * sway
            let head = grip + PetPoint(x: cos(ang) * r * 1.05,
                                       y: -sin(ang) * r * 1.05)
            let wrench = CGMutablePath()
            wrench.move(to: pt(grip)); wrench.addLine(to: pt(head))
            propFront.strokeColor = outfitColor(0.55, 0.60, 0.68)
            propFront.lineWidth = 5; propFront.lineCap = .round
            propFront.path = wrench
            let jaw = CGMutablePath()
            jaw.addPath(ellipse(head, r * 0.24, r * 0.24))
            jaw.addPath(ellipse(head + PetPoint(x: r * 0.13, y: r * 0.13),
                                r * 0.15, r * 0.15))
            propFrontDetail.fillColor = outfitColor(0.68, 0.73, 0.80)
            propFrontDetail.strokeColor = outfitColor(0.38, 0.42, 0.50)
            propFrontDetail.lineWidth = 1.4
            propFrontDetail.path = jaw
            let sweat = CGMutablePath()
            for i in 0..<3 {
                let u = (clock * 0.55 + Double(i) / 3)
                    .truncatingRemainder(dividingBy: 1)
                sweat.addPath(ellipse(PetPoint(
                    x: baseX + r * (0.72 + u * 0.35),
                    y: domeY + r * 0.28 - u * u * r * 0.8),
                    2.6, 3.8))
            }
            waterLayer.fillColor = outfitColor(0.45, 0.85, 1, 0.9)
            waterLayer.path = sweat
        case .children:
            // Three balloons lifting her, strings to one grip.
            let grip = PetPoint(x: c.x + r * 0.85, y: c.y - r * 0.3)
            let strings = CGMutablePath()
            let balloons: [(PetPoint, CGColor)] = [
                (PetPoint(x: c.x - r * 1.15, y: domeY + r * 0.95),
                 outfitColor(0.95, 0.35, 0.40)),
                (PetPoint(x: c.x + r * 0.15, y: domeY + r * 1.35),
                 outfitColor(1, 0.80, 0.25)),
                (PetPoint(x: c.x + r * 1.30, y: domeY + r * 0.90),
                 outfitColor(0.35, 0.75, 1)),
            ]
            for (i, (p, _)) in balloons.enumerated() {
                let bob = sin(clock * 1.8 + Double(i) * 2.1) * 3 * sway
                let q = p + PetPoint(x: bob, y: bob * 0.6)
                strings.move(to: pt(grip))
                strings.addQuadCurve(to: pt(q + PetPoint(x: 0, y: -r * 0.42)),
                    control: pt(PetPoint(x: (grip.x + q.x) / 2 + bob,
                                         y: (grip.y + q.y) / 2)))
                let layer = [propBack, propBackDetail, propFront][i]
                let body = CGMutablePath()
                body.addPath(ellipse(q, r * 0.42 * pop, r * 0.50 * pop))
                body.addPath(ellipse(q + PetPoint(x: -r * 0.14, y: r * 0.18),
                                     r * 0.10, r * 0.16))
                layer.fillColor = balloons[i].1
                layer.path = body
            }
            propFrontDetail.strokeColor = outfitColor(0.4, 0.4, 0.5, 0.8)
            propFrontDetail.lineWidth = 1.2
            propFrontDetail.path = strings
        case .dragonBoat:
            // Boat hull across the bottom, dragon head/tail,
            // paddle rowing, wave scallops.
            let rock = sin(clock * 2.2) * 0.05 * sway
            let hull = CGMutablePath()
            hull.move(to: pt(PetPoint(x: c.x - r * 1.55,
                                      y: c.y - r * 0.72 + rock * r)))
            hull.addQuadCurve(to: pt(PetPoint(
                x: c.x + r * 1.55, y: c.y - r * 0.72 - rock * r)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 1.62)))
            hull.addQuadCurve(to: pt(PetPoint(
                x: c.x - r * 1.55, y: c.y - r * 0.72 + rock * r)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 0.98)))
            hull.closeSubpath()
            propFront.fillColor = outfitColor(0.12, 0.62, 0.40)
            propFront.strokeColor = outfitColor(0.85, 0.18, 0.14)
            propFront.lineWidth = 2.6; propFront.path = hull
            let head = CGMutablePath()
            let hp = PetPoint(x: c.x + r * 1.55, y: c.y - r * 0.55)
            head.addPath(ellipse(hp, r * 0.30, r * 0.24))
            head.addPath(ellipse(hp + PetPoint(x: r * 0.22, y: -r * 0.05),
                                 r * 0.18, r * 0.13))
            head.move(to: pt(hp + PetPoint(x: -r * 0.1, y: r * 0.2)))
            head.addLine(to: pt(hp + PetPoint(x: -r * 0.28, y: r * 0.48)))
            head.addLine(to: pt(hp + PetPoint(x: r * 0.08, y: r * 0.24)))
            head.closeSubpath()
            propFrontDetail.fillColor = outfitColor(0.92, 0.55, 0.16)
            propFrontDetail.path = head
            let paddle = CGMutablePath()
            let grip = PetPoint(x: c.x + r * 0.85, y: c.y - r * 0.35)
            let stroke = sin(clock * 3.2) * 0.35 * sway
            let blade = grip + PetPoint(x: r * (0.55 + stroke),
                                        y: -r * 1.05)
            paddle.move(to: pt(grip)); paddle.addLine(to: pt(blade))
            paddle.addPath(ellipse(blade, r * 0.13, r * 0.26))
            propBack.strokeColor = outfitColor(0.55, 0.36, 0.18)
            propBack.fillColor = outfitColor(0.72, 0.50, 0.28)
            propBack.lineWidth = 3.4; propBack.lineCap = .round
            propBack.path = paddle
            let waves = CGMutablePath()
            for i in 0..<6 {
                let x = c.x - r * 1.5 + Double(i) * r * 0.6
                    + sin(clock * 3 + Double(i)) * 2
                waves.addPath(ellipse(PetPoint(x: x, y: groundY + 3),
                                      r * 0.30, r * 0.09))
            }
            waterLayer.fillColor = outfitColor(0.35, 0.75, 1, 0.75)
            waterLayer.path = waves
        case .qixi:
            // Magpie bridge arc behind, red thread, two stars.
            let bridge = CGMutablePath()
            for i in 0..<9 {
                let f = Double(i) / 8 - 0.5
                let p = PetPoint(x: c.x + f * r * 3.0,
                                 y: c.y - r * 0.95
                                     + (0.25 - f * f) * r * 1.5)
                bridge.addPath(ellipse(p, r * 0.24, r * 0.15))
            }
            propBack.fillColor = outfitColor(0.22, 0.28, 0.55)
            propBack.path = bridge
            let birds = CGMutablePath()
            for i in 0..<4 {
                let f = Double(i) / 3 - 0.5
                let p = PetPoint(x: c.x + f * r * 2.6,
                                 y: c.y - r * 0.62
                                     + (0.25 - f * f) * r * 1.5
                                     + sin(clock * 6 + Double(i) * 2) * 2)
                birds.addPath(ellipse(p, r * 0.17, r * 0.11))
                birds.move(to: pt(p))
                birds.addQuadCurve(to: pt(p + PetPoint(
                    x: -r * 0.34, y: r * 0.20)),
                    control: pt(p + PetPoint(x: -r * 0.18, y: r * 0.26)))
                birds.addQuadCurve(to: pt(p), control: pt(
                    p + PetPoint(x: -r * 0.10, y: r * 0.02)))
            }
            propBackDetail.fillColor = outfitColor(0.16, 0.18, 0.30)
            propBackDetail.path = birds
            let thread = CGMutablePath()
            thread.move(to: pt(PetPoint(x: c.x - r * 1.35,
                                        y: domeY + r * 0.75)))
            thread.addQuadCurve(to: pt(PetPoint(
                x: c.x + r * 1.35, y: domeY + r * 0.75)),
                control: pt(PetPoint(x: c.x, y: domeY + r * 0.15)))
            propFront.strokeColor = outfitColor(0.92, 0.20, 0.28)
            propFront.lineWidth = 2; propFront.path = thread
            let stars = CGMutablePath()
            stars.addPath(star(PetPoint(x: c.x - r * 1.35,
                                        y: domeY + r * 0.82), r * 0.20))
            stars.addPath(star(PetPoint(x: c.x + r * 1.35,
                                        y: domeY + r * 0.82), r * 0.20))
            propFrontDetail.fillColor = outfitColor(1, 0.88, 0.45)
            propFrontDetail.shadowColor = outfitColor(1, 0.82, 0.35)
            propFrontDetail.shadowRadius = 6
            propFrontDetail.shadowOpacity = 0.9
            propFrontDetail.path = stars
        case .midAutumn:
            // Sitting on a cloud, hugging a crescent moon,
            // full moon + rabbit ears behind.
            let moon = CGMutablePath()
            moon.addPath(ellipse(PetPoint(
                x: c.x + r * 1.05, y: domeY + r * 0.72),
                r * 0.58, r * 0.58))
            for side in [-1.0, 1.0] {
                moon.addPath(ellipse(PetPoint(
                    x: c.x + r * 1.05 + side * r * 0.20,
                    y: domeY + r * 1.38), r * 0.11, r * 0.30))
            }
            propBack.fillColor = outfitColor(1, 0.90, 0.62, 0.95)
            propBack.shadowColor = outfitColor(1, 0.85, 0.45)
            propBack.shadowRadius = 10; propBack.shadowOpacity = 0.8
            propBack.path = moon
            let cloud = CGMutablePath()
            let bob = sin(clock * 1.7) * 2.2 * sway
            for (dx, rr) in [(-0.95, 0.42), (-0.45, 0.55),
                             (0.05, 0.62), (0.55, 0.52),
                             (1.0, 0.40)] as [(Double, Double)] {
                cloud.addPath(ellipse(PetPoint(
                    x: c.x + dx * r, y: c.y - r * 1.18 + bob),
                    r * rr, r * rr * 0.62))
            }
            propBackDetail.fillColor = outfitColor(0.97, 0.98, 1, 0.97)
            propBackDetail.path = cloud
            let crescent = CGMutablePath()
            crescent.addPath(ellipse(PetPoint(
                x: baseX, y: c.y - r * 0.72), r * 0.42, r * 0.42))
            crescent.addPath(ellipse(PetPoint(
                x: baseX + r * 0.22, y: c.y - r * 0.62),
                r * 0.36, r * 0.36))
            propFront.fillColor = outfitColor(1, 0.84, 0.38)
            propFront.path = crescent
        case .nationalDay:
            // Waving flag held high + fireworks behind.
            let grip = PetPoint(x: c.x + r * 0.85, y: c.y - r * 0.35)
            let top = grip + PetPoint(x: r * 0.18, y: r * 1.85 * pop)
            let pole = CGMutablePath()
            pole.move(to: pt(grip)); pole.addLine(to: pt(top))
            propFront.strokeColor = outfitColor(0.72, 0.55, 0.30)
            propFront.lineWidth = 3; propFront.lineCap = .round
            propFront.path = pole
            let flag = CGMutablePath()
            let wave = sin(clock * 6) * r * 0.10 * sway
            flag.move(to: pt(top))
            flag.addQuadCurve(to: pt(top + PetPoint(
                x: r * 1.25, y: -r * 0.08 + wave)),
                control: pt(top + PetPoint(x: r * 0.62,
                                           y: r * 0.14 + wave)))
            flag.addLine(to: pt(top + PetPoint(
                x: r * 1.25, y: -r * 0.78 + wave * 0.6)))
            flag.addQuadCurve(to: pt(top + PetPoint(x: 0, y: -r * 0.72)),
                control: pt(top + PetPoint(x: r * 0.62,
                                           y: -r * 0.58 + wave)))
            flag.closeSubpath()
            propFrontDetail.fillColor = outfitColor(0.87, 0.12, 0.10)
            propFrontDetail.path = flag
            let stars = CGMutablePath()
            stars.addPath(star(top + PetPoint(x: r * 0.30,
                                              y: -r * 0.28), r * 0.17))
            for (dx, dy) in [(0.58, -0.14), (0.66, -0.34),
                             (0.66, -0.54), (0.58, -0.68)]
                as [(Double, Double)] {
                stars.addPath(ellipse(top + PetPoint(
                    x: dx * r, y: dy * r + wave * 0.5), 2.4, 2.4))
            }
            propBackDetail.fillColor = outfitColor(1, 0.87, 0.25)
            propBackDetail.path = stars
            let bursts = CGMutablePath()
            for (cx, cy, phase) in [(-1.35, 1.15, 0.0),
                                    (1.55, 1.55, 0.45)]
                as [(Double, Double, Double)] {
                let u = (clock * 0.45 + phase)
                    .truncatingRemainder(dividingBy: 1)
                let centre = PetPoint(x: c.x + cx * r,
                                      y: domeY + cy * r)
                for i in 0..<10 {
                    let a = Double(i) / 10 * 2 * .pi
                    let d = u * r * 0.62
                    bursts.move(to: pt(centre + PetPoint(
                        x: cos(a) * d * 0.72, y: sin(a) * d * 0.72)))
                    bursts.addLine(to: pt(centre + PetPoint(
                        x: cos(a) * d, y: sin(a) * d - u * u * 5)))
                }
            }
            propBack.strokeColor = outfitColor(1, 0.82, 0.35, 0.9)
            propBack.lineWidth = 2; propBack.lineCap = .round
            propBack.path = bursts
        case .halloween:
            // Cape + bat wings behind, pumpkin held in front.
            let cape = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.0) * 0.14 * sway
                cape.move(to: pt(PetPoint(x: c.x + side * r * 0.45,
                                          y: c.y + r * 0.55)))
                cape.addQuadCurve(to: pt(PetPoint(
                    x: c.x + side * r * 1.75 * pop,
                    y: c.y + r * (0.55 + flap))),
                    control: pt(PetPoint(x: c.x + side * r * 1.25,
                                         y: c.y + r * 0.95)))
                for k in 0..<3 {
                    let f = Double(k) / 3
                    cape.addQuadCurve(to: pt(PetPoint(
                        x: c.x + side * r * (1.75 - f * 1.25),
                        y: c.y - r * (0.55 + f * 0.55))),
                        control: pt(PetPoint(
                            x: c.x + side * r * (1.55 - f * 1.25),
                            y: c.y - r * (0.15 + f * 0.55))))
                }
                cape.closeSubpath()
            }
            propBack.fillColor = outfitColor(0.20, 0.12, 0.34, 0.97)
            propBack.strokeColor = outfitColor(0.42, 0.26, 0.62)
            propBack.lineWidth = 1.6; propBack.path = cape
            let pumpkin = CGMutablePath()
            let pc = PetPoint(x: baseX, y: c.y - r * 0.88)
            pumpkin.addPath(ellipse(pc, r * 0.52, r * 0.42))
            propFront.fillColor = outfitColor(0.96, 0.50, 0.12)
            propFront.strokeColor = outfitColor(0.72, 0.32, 0.05)
            propFront.lineWidth = 1.6; propFront.path = pumpkin
            let face = CGMutablePath()
            for side in [-1.0, 1.0] {
                face.move(to: pt(pc + PetPoint(x: side * r * 0.20,
                                               y: r * 0.16)))
                face.addLine(to: pt(pc + PetPoint(x: side * r * 0.34,
                                                  y: -r * 0.02)))
                face.addLine(to: pt(pc + PetPoint(x: side * r * 0.06,
                                                  y: -r * 0.02)))
                face.closeSubpath()
            }
            face.move(to: pt(pc + PetPoint(x: -r * 0.30, y: -r * 0.18)))
            for k in 0..<5 {
                face.addLine(to: pt(pc + PetPoint(
                    x: -r * 0.30 + Double(k) * r * 0.15,
                    y: -r * (k % 2 == 0 ? 0.18 : 0.30))))
            }
            face.closeSubpath()
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.30)
            propFrontDetail.shadowColor = outfitColor(1, 0.65, 0.15)
            propFrontDetail.shadowRadius = 7
            propFrontDetail.shadowOpacity = Float(
                0.7 + 0.3 * sin(clock * 7))
            propFrontDetail.path = face
        case .thanksgiving:
            // Harvest cornucopia spilling pumpkin/wheat/apples,
            // falling leaves. No turkey costume.
            let horn = CGMutablePath()
            horn.move(to: pt(PetPoint(x: c.x - r * 0.25,
                                      y: c.y - r * 0.55)))
            horn.addQuadCurve(to: pt(PetPoint(
                x: c.x + r * 1.25, y: c.y - r * 1.25)),
                control: pt(PetPoint(x: c.x + r * 0.75,
                                     y: c.y - r * 0.45)))
            horn.addQuadCurve(to: pt(PetPoint(
                x: c.x - r * 0.05, y: c.y - r * 1.05)),
                control: pt(PetPoint(x: c.x + r * 0.65,
                                     y: c.y - r * 1.05)))
            horn.closeSubpath()
            propFront.fillColor = outfitColor(0.78, 0.55, 0.28)
            propFront.strokeColor = outfitColor(0.55, 0.36, 0.15)
            propFront.lineWidth = 1.8; propFront.path = horn
            let produce = CGMutablePath()
            produce.addPath(ellipse(PetPoint(
                x: c.x - r * 0.35, y: c.y - r * 0.72),
                r * 0.34, r * 0.28))
            produce.addPath(ellipse(PetPoint(
                x: c.x - r * 0.78, y: c.y - r * 0.95),
                r * 0.20, r * 0.20))
            propFrontDetail.fillColor = outfitColor(0.94, 0.52, 0.14)
            propFrontDetail.path = produce
            let wheat = CGMutablePath()
            for i in 0..<5 {
                let f = Double(i) / 4 - 0.5
                let base = PetPoint(x: c.x - r * 0.25,
                                    y: c.y - r * 0.70)
                let tip = base + PetPoint(
                    x: f * r * 1.1 + sin(clock * 2 + Double(i)) * 2,
                    y: r * (0.85 - abs(f) * 0.35))
                wheat.move(to: pt(base)); wheat.addLine(to: pt(tip))
                wheat.addPath(ellipse(tip, r * 0.09, r * 0.16))
            }
            propBack.strokeColor = outfitColor(0.92, 0.72, 0.30)
            propBack.fillColor = outfitColor(0.96, 0.78, 0.38)
            propBack.lineWidth = 2; propBack.lineCap = .round
            propBack.path = wheat
            let leaves = CGMutablePath()
            for i in 0..<8 {
                let seed = Double(i) * 43.1
                let u = (clock * 0.18 + Double(i) / 8)
                    .truncatingRemainder(dividingBy: 1)
                leaves.addPath(ellipse(PetPoint(
                    x: c.x + sin(seed) * r * 1.4
                        + sin(clock * 2.5 + seed) * 4,
                    y: domeY + r * 1.4 - u * r * 2.9), 3.2, 2.0))
            }
            propBackDetail.fillColor = outfitColor(0.90, 0.48, 0.16, 0.9)
            propBackDetail.path = leaves
        case .birthday:
            // Streamer spirals behind the cake hat.
            let streamers = CGMutablePath()
            for side in [-1.0, 1.0] {
                var prev: PetPoint?
                for k in 0...16 {
                    let u = Double(k) / 16
                    let p = PetPoint(
                        x: c.x + side * r * (0.75 + u * 0.95)
                            + sin(u * 9 + clock * 3) * 3,
                        y: domeY + r * (0.85 - u * 1.15))
                    if let prev {
                        streamers.move(to: pt(prev))
                        streamers.addLine(to: pt(p))
                    }
                    prev = p
                }
            }
            propBack.strokeColor = outfitColor(0.95, 0.42, 0.62)
            propBack.lineWidth = 2.6; propBack.lineCap = .round
            propBack.path = streamers
        default:
            break
        }
    }

    /// Character grab: a tentacle stretches toward the watched
    /// content, plucks the changed frame's real characters and
    /// flies them into the body (PetCharGrab timeline).
    func drawCharGrab() {
        guard let start = grabStart, !grabChars.isEmpty else {
            grabLayer.path = nil
            for glyph in glyphLayers { glyph.isHidden = true }
            return
        }
        let elapsed = clock - start
        let c = center, r = radius
        let dir = grabDirection.unit
        let ext = PetCharGrab.extensionAmount(elapsed: elapsed)
        let root = c + dir * (r * 0.55)
        var tip = petMix(root,
                         PetCharGrab.grabPoint(center: c,
                                               direction: dir,
                                               radius: r),
                         ext)
        tip.x = petClamp(tip.x, 8, Double(bounds.width) - 8)
        tip.y = petClamp(tip.y, 8, Double(bounds.height) - 8)
        if ext > 0.03 {
            let mid = petMix(root, tip, 0.5)
                + dir.normal * (sin(clock * 9) * 3)
                + PetPoint(x: 0, y: -ext * 4)
            let path = CGMutablePath()
            taper([root, mid, tip], r * 0.44, r * 0.24,
                  r * 0.30, into: path)
            path.addPath(ellipse(tip, r * 0.30, r * 0.30))
            grabLayer.path = path
        } else {
            grabLayer.path = nil
        }
        for (index, glyph) in glyphLayers.enumerated() {
            guard index < grabChars.count,
                  let particle = PetCharGrab.particle(
                    index: index, count: grabChars.count,
                    elapsed: elapsed, center: c,
                    direction: dir, radius: r) else {
                glyph.isHidden = true
                continue
            }
            let scale = particle.scale * grabScale
            glyph.string = String(grabChars[index])
            glyph.fontSize = 20 * scale
            glyph.contentsScale = window?.backingScaleFactor ?? 2
            let w = 32 * scale, h = 25 * scale
            // Keep glyphs inside the sprite on every edge
            // (top attach grabs downward past the bottom).
            let gx = petClamp(particle.position.x, w / 2 + 2,
                              Double(bounds.width) - w / 2 - 2)
            let gy = petClamp(particle.position.y, h / 2 + 2,
                              Double(bounds.height) - h / 2 - 2)
            glyph.frame = CGRect(
                x: gx - w / 2, y: gy - h / 2,
                width: w, height: h)
            glyph.opacity = Float(particle.alpha)
            glyph.setAffineTransform(CGAffineTransform(
                rotationAngle: sin(clock * 7 + Double(index)) * 0.18))
            glyph.isHidden = false
        }
    }
}
