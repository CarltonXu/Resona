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
        // Falling snow + settled snowCap + celebration burst,
        // ported directly from Tako's Christmas.swift (`Yule`):
        // dual-sprite Core Animation CAEmitterLayers (`soft`
        // radial flakes + rotating 6-armed `crystal` flakes,
        // edged in soft blue-grey shadow), 30s slow accumulation
        // along brim / outer cone spine / pompom (`santaSnowCap`),
        // wake-up shake-off snow burst, and celebratory stars/confetti.
        santaPomAt = tip
        configureSantaCellsIfNeeded(radius: r)

        let cap = CGMutablePath()
        for i in 0...7 {
            let f = Double(i) / 7 - 0.5
            let a = f * 1.6
            cap.addPath(ellipse(
                PetPoint(x: baseX + f * r * 1.60 * squeeze,
                         y: hatY + r * (0.26 - abs(f) * 0.15)),
                r * (0.11 - 0.03 * abs(a)), r * 0.075))
        }
        for i in 0...6 {
            let t = 0.30 + Double(i) * 0.09
            let (p, w) = spine(t)
            let (q, _) = spine(min(1, t + 0.02))
            let d = (q - p).unit
            let cand = PetPoint(x: d.y, y: -d.x)
            let topN = cand.y >= 0 ? cand : cand * -1
            cap.addPath(ellipse(
                p + topN * (w + r * 0.01),
                r * (0.10 - 0.008 * Double(i)), r * 0.07))
        }
        cap.addPath(ellipse(
            tip + PetPoint(x: 0, y: r * 0.17),
            r * 0.13, r * 0.07))
        santaSnowCap.shadowRadius = max(0.5, r * 0.03)
        santaSnowCap.path = cap

        let spawnY = min(Double(bounds.height) - 4, domeY + r * 1.55)
        santaSnow.emitterPosition = pt(PetPoint(x: center.x, y: spawnY))
        santaSnow.emitterSize = CGSize(width: r * 3.4, height: 1)

        if isSleeping != santaAsleep {
            updateSantaSleepState(asleep: isSleeping)
        }

        let happyNow = mood.isHappy && !mood.isDizzy
        if happyNow && !santaWasHappy && !state.isHovered
            && !isSleeping && clock - santaBurstAt > 1.0 {
            fireSantaBurst(at: tip, snowOnly: false, size: 1.0)
        }
        santaWasHappy = happyNow
    }

    // MARK: - Tako Yule Emitters & Sprites

    func setupSantaEffects() {
        santaSnowCap.fillColor = outfitColor(0.99, 1, 1, 1)
        santaSnowCap.shadowColor = outfitColor(0.55, 0.65, 0.85, 1)
        santaSnowCap.shadowOpacity = 0.6
        santaSnowCap.shadowOffset = .zero
        santaSnowCap.opacity = 0

        for emitter in [santaSnow, santaBurst] {
            emitter.birthRate = 0
            emitter.renderMode = .unordered
            // Soft blue-grey edge so white snow stays legible
            // over bright or white windows.
            emitter.shadowColor = outfitColor(0.20, 0.30, 0.50, 1)
            emitter.shadowOpacity = 0.45
            emitter.shadowRadius = 1.2
            emitter.shadowOffset = .zero
        }
        santaSnow.emitterShape = .line
        santaBurst.emitterShape = .point
    }

    func clearSantaEffects() {
        santaSnowCap.removeAllAnimations()
        santaSnowCap.path = nil
        santaSnowCap.opacity = 0
        santaSnow.birthRate = 0
        santaBurst.birthRate = 0
        santaAsleep = false
        santaWasHappy = false
    }

    private func updateSantaSleepState(asleep: Bool) {
        santaAsleep = asleep
        let reduceMotion = NSWorkspace.shared
            .accessibilityDisplayShouldReduceMotion
        if asleep {
            santaSnow.beginTime = CACurrentMediaTime()
            santaSnow.birthRate = reduceMotion ? 0 : 1
            let settle = CABasicAnimation(keyPath: "opacity")
            settle.fromValue = 0
            settle.toValue = 1
            settle.duration = 30
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            santaSnowCap.opacity = 1
            santaSnowCap.add(settle, forKey: "settle")
        } else {
            santaSnow.birthRate = 0
            let lying = santaSnowCap.presentation()?.opacity
                ?? santaSnowCap.opacity
            santaSnowCap.removeAnimation(forKey: "settle")
            santaSnowCap.opacity = 0
            guard lying > 0.12 else { return }
            let off = CABasicAnimation(keyPath: "opacity")
            off.fromValue = lying
            off.toValue = 0
            off.duration = 0.25
            santaSnowCap.add(off, forKey: "off")
            santaShakeAt = clock
            let from = santaPomAt.map { petMix($0, center, 0.5) }
                ?? (center + PetPoint(x: 0, y: radius * 0.7))
            fireSantaBurst(at: from, snowOnly: true,
                           size: Double(lying))
        }
    }

    func triggerSantaCelebrateBurst(size: Double = 1.0) {
        guard clock - santaBurstAt > 1.0 else { return }
        let at = santaPomAt ?? (center + PetPoint(
            x: -radius * 0.6, y: radius * 1.3))
        fireSantaBurst(at: at, snowOnly: false, size: size)
    }

    private func fireSantaBurst(at point: PetPoint,
                                snowOnly: Bool,
                                size: Double = 1.0) {
        guard !NSWorkspace.shared
            .accessibilityDisplayShouldReduceMotion else { return }
        configureSantaCellsIfNeeded(radius: radius)
        let s = Float(size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        santaBurst.emitterPosition = pt(point)
        for name in ["gold", "white", "red", "green"] {
            santaBurst.setValue(snowOnly ? Float(0) : Float(70) * s,
                                forKeyPath: "emitterCells.\(name).birthRate")
        }
        santaBurst.setValue(Float(snowOnly ? 140 : 45) * s,
                            forKeyPath: "emitterCells.flake.birthRate")
        santaBurst.seed = UInt32.random(in: 0...UInt32.max)
        santaBurst.beginTime = CACurrentMediaTime()
        santaBurst.birthRate = 1
        CATransaction.commit()
        santaBurstAt = clock
        santaBurstToken += 1
        let token = santaBurstToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            guard let self, self.santaBurstToken == token else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.santaBurst.birthRate = 0
            CATransaction.commit()
        }
    }

    private func configureSantaCellsIfNeeded(radius r: Double) {
        guard abs(santaCellsForRadius - r) > 0.5 else { return }
        santaCellsForRadius = r

        func makeCell(_ name: String, _ image: CGImage?,
                      width: CGFloat, color: NSColor) -> CAEmitterCell {
            let cell = CAEmitterCell()
            cell.name = name
            cell.contents = image
            cell.contentsScale = 2
            cell.scale = width / CGFloat((image?.width ?? 32) / 2)
            cell.scaleRange = cell.scale * 0.3
            cell.color = color.cgColor
            return cell
        }

        // Gentle sleeping snowfall: mostly soft feathered radial
        // flakes plus sparse rotating 6-armed crystals.
        let fall = makeCell("soft", SantaSprites.soft,
                            width: r * 0.16,
                            color: NSColor(white: 1, alpha: 0.95))
        let crystal = makeCell("crystal", SantaSprites.flake,
                               width: r * 0.26,
                               color: NSColor(white: 1, alpha: 0.95))
        for (cell, rate) in [(fall, Float(2.6)), (crystal, Float(0.9))] {
            cell.birthRate = rate
            cell.lifetime = 3.4
            cell.velocity = r * 0.95
            cell.velocityRange = r * 0.3
            cell.emissionLongitude = -.pi / 2
            cell.emissionRange = 0.35
            cell.xAcceleration = r * 0.08
            cell.spin = 0.5
            cell.spinRange = 1.4
            cell.alphaRange = 0.15
            cell.alphaSpeed = -0.27
        }
        santaSnow.emitterCells = [fall, crystal]

        // Pompom burst: gold/white stars, crystals, red/green specks.
        let specs: [(String, CGImage?, CGFloat, NSColor)] = [
            ("gold", SantaSprites.star, r * 0.30, SantaSprites.gold),
            ("white", SantaSprites.star, r * 0.22, .white),
            ("flake", SantaSprites.flake, r * 0.30, .white),
            ("red", SantaSprites.soft, r * 0.16, SantaSprites.red),
            ("green", SantaSprites.soft, r * 0.16, SantaSprites.green),
        ]
        santaBurst.emitterCells = specs.map { name, img, width, color in
            let cell = makeCell(name, img, width: width, color: color)
            cell.birthRate = 0
            cell.lifetime = 1.1
            cell.lifetimeRange = 0.35
            cell.velocity = r * 3.4
            cell.velocityRange = r * 1.2
            cell.emissionLongitude = .pi / 2
            cell.emissionRange = 1.25
            cell.yAcceleration = -r * 7.5
            cell.spin = 2.5
            cell.spinRange = 5
            cell.alphaSpeed = -0.80
            return cell
        }
    }
}

