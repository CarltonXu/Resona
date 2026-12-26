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
        squeeze: Double, squashY: Double, elapsed: Double
    ) {
        let c = center, r = radius
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0.05)
        guard pop > 0.02, !mood.isPuddle else { return }
        let sway = isSleeping ? 0.15 : 1.0
        func heart(_ p: PetPoint, _ s: Double) -> CGPath {
            festivalHeartPath(p, s)
        }
        func star(_ p: PetPoint, _ rad: Double) -> CGPath {
            festivalStarPath(p, rad)
        }
        switch outfit {
        case .springFestival:
            // Neat red & gold Chinese-knot neck clasp with two softly swaying tassels.
            let knotAt = PetPoint(x: baseX, y: c.y - r * 0.78 * squashY)
            let knot = CGMutablePath()
            knot.addPath(ellipse(knotAt, r * 0.16, r * 0.14))
            for side in [-1.0, 1.0] {
                knot.addPath(ellipse(
                    knotAt + PetPoint(x: side * r * 0.22, y: 0),
                    r * 0.11, r * 0.09))
            }
            propFront.fillColor = outfitColor(0.86, 0.12, 0.14)
            propFront.strokeColor = outfitColor(0.98, 0.78, 0.25)
            propFront.lineWidth = 1.2
            propFront.path = knot
            let tassels = CGMutablePath()
            for side in [-1.0, 1.0] {
                let d = sin(clock * 2.4 + side) * 2.0 * sway
                tassels.move(to: pt(knotAt + PetPoint(
                    x: side * r * 0.09, y: -r * 0.12)))
                tassels.addQuadCurve(
                    to: pt(knotAt + PetPoint(
                        x: side * r * 0.14 + d, y: -r * 0.42)),
                    control: pt(knotAt + PetPoint(
                        x: side * r * 0.10, y: -r * 0.28)))
            }
            propFrontDetail.strokeColor = outfitColor(0.98, 0.78, 0.25)
            propFrontDetail.lineWidth = 1.8
            propFrontDetail.lineCap = .round
            propFrontDetail.path = tassels

        case .lantern:
            // One warm glowing red-gold festival lantern held gracefully on a bamboo wand.
            let grip = PetPoint(x: c.x + r * 0.74 * squeeze,
                                y: c.y - r * 0.20)
            let ang = sin(clock * 1.9) * 0.18 * sway
            let lamp = PetPoint(
                x: grip.x + r * 0.48 + sin(ang) * r * 0.18,
                y: domeY + r * 0.42 * squashY * pop)
            let stick = CGMutablePath()
            stick.move(to: pt(grip))
            stick.addQuadCurve(
                to: pt(lamp + PetPoint(x: 0, y: r * 0.34)),
                control: pt(grip + PetPoint(x: r * 0.22, y: r * 0.72)))
            stick.move(to: pt(lamp + PetPoint(x: 0, y: -r * 0.34)))
            stick.addQuadCurve(
                to: pt(lamp + PetPoint(
                    x: sin(clock * 2.6) * 2.4 * sway, y: -r * 0.64)),
                control: pt(lamp + PetPoint(x: 0, y: -r * 0.50)))
            propFront.strokeColor = outfitColor(0.55, 0.35, 0.16)
            propFront.lineWidth = 2.0
            propFront.lineCap = .round
            propFront.path = stick

            let lw = r * 0.36 * pop, lh = r * 0.34 * pop
            let body = CGMutablePath()
            body.addPath(ellipse(lamp, lw, lh))
            for k in [-0.4, 0.4] {
                body.addPath(ellipse(
                    lamp + PetPoint(x: 0, y: k * r * 0.85),
                    lw * 0.42, r * 0.06))
            }
            propFrontDetail.fillColor = outfitColor(0.92, 0.20, 0.16)
            propFrontDetail.strokeColor = outfitColor(1, 0.80, 0.35)
            propFrontDetail.lineWidth = 1.4
            propFrontDetail.shadowColor = outfitColor(1, 0.62, 0.22)
            propFrontDetail.shadowRadius = 8
            propFrontDetail.shadowOpacity = Float(0.65 + 0.25 * sin(clock * 2.2))
            propFrontDetail.path = body

        case .valentine:
            // Soft curved cupid wings behind + one glossy pink-red heart hugged low in front.
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.2) * 0.14 * sway
                for k in 0..<3 {
                    let root = PetPoint(
                        x: c.x + side * r * 0.56,
                        y: c.y + r * (0.42 - Double(k) * 0.26))
                    let tipW = root + PetPoint(
                        x: side * r * (0.98 - Double(k) * 0.14) * pop,
                        y: r * (0.46 - Double(k) * 0.26 + flap))
                    wings.move(to: pt(root))
                    wings.addQuadCurve(
                        to: pt(tipW),
                        control: pt(root + PetPoint(
                            x: side * r * 0.52, y: r * 0.36)))
                    wings.addQuadCurve(
                        to: pt(root + PetPoint(
                            x: side * r * 0.16, y: -r * 0.20)),
                        control: pt(tipW + PetPoint(
                            x: -side * r * 0.26, y: -r * 0.28)))
                    wings.closeSubpath()
                }
            }
            propBack.fillColor = outfitColor(1, 0.94, 0.97, 0.97)
            propBack.strokeColor = outfitColor(0.96, 0.68, 0.80)
            propBack.lineWidth = 1.3
            propBack.path = wings

            let beat = 1 + 0.07 * pow(max(0, sin(clock * 5.2)), 3)
            let hc = PetPoint(x: baseX, y: c.y - r * 0.72)
            propFront.fillColor = outfitColor(0.96, 0.28, 0.45)
            propFront.strokeColor = outfitColor(0.78, 0.10, 0.28)
            propFront.lineWidth = 1.4
            propFront.path = heart(hc, r * 0.44 * beat * pop)
            propFrontDetail.fillColor = outfitColor(1, 1, 1, 0.60)
            propFrontDetail.path = ellipse(
                hc + PetPoint(x: -r * 0.14, y: r * 0.16),
                r * 0.08, r * 0.13)

        case .womensDay:
            // Dainty tulip hairclip tucked beside right ear cup + low mini bouquet well below mouth.
            let clip = PetPoint(
                x: c.x + r * 0.82 * squeeze,
                y: domeY - r * 0.04 * squashY)
            bell.fillColor = outfitColor(0.94, 0.42, 0.64)
            bell.path = ellipse(clip, r * 0.14 * pop, r * 0.18 * pop)
            detailA.fillColor = outfitColor(1, 0.84, 0.28)
            detailA.path = ellipse(
                clip + PetPoint(x: -r * 0.12, y: -r * 0.08),
                r * 0.075, r * 0.075)

            let hold = PetPoint(x: baseX - r * 0.15, y: c.y - r * 0.96)
            let stems = CGMutablePath(), blooms = CGMutablePath()
            let mimosas = CGMutablePath()
            for i in 0..<4 {
                let f = Double(i) / 3 - 0.5
                let top = PetPoint(
                    x: hold.x + f * r * 0.82 * squeeze,
                    y: c.y - r * 0.52 + (0.5 - abs(f)) * r * 0.14)
                stems.move(to: pt(hold))
                stems.addQuadCurve(
                    to: pt(top),
                    control: pt(petMix(hold, top, 0.5)))
                if i % 2 == 0 {
                    for k in 0..<3 {
                        mimosas.addPath(ellipse(
                            top + PetPoint(x: cos(Double(k) * 2.1) * 2.6,
                                           y: sin(Double(k) * 2.1) * 2.6),
                            2.4, 2.4))
                    }
                } else {
                    blooms.addPath(ellipse(top, r * 0.10, r * 0.14))
                }
            }
            propFront.strokeColor = outfitColor(0.25, 0.62, 0.35)
            propFront.lineWidth = 1.8
            propFront.lineCap = .round
            propFront.path = stems
            propBack.fillColor = outfitColor(0.92, 0.42, 0.62)
            propBack.path = blooms
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.25)
            propFrontDetail.path = mimosas

        case .labour:
            // Neat silver-steel wrench held lightly at the side (paired with hard hat above).
            let grip = PetPoint(x: c.x + r * 0.84, y: c.y - r * 0.32)
            let ang = -0.75 + sin(clock * 2.6) * 0.15 * sway
            let head = grip + PetPoint(
                x: cos(ang) * r * 0.84, y: -sin(ang) * r * 0.84)
            let wrench = CGMutablePath()
            wrench.move(to: pt(grip))
            wrench.addLine(to: pt(head))
            propFront.strokeColor = outfitColor(0.58, 0.64, 0.72)
            propFront.lineWidth = 3.8
            propFront.lineCap = .round
            propFront.path = wrench
            let jaw = CGMutablePath()
            jaw.addPath(ellipse(head, r * 0.20, r * 0.20))
            jaw.addPath(ellipse(head + PetPoint(x: r * 0.10, y: r * 0.10),
                                r * 0.12, r * 0.12))
            propFrontDetail.fillColor = outfitColor(0.72, 0.78, 0.86)
            propFrontDetail.strokeColor = outfitColor(0.38, 0.44, 0.52)
            propFrontDetail.lineWidth = 1.2
            propFrontDetail.path = jaw

        case .dragonBoat:
            // Cute wooden boat hull rim + tilted paddle + single soft shoreline arc.
            let rock = sin(clock * 2.2) * 0.04 * sway
            let hull = CGMutablePath()
            hull.move(to: pt(PetPoint(
                x: c.x - r * 1.25, y: c.y - r * 0.74 + rock * r)))
            hull.addQuadCurve(
                to: pt(PetPoint(x: c.x + r * 1.25,
                                y: c.y - r * 0.74 - rock * r)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 1.38)))
            hull.addQuadCurve(
                to: pt(PetPoint(x: c.x - r * 1.25,
                                y: c.y - r * 0.74 + rock * r)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 0.94)))
            hull.closeSubpath()
            propFront.fillColor = outfitColor(0.14, 0.62, 0.40)
            propFront.strokeColor = outfitColor(0.86, 0.20, 0.14)
            propFront.lineWidth = 2.0
            propFront.path = hull

            let paddle = CGMutablePath()
            let grip = PetPoint(x: c.x + r * 0.78, y: c.y - r * 0.36)
            let stroke = sin(clock * 3.0) * 0.28 * sway
            let blade = grip + PetPoint(x: r * (0.45 + stroke), y: -r * 0.92)
            paddle.move(to: pt(grip))
            paddle.addLine(to: pt(blade))
            paddle.addPath(ellipse(blade, r * 0.11, r * 0.22))
            propBack.strokeColor = outfitColor(0.56, 0.36, 0.18)
            propBack.fillColor = outfitColor(0.74, 0.52, 0.28)
            propBack.lineWidth = 2.8
            propBack.lineCap = .round
            propBack.path = paddle

            let wave = CGMutablePath()
            wave.move(to: pt(PetPoint(x: c.x - r * 1.3, y: groundY + 2)))
            wave.addQuadCurve(
                to: pt(PetPoint(x: c.x + r * 1.3, y: groundY + 2)),
                control: pt(PetPoint(
                    x: c.x + sin(clock * 2.5) * 4, y: groundY - 3)))
            waterLayer.strokeColor = outfitColor(0.35, 0.78, 1, 0.70)
            waterLayer.lineWidth = 2.0
            waterLayer.lineCap = .round
            waterLayer.path = wave

        case .qixi:
            // Luminous silver-blue crescent magpie bridge arc behind + safe-margin red-thread stars.
            let bridge = CGMutablePath()
            bridge.move(to: pt(PetPoint(x: c.x - r * 1.35, y: c.y - r * 0.96)))
            bridge.addQuadCurve(
                to: pt(PetPoint(x: c.x + r * 1.35, y: c.y - r * 0.96)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 0.48)))
            propBack.strokeColor = outfitColor(0.45, 0.62, 0.98, 0.78)
            propBack.lineWidth = 4.0
            propBack.lineCap = .round
            propBack.shadowColor = outfitColor(0.55, 0.75, 1)
            propBack.shadowRadius = 6
            propBack.shadowOpacity = 0.6
            propBack.path = bridge

            let birds = CGMutablePath()
            for side in [-1.0, 1.0] {
                let p = PetPoint(
                    x: c.x + side * r * 0.85,
                    y: c.y - r * 0.68 + sin(clock * 5 + side) * 1.6)
                birds.move(to: pt(p + PetPoint(x: -r * 0.18, y: r * 0.08)))
                birds.addQuadCurve(
                    to: pt(p),
                    control: pt(p + PetPoint(x: -r * 0.09, y: r * 0.14)))
                birds.addQuadCurve(
                    to: pt(p + PetPoint(x: r * 0.18, y: r * 0.08)),
                    control: pt(p + PetPoint(x: r * 0.09, y: r * 0.14)))
            }
            propBackDetail.strokeColor = outfitColor(0.18, 0.22, 0.40)
            propBackDetail.lineWidth = 2.0
            propBackDetail.lineCap = .round
            propBackDetail.path = birds

            let leftStar = PetPoint(x: c.x - r * 0.95, y: domeY + r * 0.82)
            let rightStar = PetPoint(x: c.x + r * 0.95, y: domeY + r * 0.82)
            let thread = CGMutablePath()
            thread.move(to: pt(leftStar))
            thread.addQuadCurve(
                to: pt(rightStar),
                control: pt(PetPoint(x: c.x, y: domeY + r * 0.32)))
            propFront.strokeColor = outfitColor(0.92, 0.22, 0.30, 0.85)
            propFront.lineWidth = 1.6
            propFront.lineCap = .round
            propFront.path = thread

            let stars = CGMutablePath()
            stars.addPath(star(leftStar, r * 0.17))
            stars.addPath(star(rightStar, r * 0.17))
            propFrontDetail.fillColor = outfitColor(1, 0.88, 0.45)
            propFrontDetail.shadowColor = outfitColor(1, 0.82, 0.35)
            propFrontDetail.shadowRadius = 5
            propFrontDetail.shadowOpacity = 0.85
            propFrontDetail.path = stars

        case .nationalDay:
            // Well-proportioned handheld red flag inside sprite frame with 5 true 5-pointed stars!
            let grip = PetPoint(x: c.x + r * 0.72, y: c.y - r * 0.28)
            let top = grip + PetPoint(x: r * 0.10, y: r * 1.15 * pop)
            let pole = CGMutablePath()
            pole.move(to: pt(grip))
            pole.addLine(to: pt(top))
            propFront.strokeColor = outfitColor(0.74, 0.56, 0.30)
            propFront.lineWidth = 2.4
            propFront.lineCap = .round
            propFront.path = pole

            let wave = sin(clock * 6) * r * 0.06 * sway
            let fw = r * 0.88 * pop, fh = r * 0.56 * pop
            let flag = CGMutablePath()
            flag.move(to: pt(top))
            flag.addQuadCurve(
                to: pt(top + PetPoint(x: fw, y: -r * 0.05 + wave)),
                control: pt(top + PetPoint(x: fw * 0.5, y: r * 0.08 + wave)))
            flag.addLine(to: pt(top + PetPoint(x: fw, y: -fh + wave * 0.6)))
            flag.addQuadCurve(
                to: pt(top + PetPoint(x: 0, y: -fh)),
                control: pt(top + PetPoint(x: fw * 0.5, y: -fh + r * 0.06 + wave)))
            flag.closeSubpath()
            propFrontDetail.fillColor = outfitColor(0.87, 0.12, 0.10)
            propFrontDetail.path = flag

            let stars = CGMutablePath()
            stars.addPath(star(
                top + PetPoint(x: fw * 0.24, y: -fh * 0.34), r * 0.11 * pop))
            for (dx, dy, ang) in [
                (0.44, -0.18, -0.4), (0.52, -0.32, -0.1),
                (0.52, -0.48, 0.2), (0.44, -0.60, 0.5),
            ] as [(Double, Double, Double)] {
                stars.addPath(festivalStarPath(
                    top + PetPoint(x: fw * dx, y: fh * dy + wave * 0.3),
                    r * 0.048 * pop, ang))
            }
            propBackDetail.fillColor = outfitColor(1, 0.88, 0.25)
            propBackDetail.path = stars

        case .halloween:
            // Graceful bat wings behind (paired with violet witch hat above; no second pumpkin).
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.0) * 0.12 * sway
                wings.move(to: pt(PetPoint(
                    x: c.x + side * r * 0.45, y: c.y + r * 0.35)))
                wings.addQuadCurve(
                    to: pt(PetPoint(
                        x: c.x + side * r * 1.45 * pop,
                        y: c.y + r * (0.45 + flap))),
                    control: pt(PetPoint(
                        x: c.x + side * r * 1.05, y: c.y + r * 0.78)))
                for k in 0..<2 {
                    let f = Double(k) / 2
                    wings.addQuadCurve(
                        to: pt(PetPoint(
                            x: c.x + side * r * (1.45 - (f + 0.5) * 0.90),
                            y: c.y - r * (0.35 + f * 0.32))),
                        control: pt(PetPoint(
                            x: c.x + side * r * (1.28 - f * 0.80),
                            y: c.y - r * (0.05 + f * 0.30))))
                }
                wings.closeSubpath()
            }
            propBack.fillColor = outfitColor(0.22, 0.12, 0.36, 0.95)
            propBack.strokeColor = outfitColor(0.45, 0.28, 0.68)
            propBack.lineWidth = 1.4
            propBack.path = wings

        case .birthday:
            // Delicate curved party streamers floating subtly behind the cone hat.
            let streamers = CGMutablePath()
            for side in [-1.0, 1.0] {
                var prev: PetPoint?
                for k in 0...14 {
                    let u = Double(k) / 14
                    let p = PetPoint(
                        x: c.x + side * r * (0.85 + u * 0.60)
                            + sin(u * 8 + clock * 3) * 2.5 * sway,
                        y: domeY + r * (0.55 - u * 1.0))
                    if let prev {
                        streamers.move(to: pt(prev))
                        streamers.addLine(to: pt(p))
                    }
                    prev = p
                }
            }
            propBack.strokeColor = outfitColor(0.95, 0.44, 0.66, 0.85)
            propBack.lineWidth = 2.2
            propBack.lineCap = .round
            propBack.path = streamers

        case .children, .midAutumn, .thanksgiving:
            // Owned completely by OutfitFestival / AutumnWinter with zero clutter.
            break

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
