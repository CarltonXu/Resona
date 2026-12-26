// GooPetView+DrawBody.swift — body/headphone drawing.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    // MARK: - Drawing

    func draw() {
        guard skin != nil, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let pts = smoothedSkin()
        let body = skinPath(pts)
        bodyLayer.path = body
        let legs = legsPath()
        legsLayer.path = legs
        let arm = armPath()
        armsLayer.path = arm
        var strandPaths: [CGPath] = []
        for i in 0..<3 {
            let path = strandPath(i)
            strandLayers[i].path = path
            if let path { strandPaths.append(path) }
        }

        // Filtered layers cover only their content (blur cost bound).
        var box = CGRect(x: center.x - radius * 2.6,
                         y: center.y - radius * 2.6,
                         width: radius * 5.2, height: radius * 5.2)
        for path in strandPaths + [arm].compactMap({ $0 }) {
            box = box.union(path.boundingBoxOfPath)
        }
        box = box.insetBy(dx: -18, dy: -18)
        for layer in [liquid, cyanLiquid] where layer.bounds != box {
            layer.bounds = box
            layer.position = CGPoint(x: box.midX, y: box.midY)
        }
        fitShade(body: body, limbs: [legs, arm].compactMap { $0 }
                    + strandPaths)

        // Ground shadow only while standing on something.
        if behaviourIsResting || isCrawling || isSleeping {
            let w = radius * 1.2
            ground.shadowRadius = max(1.6, radius * 0.16)
            ground.shadowPath = CGPath(
                ellipseIn: CGRect(x: center.x - w, y: groundY - 1.5,
                                  width: w * 2, height: 3), transform: nil)
        } else {
            ground.shadowPath = nil
        }

        gloss.path = highlight(pts)
        rim.path = rimLight(pts)
        drawHeadphone()
        drawFace()
        drawOutfit(bodyPath: body, skinPoints: pts)
        drawCharGrab()
        drawBitsAndScenes()
        drawSproutAndBadge()
    }

    /// One light over body and every limb together.
    private func fitShade(body: CGPath, limbs: [CGPath]) {
        let own = body.boundingBoxOfPath
        var box = own
        for limb in limbs where !limb.isEmpty {
            box = box.union(limb.boundingBoxOfPath)
        }
        box = box.insetBy(dx: -1, dy: -1)
        guard box.width > 1, box.height > 1 else { return }
        shade.frame = box
        let light = CGPoint(
            x: (own.minX + own.width * 0.34 - box.minX) / box.width,
            y: (own.minY + own.height * 0.72 - box.minY) / box.height)
        shade.startPoint = light
        shade.endPoint = CGPoint(
            x: light.x + own.width * 0.78 / box.width,
            y: light.y + own.height * 0.78 / box.height)
        var home = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        shadeMask.frame = CGRect(origin: .zero, size: box.size)
        shadeBody.path = body.copy(using: &home)
        var limbsUnion: CGPath?
        for limb in limbs where !limb.isEmpty {
            limbsUnion = limbsUnion?.union(limb) ?? limb
        }
        shadeLimbs.path = limbsUnion?.copy(using: &home)
    }

    /// Wet crescent just inside the upper-left skin, swelling in
    /// the middle and fading to points, following the actual skin.
    private func highlight(_ pts: [PetPoint]) -> CGPath {
        arcBand(pts, from: 0.58, to: 0.92, thick: 0.11)
    }

    /// Faint cyan bounce low on the right.
    private func rimLight(_ pts: [PetPoint]) -> CGPath {
        arcBand(pts, from: -0.08, to: 0.18, thick: 0.05)
    }

    private func arcBand(_ pts: [PetPoint], from a: Double, to b: Double,
                         thick: Double) -> CGPath {
        let n = Double(GooSkin.count)
        func at(_ f: Double, _ inset: Double) -> PetPoint {
            let x = (f * n).truncatingRemainder(dividingBy: n)
            let i = Int(x < 0 ? x + n : x)
            let t = (x < 0 ? x + n : x) - Double(i)
            let p = petMix(pts[i % GooSkin.count],
                           pts[(i + 1) % GooSkin.count], t)
            return petMix(center, p, inset)
        }
        let path = CGMutablePath()
        let steps = 14
        var outer: [CGPoint] = [], inner: [CGPoint] = []
        for k in 0...steps {
            let s = Double(k) / Double(steps)
            let f = petMix(a, b, s) * 0.5   // fraction of the ring
            outer.append(pt(at(f, 0.86)))
            inner.append(pt(at(f, 0.86 - thick * sin(s * .pi))))
        }
        path.addLines(between: outer + inner.reversed())
        path.closeSubpath()
        return path
    }

    private enum OutfitHeadphoneMode {
        case fullHood
        case crownHat
        case bareCrown
    }

    private var outfitHeadphoneMode: OutfitHeadphoneMode {
        switch state.outfit {
        case .corgi:
            return .fullHood
        case .santa, .springFestival, .children, .dragonBoat,
             .midAutumn, .halloween, .labour, .thanksgiving,
             .nationalDay, .birthday:
            return .crownHat
        case nil, .whale, .lantern, .valentine, .womensDay, .qixi:
            return .bareCrown
        }
    }

    private func drawHeadphone() {
        let c = center, r = radius
        let squashY = state.squash * (mood.isPuddle ? 0.55 : 1)
        let tall = mood.isYawning ? 1.0 : 0.0
        let mode = outfitHeadphoneMode
        // Band: thick arc over the dome, hidden cleanly whenever
        // a hat or fur hood covers the crown so it never cuts
        // across outfits.
        if mode == .bareCrown {
            let bandCenter = PetPoint(x: c.x + turn * r * 0.35,
                                      y: c.y - (1 - squashY) * r * 0.5)
            let band = CGMutablePath()
            band.addArc(center: pt(bandCenter),
                        radius: r * 1.04 * (0.72 + 0.28 * squashY)
                            * (1 + tall * 0.1),
                        startAngle: .pi * 0.08, endAngle: .pi * 0.92,
                        clockwise: false)
            bandLayer.path = band
            bandLayer.lineWidth = r * 0.20
        } else {
            bandLayer.path = nil
        }
        // Ear cups stay visible as the cyan status glow, slimmed
        // and tucked slightly lower under hats/hoods so they merge
        // cleanly instead of colliding with brim or cheeks.
        let cupY: Double
        let cupScaleX: Double
        let cupScaleY: Double
        switch mode {
        case .fullHood:
            cupY = c.y - r * 0.08 * squashY
            cupScaleX = 0.14
            cupScaleY = 0.20
        case .crownHat:
            cupY = c.y - r * 0.02 * squashY
            cupScaleX = 0.18
            cupScaleY = 0.26
        case .bareCrown:
            cupY = c.y + r * 0.10 * squashY
            cupScaleX = 0.24
            cupScaleY = 0.34
        }
        let squeezeL = PetFaceTurn.turned(x: -0.95, y: 0, turn: turn).squeeze
        let squeezeR = PetFaceTurn.turned(x: 0.95, y: 0, turn: turn).squeeze
        let cupOffsetX = mode == .bareCrown ? r * 1.02 : r * 0.94
        cupL.path = ellipse(PetPoint(x: c.x - cupOffsetX + turn * r * 0.3,
                                     y: cupY),
                            r * cupScaleX * squeezeL, r * cupScaleY)
        cupR.path = ellipse(PetPoint(x: c.x + cupOffsetX + turn * r * 0.3,
                                     y: cupY),
                            r * cupScaleX * squeezeR, r * cupScaleY)
        // Glow = state: recording pulses with the voice, whisper
        // steady-bright, watching soft, thinking breathing, idle faint.
        let glow: Double
        if state.isRecording && !state.isPaused {
            glow = 5 + 9 * min(1, state.level * 1.6)
        } else if state.isWhispering {
            glow = 10
        } else if state.isThinking {
            glow = 6 + 3 * sin(clock * 4)
        } else if state.isWatching {
            glow = 6
        } else {
            glow = 2.5
        }
        cyanLiquid.shadowRadius = glow
        cyanLiquid.shadowOpacity = (state.isRecording && !state.isPaused)
            || state.isWhispering ? 0.95 : 0.55
    }
}
