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
    func drawOutfit() {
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
            drawCorgi(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
        case .santa:
            drawSanta(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
        case .whale:
            drawWhale(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
            drawSplash()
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
    }

    func outfitColor(_ red: Double, _ green: Double,
                             _ blue: Double,
                             _ alpha: Double = 1) -> CGColor {
        NSColor(srgbRed: red, green: green, blue: blue,
                alpha: alpha).cgColor
    }

    /// Corgi hood after Tako's drawCorgi: huge ears set wide,
    /// spring splay by mood, golden fur hood cut over the
    /// crown, cream ruff round the face, narrow blaze, stitch
    /// seam, rosy cheeks, tongue out when pleased.
    private func drawCorgi(baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let orange = outfitColor(0.91, 0.60, 0.29)
        let orangeDark = outfitColor(0.72, 0.42, 0.16)
        let pink = outfitColor(0.99, 0.76, 0.72)
        let cream = outfitColor(1, 0.97, 0.91)
        let ink = outfitColor(0.16, 0.10, 0.05)
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0)
        // Ears first (behind the hood edge): plump, rounded
        // tips, soft lumpy fur edge, pink inner set inward.
        for (index, side, ear, inner) in
            [(0, -1.0, earL, earInnerL), (1, 1.0, earR, earInnerR)] {
            let earSqueeze = PetFaceTurn.turned(
                x: side * 0.62, y: 0, turn: turn).squeeze
            let rootX = baseX + side * r * 0.58 * squeeze
            let rootY = domeY + r * 0.22 * squashY
            let angle = earSplay[index] + tilt * 0.5
            let dir = PetPoint(x: sin(angle) * side * -1
                                   + side * 0.35,
                               y: cos(angle)).unit
            let across = PetPoint(x: -dir.y, y: dir.x)
            let len = r * 1.02 * pop * (0.85 + 0.15 * squashY)
            let wid = r * 0.46 * earSqueeze
            func P(_ along: Double, _ sideOff: Double) -> PetPoint {
                PetPoint(x: rootX, y: rootY)
                    + dir * (along * len)
                    + across * (sideOff * wid * side)
            }
            let path = CGMutablePath()
            path.move(to: pt(P(0, -0.95)))
            path.addCurve(to: pt(P(0.92, -0.18)),
                          control1: pt(P(0.42, -1.05)),
                          control2: pt(P(0.88, -0.62)))
            path.addCurve(to: pt(P(1.0, 0.10)),
                          control1: pt(P(1.10, -0.02)),
                          control2: pt(P(1.06, 0.10)))
            path.addCurve(to: pt(P(0, 0.88)),
                          control1: pt(P(0.80, 0.78)),
                          control2: pt(P(0.38, 0.98)))
            path.closeSubpath()
            ear.fillColor = orange
            ear.strokeColor = ink
            ear.lineWidth = 1.2
            ear.lineJoin = .round
            ear.path = path
            let innerPath = CGMutablePath()
            innerPath.move(to: pt(P(0.20, -0.42)))
            innerPath.addCurve(to: pt(P(0.88, 0.0)),
                               control1: pt(P(0.50, -0.50)),
                               control2: pt(P(0.80, -0.20)))
            innerPath.addCurve(to: pt(P(0.22, 0.55)),
                               control1: pt(P(0.78, 0.48)),
                               control2: pt(P(0.44, 0.64)))
            innerPath.closeSubpath()
            inner.fillColor = pink
            inner.path = innerPath
        }
        // Hood over the crown, thinning to the cheeks.
        let hw = r * 1.04 * squeeze
        let cap = CGMutablePath()
        cap.move(to: pt(PetPoint(x: baseX - hw, y: domeY - r * 0.34)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX + hw, y: domeY - r * 0.34)),
            control: pt(PetPoint(
                x: baseX + sin(tilt) * r * 0.35,
                y: domeY + r * 1.38 * squashY * pop)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX - hw, y: domeY - r * 0.34)),
            control: pt(PetPoint(x: baseX, y: domeY + r * 0.28)))
        cap.closeSubpath()
        hood.fillColor = orange
        hood.path = cap
        // Fur shading: deeper orange low on both cheeks,
        // short strand strokes over the crown.
        let shade = CGMutablePath()
        for side in [-1.0, 1.0] {
            shade.addPath(ellipse(
                PetPoint(x: baseX + side * hw * 0.78,
                         y: domeY - r * 0.05),
                r * 0.26 * squeeze, r * 0.34 * squashY))
        }
        detailA.fillColor = orangeDark.copy(alpha: 0.35)
        detailA.path = shade
        let strands = CGMutablePath()
        for i in 0..<26 {
            let f = Double(i) / 25 - 0.5
            let x = baseX + f * hw * 1.7
            let y = domeY + r * (0.52 - abs(f) * 0.55) * squashY
            strands.move(to: pt(PetPoint(x: x, y: y)))
            strands.addLine(to: pt(PetPoint(
                x: x + sin(Double(i) * 2.7) * 1.6, y: y - r * 0.10)))
        }
        detailB.strokeColor = outfitColor(0.55, 0.30, 0.08, 0.35)
        detailB.lineWidth = 1
        detailB.lineCap = .round
        detailB.path = strands
        // Cream ruff: scalloped puffs round the face opening,
        // deepest over the brow; narrow blaze up the forehead.
        let ruff = CGMutablePath()
        for i in 0..<15 {
            let a = Double.pi * (0.06 + 0.88 * Double(i) / 14)
            let x = baseX + cos(a) * hw * 0.94
            let y = domeY - r * 0.30 + sin(a) * r * 0.62 * squashY
            ruff.addPath(ellipse(PetPoint(x: x, y: y),
                                 r * 0.15, r * 0.13))
        }
        let blaze = CGMutablePath()
        blaze.move(to: pt(PetPoint(x: baseX - r * 0.035,
                                   y: domeY + r * 0.58 * squashY)))
        blaze.addQuadCurve(
            to: pt(PetPoint(x: baseX + r * 0.035,
                            y: domeY + r * 0.58 * squashY)),
            control: pt(PetPoint(x: baseX,
                                 y: domeY + r * 0.64 * squashY)))
        blaze.addCurve(
            to: pt(PetPoint(x: baseX + r * 0.15 * squeeze,
                            y: domeY - r * 0.18)),
            control1: pt(PetPoint(x: baseX + r * 0.06,
                                  y: domeY + r * 0.30)),
            control2: pt(PetPoint(x: baseX + r * 0.08,
                                  y: domeY + r * 0.02)))
        blaze.addLine(to: pt(PetPoint(x: baseX - r * 0.15 * squeeze,
                                      y: domeY - r * 0.18)))
        blaze.addCurve(
            to: pt(PetPoint(x: baseX - r * 0.035,
                            y: domeY + r * 0.58 * squashY)),
            control1: pt(PetPoint(x: baseX - r * 0.08,
                                  y: domeY + r * 0.02)),
            control2: pt(PetPoint(x: baseX - r * 0.06,
                                  y: domeY + r * 0.30)))
        blaze.closeSubpath()
        ruff.addPath(blaze)
        bell.fillColor = cream
        bell.path = ruff
        // Stitch seam where hood meets lining.
        let seam = CGMutablePath()
        seam.addArc(center: pt(PetPoint(x: baseX,
                                        y: domeY - r * 0.28)),
                    radius: hw * 1.02,
                    startAngle: .pi * 0.12, endAngle: .pi * 0.88,
                    clockwise: false)
        scarfStripe.strokeColor = outfitColor(0.45, 0.24, 0.06, 0.55)
        scarfStripe.lineWidth = 1.1
        scarfStripe.lineDashPattern = [3, 2.5]
        scarfStripe.path = seam
        // Rosy plush cheeks.
        let cheeks = CGMutablePath()
        for side in [-1.0, 1.0] {
            cheeks.addPath(ellipse(
                PetPoint(x: baseX + side * r * 0.62 * squeeze,
                         y: c.y - r * 0.34 * squashY),
                r * 0.16, r * 0.09))
        }
        detailC.fillColor = outfitColor(1, 0.60, 0.68, 0.55)
        detailC.shadowColor = outfitColor(1, 0.55, 0.65)
        detailC.shadowRadius = 3
        detailC.shadowOpacity = 0.7
        detailC.path = cheeks
        // Tongue out when pleased / trotting (Tako).
        if (mood.isHappy || isCrawling), !isSleeping {
            let m = PetPoint(x: baseX, y: c.y - r * 0.34 * squashY)
            let hang = r * (0.34 + 0.03 * sin(clock * 14))
            let tongue = CGMutablePath()
            tongue.move(to: pt(m + PetPoint(x: -r * 0.13, y: 0)))
            tongue.addLine(to: pt(m + PetPoint(x: -r * 0.13,
                                               y: -hang + r * 0.10)))
            tongue.addCurve(
                to: pt(m + PetPoint(x: r * 0.13,
                                    y: -hang + r * 0.10)),
                control1: pt(m + PetPoint(x: -r * 0.13, y: -hang)),
                control2: pt(m + PetPoint(x: r * 0.13, y: -hang)))
            tongue.addLine(to: pt(m + PetPoint(x: r * 0.13, y: 0)))
            tongue.closeSubpath()
            tongue.move(to: pt(m + PetPoint(x: 0, y: -r * 0.04)))
            tongue.addLine(to: pt(m + PetPoint(x: 0,
                                               y: -hang + r * 0.08)))
            tongueLayer.fillColor = outfitColor(0.94, 0.46, 0.54)
            tongueLayer.strokeColor = outfitColor(0.78, 0.30, 0.39)
            tongueLayer.lineWidth = 1
            tongueLayer.path = tongue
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
        // sleep, flat when caught/sorry, flap when pleased,
        // laid back when petted/carried, perked on a pop.
        let petted = state.isHovered && !isDragged
        var splay = 0.1
        if isSleeping { splay = 1.05 }
        else if mood.isGuilty { splay = 1.15 }
        else if petted || isDragged { splay = 0.85 }
        else if mood.isOops { splay = 0.8 }
        else if localPop > 0.3 { splay = -0.1 }
        else if mood.isHappy { splay = 0.3 + 0.28 * sin(clock * 16) }
        for e in 0..<2 {
            let side: Double = e == 0 ? -1 : 1
            spring(&earSplay[e], &earSplayV[e],
                   goal: side * splay
                       + petClamp(-Double(state.velocity.width) / 700,
                                  -0.7, 0.7),
                   k: 240, damping: 10)
        }
        // Santa: bend/swing/bell/scarf separate springs
        // (Tako Christmas.swift constants), driven by body
        // velocity + vertical jolt so dragging lags the tip,
        // rings the bell on its own phase, streams scarf.
        let vel = PetPoint(x: Double(state.velocity.width),
                           y: Double(state.velocity.height))
        let accelY = dt > 0 ? (vel.y - lastVelocity.y) / dt : 0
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