private enum SantaSprites {
    static let red = NSColor(srgbRed: 1, green: 0.30, blue: 0.28, alpha: 1)
    static let green = NSColor(srgbRed: 0.27, green: 0.88, blue: 0.47, alpha: 1)
    static let gold = NSColor(srgbRed: 1, green: 0.77, blue: 0.20, alpha: 1)

    static func picture(_ side: Int,
                        _ draw: (CGContext, CGFloat) -> Void) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        draw(ctx, CGFloat(side))
        return ctx.makeImage()
    }

    /// Six-armed branching crystal snowflake (48x48 @2x).
    static let flake: CGImage? = picture(48) { g, s in
        g.translateBy(x: s / 2, y: s / 2)
        g.setStrokeColor(NSColor.white.cgColor)
        g.setLineCap(.round)
        g.setLineWidth(s * 0.075)
        for k in 0..<6 {
            g.saveGState()
            g.rotate(by: CGFloat(k) * .pi / 3)
            g.move(to: .zero)
            g.addLine(to: CGPoint(x: 0, y: s * 0.44))
            for (at, length) in [(0.22, 0.12), (0.33, 0.08)]
                as [(CGFloat, CGFloat)] {
                g.move(to: CGPoint(x: 0, y: s * at))
                g.addLine(to: CGPoint(x: -s * length, y: s * (at + length)))
                g.move(to: CGPoint(x: 0, y: s * at))
                g.addLine(to: CGPoint(x: s * length, y: s * (at + length)))
            }
            g.strokePath()
            g.restoreGState()
        }
        g.setFillColor(NSColor.white.cgColor)
        g.fillEllipse(in: CGRect(x: -s * 0.08, y: -s * 0.08,
                                 width: s * 0.16, height: s * 0.16))
    }

    /// Feathered radial snow speck (32x32 @2x).
    static let soft: CGImage? = picture(32) { g, s in
        let colors = [
            NSColor(white: 1, alpha: 1).cgColor,
            NSColor(white: 1, alpha: 0.85).cgColor,
            NSColor(white: 1, alpha: 0).cgColor,
        ] as CFArray
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: colors, locations: [0, 0.45, 1])!
        let center = CGPoint(x: s / 2, y: s / 2)
        g.drawRadialGradient(gradient,
                             startCenter: center, startRadius: 0,
                             endCenter: center, endRadius: s / 2,
                             options: [])
    }

    /// Plump five-pointed celebration star (48x48 @2x).
    static let star: CGImage? = picture(48) { g, s in
        let p = CGMutablePath()
        for k in 0..<10 {
            let a = CGFloat(k) * .pi / 5 + .pi / 2
            let d = (k % 2 == 0 ? 0.47 : 0.21) * s
            let q = CGPoint(x: s / 2 + cos(a) * d,
                            y: s / 2 + sin(a) * d)
            if k == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        g.addPath(p)
        g.setFillColor(NSColor.white.cgColor)
        g.setStrokeColor(NSColor.white.cgColor)
        g.setLineWidth(s * 0.06)
        g.setLineJoin(.round)
        g.drawPath(using: .fillStroke)
    }
}
