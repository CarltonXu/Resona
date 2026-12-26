// GooPetView+Outfits.swift — outfit dispatch, corgi outfit, outfit stepping.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    /// Wardrobe following the skin, redrawn 2026-12-24 at
    /// Tako fidelity (Carlton: form and motion copy Tako,
    /// colour may stay Resona; a festival outfit that cannot
    /// be drawn this finely is deleted, not kept crude).
    /// Every piece rides the dome/body centre, so squash,
    /// breath, lean and the attached side-turn carry it;
    /// puddle/sleep flatten and tilt it. Tako's three:
    /// corgi hood with spring ears that say the mood, cream
    /// ruff + narrow blaze, stitch seam, tongue when pleased;
    /// Santa velvet bent-spine hat with sheen/shade/creases,
    /// fur-puff brim and pom, swinging gold bell, knitted
    /// scarf with knot, two lagging tails and fringe, fairy
    /// lights twinkling/chasing, snow settling while asleep;
    /// whale girl black forked tail lifting/wagging by mood
    /// behind the goo, lace apron with the little blue whale,
    /// spout, splash crown and drops, hearts/bubbles. The
    /// whale pieces are redrawn procedurally at Tako's
    /// placement/scale (apron low on the front, tail low on
    /// the back) rather than bundling Tako's art files.
    /// Entrances: PetOutfitEntrance (whale splash -> apron
    /// pop -> tail spring -> spout -> celebrate; corgi
    /// ear-flap wiggle; Santa hat drop + star puff; festival
    /// pop with motif particles). Festival outfits each get
    /// their own construction below — no shared cap+motif.
    func drawOutfit(bodyPath: CGPath, skinPoints: [PetPoint]) {
        for layer in [outfitBack, propBack, propBackDetail,
                      propFront, propFrontDetail, waterLayer,
                      earL, earR, earInnerL,
                      earInnerR, hood, hatCone, hatBrim, hatPom,
                      bell, scarf, scarfTail, scarfStripe, apron,
                      apronMark, spout, detailA, detailB,
                      detailC, splashLayer, tongueLayer,
                      particleLayer] + lightLayers {
            layer.path = nil
            layer.strokeColor = nil
            layer.fillColor = nil
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.opacity = 1
            layer.lineDashPattern = nil
            layer.setAffineTransform(.identity)
        }
        outfitText.isHidden = true
        if state.outfit != .santa {
            clearSantaEffects()
        }
        if state.outfit != .corgi {
            clearCorgiEffects()
        }
        if state.outfit != .whale {
            clearWhaleEffects()
        }
        guard let outfit = state.outfit else { return }
        let c = center, r = radius
        let squashY = state.squash * (mood.isPuddle ? 0.55 : 1)
        let tilt = PetOutfitPolicy.tilt(turn: turn,
                                        leanX: leanCurrent.x,
                                        sleeping: isSleeping)
        let squeeze = petClamp(cos(turn), 0.72, 1)
        let baseX = c.x + turn * r * 0.30
        let domeY = c.y + r * 0.78 * squashY
        let elapsed = clock - dressAt
        func color(_ red: Double, _ green: Double,
                   _ blue: Double, _ alpha: Double = 1) -> CGColor {
            NSColor(srgbRed: red, green: green, blue: blue,
                    alpha: alpha).cgColor
        }
        func disc(_ layer: CAShapeLayer, _ x: Double, _ y: Double,
                  _ rx: Double, _ ry: Double, _ fill: CGColor) {
            layer.fillColor = fill
            layer.path = ellipse(PetPoint(x: x, y: y), rx, ry)
        }
        // Splash crown + drops ride above every outfit piece
        // (whale entrance/landing); drawn last in the whale
        // case and here for safety when she is mid-splash.
        func drawSplash() {
            // Tako water, not a solid crown: expanding ripple
            // rings on the surface, thin crown arcs rising and
            // falling back, and separate drops thrown to both
            // sides under gravity (throwWaterDrops/stepOutfit).
            let ripples = CGMutablePath()
            let arcs = CGMutablePath()
            for event in splashEvents {
                let elapsed = clock - event.start
                guard let shape = PetOutfitEntrance.splash(
                    elapsed: elapsed) else { continue }
                let w = event.widthRadii * r
                let baseY = groundY + 2
                for i in 0..<3 {
                    guard let ring = PetWhaleWater.ripple(
                        index: i, elapsed: elapsed) else { continue }
                    ripples.addPath(ellipse(
                        PetPoint(x: c.x, y: baseY),
                        w * 0.5 * ring.scale,
                        r * 0.13 * ring.scale + 1))
                }
                // Crown: 7 thin arcs, taller in the middle,
                // tips curling outward as they fall.
                for i in 0..<7 {
                    let f = Double(i) / 6 - 0.5
                    let x = c.x + f * w * 0.82 * shape.width
                    let h = r * 0.95 * shape.height
                        * (1 - abs(f) * 0.85)
                    arcs.move(to: pt(PetPoint(x: x, y: baseY)))
                    arcs.addQuadCurve(
                        to: pt(PetPoint(
                            x: x + f * r * 0.55,
                            y: baseY + h * 0.72)),
                        control: pt(PetPoint(
                            x: x + f * r * 0.12,
                            y: baseY + h)))
                }
                splashLayer.opacity = Float(shape.opacity)
            }
            waterLayer.fillColor = nil
            waterLayer.strokeColor = color(0.35, 0.75, 1, 0.75)
            waterLayer.lineWidth = 1.6
            waterLayer.lineCap = .round
            waterLayer.path = ripples.isEmpty ? nil : ripples
            let drops = CGMutablePath()
            for drop in waterDrops {
                // Teardrop stretched along velocity.
                let stretch = petClamp(
                    hypot(drop.v.x, drop.v.y) / (r * 5), 0.7, 1.8)
                drops.addPath(ellipse(
                    drop.p, drop.r * 0.75,
                    drop.r * stretch))
                drops.addPath(ellipse(
                    drop.p + PetPoint(x: -drop.r * 0.25,
                                      y: drop.r * 0.35),
                    drop.r * 0.28, drop.r * 0.28))
            }
            arcs.addPath(drops)
            if !arcs.isEmpty {
                splashLayer.fillColor = color(0.55, 0.88, 1, 0.92)
                splashLayer.strokeColor = color(0.25, 0.65, 1, 0.9)
                splashLayer.lineWidth = 2.2
                splashLayer.lineCap = .round
                splashLayer.path = arcs
            }
        }
        switch outfit {
        case .corgi:
            drawCorgi(bodyPath: bodyPath, skinPoints: skinPoints,
                      baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
        case .santa:
            drawSanta(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
        case .whale:
            drawWhale(bodyPath: bodyPath, skinPoints: skinPoints,
                      baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
            drawWhaleSplash()
        default:
            drawFestivalOutfit(outfit, baseX: baseX, domeY: domeY,
                               squeeze: squeeze, squashY: squashY,
                               tilt: tilt, elapsed: elapsed)
            drawFestivalProps(outfit, baseX: baseX, domeY: domeY,
                              squeeze: squeeze, squashY: squashY,
                              elapsed: elapsed)
        }
        _ = disc
        _ = color
        _ = drawSplash
    }

    func outfitColor(_ red: Double, _ green: Double,
                             _ blue: Double,
                             _ alpha: Double = 1) -> CGColor {
        NSColor(srgbRed: red, green: green, blue: blue,
                alpha: alpha).cgColor
    }

    func smoothClosedPoints(_ points: [PetPoint]) -> CGPath {
        let path = CGMutablePath(), n = points.count
        guard n > 2 else { return path }
        path.move(to: pt(petMix(points[n - 1], points[0], 0.5)))
        for i in 0..<n {
            path.addQuadCurve(
                to: pt(petMix(points[i], points[(i + 1) % n], 0.5)),
                control: pt(points[i]))
        }
        path.closeSubpath()
        return path
    }

    func setupCorgiStyleLayers() {
        let primary = NSColor(srgbRed: 0.91, green: 0.60, blue: 0.29, alpha: 1)
        let topTint = primary.blended(withFraction: 0.14,
            of: NSColor(srgbRed: 1, green: 0.90, blue: 0.70, alpha: 1)) ?? primary
        let bottomTint = primary.blended(withFraction: 0.10,
            of: NSColor(srgbRed: 0.55, green: 0.25, blue: 0.08, alpha: 1)) ?? primary
        corgiHood.colors = [topTint.cgColor, primary.cgColor, bottomTint.cgColor]
        corgiHood.locations = [0, 0.45, 1]
        corgiHood.startPoint = CGPoint(x: 0.5, y: 1)
        corgiHood.endPoint = CGPoint(x: 0.5, y: 0)
        corgiHood.isHidden = true
        corgiFur.isHidden = true

        let ink = NSColor(srgbRed: 0.055, green: 0.055, blue: 0.06, alpha: 1).cgColor
        for ear in [corgiEarL, corgiEarR] {
            ear.fillColor = primary.cgColor
            ear.strokeColor = ink
            ear.lineJoin = .round
        }
        for inner in [corgiEarInnerL, corgiEarInnerR] {
            inner.fillColor = outfitColor(0.99, 0.76, 0.72)
        }
        corgiFold.fillColor = (primary.blended(withFraction: 0.30, of: .black)?
            .withAlphaComponent(0.55) ?? primary).cgColor
        corgiStitch.fillColor = (primary.blended(withFraction: 0.38, of: .black)?
            .withAlphaComponent(0.50) ?? primary).cgColor
        corgiTrim.fillColor = outfitColor(1, 0.97, 0.91)
    }

    func clearCorgiEffects() {
        corgiHood.isHidden = true
        corgiFur.isHidden = true
        for layer in [corgiEarL, corgiEarR, corgiEarInnerL,
                      corgiEarInnerR, corgiHoodMask, corgiFurMask,
                      corgiFold, corgiStitch, corgiTrim] {
            layer.path = nil
        }
    }

    private func ensureCorgiFurPattern(_ r: Double) {
        guard abs(corgiFurForRadius - r) > 0.5 else { return }
        corgiFurForRadius = r
        let side = max(24, r * 2.4)
        var random = SystemRandomNumberGenerator()
        let tile = NSImage(size: NSSize(width: side, height: side),
                           flipped: false) { _ in
            for _ in 0..<Int(side * side / 3) {
                let p = CGPoint(
                    x: Double.random(in: 0..<side, using: &random),
                    y: Double.random(in: 0..<side, using: &random))
                let a = Double.random(in: -0.4...0.4, using: &random)
                    - .pi / 2
                let length = Double.random(in: 0.025...0.06,
                                           using: &random) * r
                let strand = NSBezierPath()
                strand.move(to: p)
                strand.line(to: CGPoint(x: Double(p.x) + cos(a) * length,
                                        y: Double(p.y) + sin(a) * length))
                strand.lineWidth = max(0.4, r * 0.014)
                strand.lineCapStyle = .round
                (Bool.random(using: &random)
                    ? NSColor(srgbRed: 1, green: 0.95, blue: 0.85,
                              alpha: 0.12)
                    : NSColor(srgbRed: 0.45, green: 0.20, blue: 0.05,
                              alpha: 0.07)).setStroke()
                strand.stroke()
            }
            return true
        }
        corgiFur.backgroundColor = NSColor(patternImage: tile).cgColor
    }

    /// 1:1 Tako Corgi hood: ears tucked behind the goo skin with
    /// plump organic cubic contours; fur hood cut directly from
    /// the live body skin minus the face; subtle plush fur grain
    /// + gradient; 96-point scalloped cream ruff + forehead
    /// blaze + clipped fold shadow & stitch seam; wet gloss
    /// hidden and eyelids clipped inside face; panting tongue
    /// anchored at real mouth position.
    private func drawCorgi(bodyPath: CGPath, skinPoints: [PetPoint],
                           baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        gloss.path = nil   // fur never wears liquid goo gloss

        func rotate(_ p: PetPoint, _ a: Double) -> PetPoint {
            PetPoint(x: p.x * cos(a) - p.y * sin(a),
                     y: p.x * sin(a) + p.y * cos(a))
        }
        func cubic(_ a: PetPoint, _ b: PetPoint,
                   _ c2: PetPoint, _ d2: PetPoint,
                   _ s: Double) -> PetPoint {
            let u = 1 - s
            return a * (u * u * u) + b * (3 * u * u * s)
                + c2 * (3 * u * s * s) + d2 * (s * s * s)
        }
        func onFront(_ p: PetPoint) -> PetPoint {
            let q = (p - c) * (1 / r)
            return PetPoint(
                x: c.x + PetFaceTurn.turned(x: q.x, y: q.y,
                                            turn: turn).x * r,
                y: p.y)
        }

        let n = GooSkin.count
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0)
        let inkWidth = max(0.8, r * 0.045)

        // Ears behind the goo: upper-left (10) and upper-right (4)
        // in y-up skin indexing, root hidden inside body.
        for (index, sideSign, earLayer, innerLayer, skinIndex) in [
            (0, -1.0, corgiEarL, corgiEarInnerL, 10),
            (1, 1.0, corgiEarR, corgiEarInnerR, 4),
        ] {
            let at = skinPoints[(skinIndex % n + n) % n]
            let root = petMix(c, at, 0.72)
            let d = rotate((at - c).unit, -earSplay[index])
            let innerAcross = PetPoint(x: -d.y, y: d.x) * sideSign
            let long = corgiEarLen[index] * pop
            func P(_ along: Double, _ sideAmt: Double) -> PetPoint {
                root + d * (along * r * long)
                    - innerAcross * (sideAmt * r)
            }
            var edge: [PetPoint] = []
            for s in stride(from: 0.0, through: 1.0, by: 1.0 / 14) {
                edge.append(cubic(P(0, -0.46), P(0.44, -0.50),
                                  P(0.90, -0.30), P(1.04, -0.08), s))
            }
            for s in stride(from: 1.0 / 8, through: 1.0, by: 1.0 / 8) {
                edge.append(cubic(P(1.04, -0.08), P(1.12, 0.02),
                                  P(1.08, 0.12), P(0.98, 0.16), s))
            }
            for s in stride(from: 1.0 / 14, through: 1.0, by: 1.0 / 14) {
                edge.append(cubic(P(0.98, 0.16), P(0.82, 0.38),
                                  P(0.40, 0.48), P(0, 0.42), s))
            }
            let middlePt = P(0.5, 0)
            let soft = edge.enumerated().map { i, p in
                p + (p - middlePt).unit * (r * 0.012 * sin(Double(i) * 1.3))
            }
            earLayer.lineWidth = inkWidth
            earLayer.path = smoothClosedPoints(soft)

            let inner = CGMutablePath()
            inner.move(to: pt(P(0.22, -0.20)))
            inner.addCurve(to: pt(P(0.90, 0.0)),
                           control1: pt(P(0.50, -0.24)),
                           control2: pt(P(0.80, -0.10)))
            inner.addCurve(to: pt(P(0.24, 0.28)),
                           control1: pt(P(0.80, 0.24)),
                           control2: pt(P(0.46, 0.32)))
            inner.closeSubpath()
            innerLayer.path = inner
        }

        // Skin-cut hood: follows squash/stretch/jelly deform cleanly.
        let eye = eyeCenter
        let q = (eye + PetPoint(x: 0, y: -r * 0.5) - c) * (1 / r)
        let turnedMid = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn)
        let middle = PetPoint(x: c.x + turnedMid.x * r,
                              y: eye.y - r * 0.5)
        let rx = r * 0.80 * (0.75 + 0.25 * cos(turn))
        let ry = r * 1.02
        let face = ellipse(middle, rx, ry)
        let strokeSkin = bodyPath.copy(
            strokingWithWidth: inkWidth * 2, lineCap: .round,
            lineJoin: .round, miterLimit: 1)
        let within = bodyPath.subtracting(strokeSkin)
        let hoodPath = within.subtracting(face)
        let box = bodyPath.boundingBoxOfPath.insetBy(dx: -1, dy: -1)
        corgiHood.frame = box
        corgiFur.frame = box
        var home = CGAffineTransform(translationX: -box.minX,
                                     y: -box.minY)
        corgiHoodMask.path = hoodPath.copy(using: &home)
        ensureCorgiFurPattern(r)
        corgiFurMask.path = corgiHoodMask.path
        corgiHood.isHidden = false
        corgiFur.isHidden = false

        // Heavy eyelids stay strictly inside the face opening.
        if let lid = lidL.path { lidL.path = lid.intersection(face) }
        if let lid = lidR.path { lidR.path = lid.intersection(face) }

        // Scalloped 96-point cream ruff (deepest over brow, fading
        // down cheeks) + delicate forehead blaze + clipped fold/stitch.
        let ruffMiddle = middle + PetPoint(x: 0, y: r * 0.09)
        var puffs: [PetPoint] = []
        for i in 0..<96 {
            let a = Double(i) / 96 * 2 * .pi
            let fluff = r * 0.018 * abs(sin(Double(i) / 96 * .pi * 20))
            puffs.append(ruffMiddle + PetPoint(
                x: cos(a) * (rx + r * 0.05 + fluff),
                y: sin(a) * (ry + r * 0.06 + fluff)))
        }
        let ruffOut = smoothClosedPoints(puffs)

        let topBlaze = onFront(eye + PetPoint(x: 0, y: r * 0.90))
        let browBase = middle.y + ry + r * 0.06
        let blaze = CGMutablePath()
        blaze.move(to: pt(topBlaze + PetPoint(x: -r * 0.035, y: 0)))
        blaze.addQuadCurve(
            to: pt(topBlaze + PetPoint(x: r * 0.035, y: 0)),
            control: pt(topBlaze + PetPoint(x: 0, y: r * 0.04)))
        blaze.addCurve(
            to: pt(PetPoint(x: middle.x + r * 0.14, y: browBase)),
            control1: pt(topBlaze + PetPoint(x: r * 0.05, y: -r * 0.12)),
            control2: pt(PetPoint(x: middle.x + r * 0.07,
                                  y: browBase + r * 0.04)))
        blaze.addLine(to: pt(PetPoint(x: middle.x - r * 0.14, y: browBase)))
        blaze.addCurve(
            to: pt(topBlaze + PetPoint(x: -r * 0.035, y: 0)),
            control1: pt(PetPoint(x: middle.x - r * 0.07,
                                  y: browBase + r * 0.04)),
            control2: pt(topBlaze + PetPoint(x: -r * 0.05, y: -r * 0.12)))
        blaze.closeSubpath()

        let ruff = ruffOut.subtracting(face).union(blaze)
            .intersection(within)
        corgiTrim.path = ruff
        corgiFold.path = ruffOut.copy(
            strokingWithWidth: max(0.6, r * 0.05),
            lineCap: .round, lineJoin: .round, miterLimit: 1)
            .intersection(hoodPath)
        let dashedSeam = ellipse(ruffMiddle, rx + r * 0.19, ry + r * 0.20)
            .copy(dashingWithPhase: 0, lengths: [r * 0.07, r * 0.06])
            .copy(strokingWithWidth: max(0.5, r * 0.028),
                  lineCap: .round, lineJoin: .round, miterLimit: 1)
        corgiStitch.path = dashedSeam.intersection(hoodPath)

        // Rosy plush cheeks.
        if !isSleeping {
            let cheeks = CGMutablePath()
            for side in [-1.0, 1.0] {
                cheeks.addPath(ellipse(
                    mouthCenter + PetPoint(x: side * r * 0.44 * squeeze,
                                           y: -r * 0.13),
                    r * 0.11, r * 0.06))
            }
            detailC.fillColor = outfitColor(1, 0.60, 0.68, 0.75)
            detailC.shadowColor = outfitColor(1, 0.55, 0.65)
            detailC.shadowRadius = max(1, r * 0.07)
            detailC.shadowOpacity = 0.85
            detailC.path = cheeks
        }

        // Panting tongue anchored cleanly at real mouth position.
        let panting = (mood.isHappy || isCrawling || state.isThinking
            || state.isWatching)
            && !isSleeping && !mood.isDizzy && !mood.isOops
            && !mood.isGuilty && !mood.isYawning && !mood.isPuddle
        if panting {
            let m = mouthCenter
            let hang = r * (0.30 + 0.03 * sin(clock * 14))
            let tongue = CGMutablePath()
            tongue.move(to: pt(m + PetPoint(x: -r * 0.11, y: -r * 0.05)))
            tongue.addLine(to: pt(m + PetPoint(x: -r * 0.11,
                                               y: -hang + r * 0.09)))
            tongue.addCurve(
                to: pt(m + PetPoint(x: r * 0.11, y: -hang + r * 0.09)),
                control1: pt(m + PetPoint(x: -r * 0.11,
                                          y: -hang - r * 0.06)),
                control2: pt(m + PetPoint(x: r * 0.11,
                                          y: -hang - r * 0.06)))
            tongue.addLine(to: pt(m + PetPoint(x: r * 0.11, y: -r * 0.05)))
            tongue.closeSubpath()
            tongueLayer.fillColor = outfitColor(0.94, 0.46, 0.54)
            tongueLayer.path = tongue

            let crease = CGMutablePath()
            crease.move(to: pt(m + PetPoint(x: 0, y: -r * 0.10)))
            crease.addLine(to: pt(m + PetPoint(x: 0, y: -hang + r * 0.10)))
            propFrontDetail.strokeColor = outfitColor(0.78, 0.30, 0.39)
            propFrontDetail.lineWidth = max(0.5, r * 0.025)
            propFrontDetail.lineCap = .round
            propFrontDetail.path = crease
        }
    }

    /// Loose-part springs and entrance beats (Tako Costume /
    /// Yule / Whale): ears, hat tip, tail lift, water drops.
    func stepOutfit(dt: Double) {
        func spring(_ x: inout Double, _ v: inout Double,
                    goal: Double, k: Double, damping: Double) {
            let steps = max(1, Int((dt * 240).rounded(.up)))
            let h = dt / Double(steps)
            for _ in 0..<steps {
                v += ((goal - x) * k - v * damping) * h
                x += v * h
            }
        }
        // Corgi ears say the mood (Tako drawCorgi): droop in
        // sleep, pressed flat back when caught/sorry, flap when
        // pleased, perked/dish-swivelling when hovering/listening,
        // asymmetric head-tilt when thinking, dreamy twitches.
        let petted = state.isHovered && !isDragged
        let scared = mood.isGuilty
        var splay = 0.1
        var lenGoal = 1.0
        if isSleeping { splay = 1.05 }
        else if scared { splay = 1.15; lenGoal = 0.78 }
        else if petted || isDragged { splay = 0.85 }
        else if mood.isOops { splay = 0.8; lenGoal = 0.90 }
        else if localPop > 0.3 { splay = -0.1 }
        else if state.isRecording { splay = -0.05 }
        else if mood.isHappy { splay = 0.3 + 0.28 * sin(clock * 16) }
        let flop = state.isThinking ? 0.55 : 0.0
        let velX = Double(state.velocity.width)
        let velY = Double(state.velocity.height)
        let accelY = dt > 0 ? (velY - lastVelocity.y) / dt : 0
        let earLag = petClamp(-velX / 700, -0.7, 0.7)
            + (mood.isDizzy ? sin(clock * 9) * 0.35 : 0)
        corgiNextTwitch -= dt
        let twitch = corgiNextTwitch < 0 ? Int.random(in: 0..<2) : -1
        if twitch >= 0 {
            corgiNextTwitch = isSleeping ? Double.random(in: 3...8)
                : Double.random(in: 2.5...7)
        }
        for e in 0..<2 {
            let side: Double = e == 0 ? -1 : 1
            if abs(accelY) > 3000 {
                earSplayV[e] += side * min(abs(accelY), 30000) * 0.00012
            }
            if e == twitch {
                earSplayV[e] += side * (isSleeping ? -4 : 7)
            }
            var own = e == 1 ? flop : 0
            if state.isHovered && !scared && !isSleeping
                && (state.cursorOffset.width > 0) == (e == 1) {
                own -= side * 0.18
            }
            if state.isRecording {
                own += side * 0.3 * sin(clock * 2.2 + Double(e) * .pi)
            }
            spring(&earSplay[e], &earSplayV[e],
                   goal: side * splay + earLag + own,
                   k: 240, damping: 10)
            corgiEarLen[e] += (lenGoal - corgiEarLen[e]) * min(1, dt * 12)
        }
        // Santa: bend/swing/bell/scarf separate springs
        // (Tako Christmas.swift constants), driven by body
        // velocity + vertical jolt so dragging lags the tip,
        // rings the bell on its own phase, streams scarf.
        let vel = PetPoint(x: velX, y: velY)
        let jolt = PetSantaPhysics.joltImpulse(
            accelerationY: accelY)
        santaBendV += jolt.bend
        bellSwingV += jolt.bell
        spring(&santaBend, &santaBendV,
               goal: PetSantaPhysics.bendGoal(
                   sleeping: isSleeping,
                   sorry: mood.isGuilty || mood.isOops,
                   pop: localPop, happy: mood.isHappy,
                   grabbed: isDragged),
               k: 120, damping: 7.5)
        spring(&hatSwing, &hatSwingV,
               goal: PetSantaPhysics.swingGoal(
                   velocityX: vel.x,
                   thinking: state.isThinking,
                   listening: state.isRecording,
                   working: state.isWatching, clock: clock),
               k: 150, damping: 7)
        spring(&bellSwing, &bellSwingV,
               goal: PetSantaPhysics.bellGoal(
                   swing: hatSwing, velocityX: vel.x),
               k: 240, damping: 4.5)
        spring(&scarfSwing, &scarfSwingV,
               goal: PetSantaPhysics.scarfGoal(
                   velocityX: vel.x, velocityY: vel.y),
               k: 110, damping: 6)
        lastVelocity = vel
        // Whale tail lift/wag by mood (Tako whaleTail).
        var lift = 0.0, wagSpeed = 2.4
        if isSleeping { lift = -0.45; wagSpeed = 1 }
        else if mood.isGuilty { lift = -0.7; wagSpeed = 20 }
        else if isDragged { lift = -0.5; wagSpeed = 9 }
        else if mood.isDizzy { lift = -0.2; wagSpeed = 5 }
        else if petted { lift = 0.25; wagSpeed = 18 }
        else if mood.isHappy { lift = 0.2; wagSpeed = 12 }
        else if mood.isOops { lift = -0.45; wagSpeed = 2 }
        else if state.isThinking { lift = 0.15; wagSpeed = 1.4 }
        else if state.isWatching { lift = 0.3; wagSpeed = 3 }
        else if isCrawling { lift = 0.1; wagSpeed = 4.5 }
        spring(&tailLift, &tailLiftV, goal: lift, k: 200,
               damping: 12)
        wagPhase += wagSpeed * dt
        // Water drops fall and die at the ground/body.
        for i in waterDrops.indices.reversed() {
            waterDrops[i].life -= dt
            waterDrops[i].v.y -= radius * 26 * dt
            waterDrops[i].p = waterDrops[i].p
                + waterDrops[i].v * dt
            if waterDrops[i].life <= 0
                || waterDrops[i].p.y < groundY {
                waterDrops.remove(at: i)
            }
        }
        // Whale bubbles float gently and expand.
        for i in whaleBubbles.indices.reversed() {
            whaleBubbles[i].life -= dt
            let wobble = sin(clock * 5 + Double(i)) * 0.18 * radius
            whaleBubbles[i].p = whaleBubbles[i].p + PetPoint(
                x: whaleBubbles[i].v.x + wobble,
                y: whaleBubbles[i].v.y) * dt
            whaleBubbles[i].r += (whaleBubbles[i].full - whaleBubbles[i].r)
                * min(1, dt * 2.5)
            if whaleBubbles[i].life <= 0 {
                whaleBubbles.remove(at: i)
            }
        }
        if whaleBubbles.count > 6 {
            whaleBubbles.removeFirst(whaleBubbles.count - 6)
        }
        whaleHearts.removeAll { clock - $0.start > 1.3 }
        splashEvents.removeAll { clock - $0.start > 0.8 }
        // Entrance beats.
        guard let outfit = state.outfit else { return }
        let elapsed = clock - dressAt
        func beat(_ index: Int, at: Double, _ fire: () -> Void) {
            if elapsed >= at, !entranceBeatsFired.contains(index) {
                entranceBeatsFired.insert(index)
                fire()
            }
        }
        switch outfit {
        case .whale:
            beat(1, at: PetOutfitEntrance.whaleApronAt) {
                self.skin?.kickAll(
                    strength: 32,
                    phase: Double.random(in: 0...6.28))
            }
            beat(2, at: PetOutfitEntrance.whaleTailAt) {
                self.skin?.kickAll(
                    strength: 32,
                    phase: Double.random(in: 0...6.28))
            }
            beat(3, at: PetOutfitEntrance.whaleSpoutAt) {
                self.spoutAt = self.clock
                self.spoutPower = 1
                self.skin?.kickAll(
                    strength: 40,
                    phase: Double.random(in: 0...6.28))
            }
            beat(4, at: PetOutfitEntrance.whaleCelebrateAt) {
                self.mood.celebrate()
                if self.behaviourIsResting,
                   !self.state.isRecording {
                    self.startHop(velocity: 210)
                }
            }
        case .corgi:
            beat(1, at: 0.5) {
                self.earSplayV = [6, -6]
                self.mood.celebrate()
            }
            beat(2, at: 1.0) {
                if self.behaviourIsResting,
                   !self.state.isRecording,
                   !self.state.isWatching {
                    self.startHop(velocity: 230)
                }
            }
        case .santa:
            beat(1, at: 0.45) {
                self.hatSwingV -= 8
                self.mood.celebrate()
                if !self.isSleeping {
                    self.triggerSantaCelebrateBurst(size: 1.3)
                }
            }
        default:
            beat(1, at: 0.4) { self.mood.celebrate() }
        }
        // Pleased whale spouts (not while petted — Tako).
        if outfit == .whale, mood.isHappy, !petted,
           clock - spoutAt > 2 {
            spoutAt = clock
            spoutPower = 0.8
        }
    }
}
