// GooPetView+OutfitWhale.swift — Whale girl outfit powered by Tako art sprites.
// Reuses Tako's hand-painted MIT art assets (`Resources/WhaleArt/whale-*.png`),
// adaptive soft face (cat mouth + liner + double sparkle), and side-only tail.

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    private static let whaleApronBox = CGRect(
        x: -0.7161, y: 0.5742, width: 1.4673, height: 0.8612)
    private static let whaleApronAt = PetPoint(x: 0.0175, y: 0.88)
    private static let whaleApronScale: Double = 0.74
    private static let whaleTailBox = CGRect(
        x: 0.6874, y: 0.0638, width: 0.9888, height: 0.9888)
    private static let whaleTailPivot = PetPoint(x: 1.0064, y: 0.8612)
    private static let whaleTailScale: Double = 1.1
    private static let whaleTailFat: Double = 1.25
    private static let whaleSpoutBox = CGRect(
        x: -0.8756, y: -2.0096, width: 1.8820, height: 1.1069)
    private static let whaleSpoutBase = PetPoint(x: 0.0175, y: -0.9027)
    private static let whaleHeadTall: Double = 0.925

    // MARK: - Whale Face (soft cat mouth)

    func setupWhaleMouthLayers() {
        whaleMouthIn.fillColor = outfitColor(0.85, 0.45, 0.56)
        whaleMouthTongue.fillColor = outfitColor(0.97, 0.66, 0.73)
        whaleLip.fillColor = nil
        whaleLip.strokeColor = NSColor(white: 0.90, alpha: 1).cgColor
        whaleLip.lineCap = .round
        whaleLip.lineJoin = .round
    }

    func clearWhaleMouth() {
        whaleMouthIn.path = nil
        whaleMouthTongue.path = nil
        whaleLip.path = nil
    }

    func drawWhaleMouth(at m: PetPoint, wide: Bool) {
        let r = radius
        let s = wide ? 1.05 : 0.85
        let q = (m - center) * (1 / r)
        let squeeze = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn).squeeze
        // Coordinates converted cleanly to Resona's y-up space.
        func M(_ x: Double, _ yDown: Double) -> PetPoint {
            m + PetPoint(x: x * r * s * squeeze,
                         y: (0.10 - yDown) * r * s)
        }
        let opening = CGMutablePath()
        opening.move(to: pt(M(-0.105, 0.083)))
        opening.addQuadCurve(to: pt(M(0, 0.062)),
                             control: pt(M(-0.05, 0.092)))
        opening.addQuadCurve(to: pt(M(0.105, 0.083)),
                             control: pt(M(0.05, 0.092)))
        opening.addCurve(to: pt(M(0, 0.215)),
                         control1: pt(M(0.115, 0.15)),
                         control2: pt(M(0.07, 0.215)))
        opening.addCurve(to: pt(M(-0.105, 0.083)),
                         control1: pt(M(-0.07, 0.215)),
                         control2: pt(M(-0.115, 0.15)))
        opening.closeSubpath()
        whaleMouthIn.path = opening
        whaleMouthTongue.path = opening.intersection(
            ellipse(M(0, 0.255), 0.12 * r * s * squeeze, 0.105 * r * s))

        let lip = CGMutablePath()
        lip.move(to: pt(M(-0.13, 0.062)))
        lip.addQuadCurve(to: pt(M(0, 0.055)),
                         control: pt(M(-0.07, 0.11)))
        lip.addQuadCurve(to: pt(M(0.13, 0.062)),
                         control: pt(M(0.07, 0.11)))
        whaleLip.lineWidth = max(0.5, r * 0.022)
        whaleLip.path = lip
    }

    // MARK: - Whale Outfit

    func clearWhaleEffects() {
        for layer in [whaleTailArt, whaleApronArt, whaleSpoutArt,
                      whalePropLayer] + whaleSpritePool {
            layer.isHidden = true
        }
        whaleBubbles.removeAll()
        whaleHearts.removeAll()
        whaleWasPetted = false
        whaleWasHappy = false
    }

    private func whaleHeadForm(_ skinPoints: [PetPoint])
        -> (mid: PetPoint, sx: Double, sy: Double) {
        var lo = PetPoint(x: .infinity, y: .infinity)
        var hi = PetPoint(x: -.infinity, y: -.infinity)
        let leanMag = leanCurrent.length
        for (i, point) in skinPoints.enumerated() {
            let a = Double(i) / Double(GooSkin.count) * 2 * .pi
            let d = PetPoint(x: cos(a), y: sin(a))
            let toward = leanMag > 0
                ? max(0, (d.x * leanCurrent.x + d.y * leanCurrent.y) / leanMag)
                : 0
            let p = point - d * (toward * toward * toward * leanMag * radius)
            lo = PetPoint(x: min(lo.x, p.x), y: min(lo.y, p.y))
            hi = PetPoint(x: max(hi.x, p.x), y: max(hi.y, p.y))
        }
        return (mid: petMix(lo, hi, 0.5),
                sx: max(0.4, (hi.x - lo.x) / (2 * radius)),
                sy: max(0.4, (hi.y - lo.y) / (2 * radius * Self.whaleHeadTall)))
    }

    private func rimPoint(_ pts: [PetPoint], angle: Double) -> PetPoint {
        let n = Double(GooSkin.count)
        var x = (angle / (2 * .pi) * n).truncatingRemainder(dividingBy: n)
        if x < 0 { x += n }
        let i = Int(x), f = x - Double(i)
        return petMix(pts[i % GooSkin.count],
                      pts[(i + 1) % GooSkin.count], f)
    }

    private func dressWhaleArt(_ layer: CALayer, name: String,
                               points: Double, scale: Double) {
        let across = max(4, Int((points * scale).rounded()))
        let key = "\(name)@\(across)"
        guard layer.name != key else { return }
        layer.name = key
        layer.contents = WhaleArtLoader.sizedImage(named: name, pixelWidth: across)
        layer.contentsScale = scale
    }

    private func emitWhaleSprite(_ name: String, at p: PetPoint,
                                 width: Double, turnAngle: Double = 0,
                                 anchor: CGPoint = CGPoint(x: 0.5, y: 0.5),
                                 opacity: Double = 1, flip: Bool = false,
                                 squash: Double = 1) {
        guard width > 0.8, opacity > 0.02,
              whaleSpriteUsed < whaleSpritePool.count else { return }
        let layer = whaleSpritePool[whaleSpriteUsed]
        whaleSpriteUsed += 1
        let scale = Double(window?.backingScaleFactor ?? 2)
        let snapped = (width * scale / 6).rounded(.up) * 6 / scale
        dressWhaleArt(layer, name: name, points: snapped, scale: scale)
        layer.bounds = CGRect(x: 0, y: 0, width: width,
                              height: width * WhaleArtLoader.aspect(name))
        layer.anchorPoint = anchor
        layer.position = pt(p)
        layer.transform = CATransform3DScale(
            CATransform3DMakeRotation(turnAngle, 0, 0, 1),
            flip ? -1 : 1, squash, 1)
        layer.opacity = Float(min(1, opacity))
        layer.isHidden = false
    }

    func drawWhale(bodyPath: CGPath, skinPoints: [PetPoint],
                   baseX: Double, domeY: Double,
                   squeeze: Double, squashY: Double,
                   tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let scale = Double(window?.backingScaleFactor ?? 2)
        whaleSpriteUsed = 0
        whalePropLayer.isHidden = true

        let form = whaleHeadForm(skinPoints)
        let dressed = petClamp((elapsed - 0.1) / 0.22, 0, 1)

        // Track long active sessions so a long job bursts with a rainbow spout.
        let activeNow = state.isThinking || state.isRecording || state.isWatching
        if activeNow, whaleBusySince == nil { whaleBusySince = clock }
        if !activeNow, let since = whaleBusySince {
            whaleBusyLength = clock - since
            whaleBusyEndedAt = clock
            whaleBusySince = nil
        }

        // Tail behind the goo: invisible straight-on, sweeps out behind her
        // when turned side-on (attaching or crawling).
        let tailIn = PetOutfitEntrance.popIn(
            elapsed: elapsed, at: PetOutfitEntrance.whaleTailAt)
        let side = petClamp(abs(turn) / PetFaceTurn.sideTurn, 0, 1) * tailIn
        if side > 0.02, !mood.isPuddle {
            let facingRight = turn > 0
            let rimAngle = facingRight ? (.pi + 0.5) : -0.5
            let pivot = c + (rimPoint(skinPoints, angle: rimAngle) - c) * 0.92
            let box = Self.whaleTailBox
            dressWhaleArt(whaleTailArt, name: "tail",
                          points: box.width * r, scale: scale)
            whaleTailArt.bounds = CGRect(x: 0, y: 0,
                                         width: box.width * r,
                                         height: box.height * r)
            whaleTailArt.anchorPoint = CGPoint(
                x: (Self.whaleTailPivot.x - box.minX) / box.width,
                y: 1 - (Self.whaleTailPivot.y - box.minY) / box.height)
            whaleTailArt.position = pt(pivot)
            let wagAmt = state.isHovered ? 0.30 : (mood.isHappy ? 0.12 : 0.08)
            let wag = sin(wagPhase) * wagAmt * 0.7
            let swing = min(0.10, petClamp(tailLift, -1, 1) * 0.42 - 0.04 + wag)
            let flipX: Double = facingRight ? -1 : 1
            whaleTailArt.transform = CATransform3DScale(
                CATransform3DMakeRotation(flipX * swing, 0, 0, 1),
                flipX * side * Self.whaleTailScale * Self.whaleTailFat,
                side * Self.whaleTailScale, 1)
            whaleTailArt.isHidden = false
        } else {
            whaleTailArt.isHidden = true
        }

        // Illustrated lace apron + little blue whale low on her front.
        let apronIn = PetOutfitEntrance.popIn(
            elapsed: elapsed, at: PetOutfitEntrance.whaleApronAt)
        if apronIn > 0.02, !mood.isPuddle {
            let box = Self.whaleApronBox
            dressWhaleArt(whaleApronArt, name: "apron",
                          points: box.width * r, scale: scale)
            whaleApronArt.bounds = CGRect(x: 0, y: 0,
                                          width: box.width * r,
                                          height: box.height * r)
            whaleApronArt.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            let round = PetFaceTurn.turned(
                x: Self.whaleApronAt.x,
                y: Self.whaleApronAt.y * Self.whaleHeadTall,
                turn: turn)
            let apronPos = form.mid + PetPoint(
                x: round.x * r * form.sx,
                y: -Self.whaleApronAt.y * r * form.sy)
            whaleApronArt.position = pt(apronPos)
            let tipRot = CATransform3DMakeRotation(tilt * 0.4, 0, 0, 1)
            whaleApronArt.transform = CATransform3DScale(
                tipRot,
                form.sx * apronIn * Self.whaleApronScale * round.squeeze,
                form.sy * apronIn * Self.whaleApronScale, 1)
            whaleApronArt.isHidden = false
        } else {
            whaleApronArt.isHidden = true
        }

        // Pink blush strokes with soft glow under her eyes.
        let petted = state.isHovered && !isDragged
        let boost = petted ? 1.0 : mood.isHappy ? 0.4 : 0.0
        if dressed > 0.5, !mood.isDizzy, !isSleeping {
            let blush = CGMutablePath(), glow = CGMutablePath()
            let base = eyeCenter + PetPoint(x: 0, y: -r * 0.28)
            for sideSign in [-1.0, 1.0] {
                for dx in [0.553, 0.684] {
                    let q = (PetPoint(x: c.x + sideSign * dx * r,
                                      y: base.y) - c) * (1 / r)
                    let t = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn)
                    let p = PetPoint(x: c.x + t.x * r, y: base.y)
                    let stroke = CGMutablePath()
                    stroke.move(to: pt(p + PetPoint(x: -0.03 * r,
                                                    y: 0.035 * r)))
                    stroke.addLine(to: pt(p + PetPoint(x: 0.03 * r,
                                                       y: -0.035 * r)))
                    blush.addPath(stroke.copy(
                        strokingWithWidth: max(0.9, r * 0.062 * (1 + 0.25 * boost)),
                        lineCap: .round, lineJoin: .round, miterLimit: 1))
                }
                let gq = (PetPoint(x: c.x + sideSign * 0.62 * r,
                                   y: base.y) - c) * (1 / r)
                let gt = PetFaceTurn.turned(x: gq.x, y: gq.y, turn: turn)
                glow.addPath(ellipse(
                    PetPoint(x: c.x + gt.x * r, y: base.y),
                    r * (0.17 + 0.06 * boost) * form.sx * gt.squeeze,
                    r * (0.10 + 0.04 * boost) * form.sy))
            }
            earInnerL.fillColor = outfitColor(
                0.95 + 0.03 * boost, 0.60 - 0.20 * boost,
                0.59 - 0.12 * boost, 1)
            earInnerL.shadowColor = outfitColor(1, 0.45, 0.45)
            earInnerL.shadowRadius = max(1, r * 0.05)
            earInnerL.shadowOpacity = 0.55
            earInnerL.path = blush.isEmpty ? nil : blush
            earInnerR.fillColor = outfitColor(
                0.97, 0.45, 0.50, 0.05 + 0.30 * boost)
            earInnerR.path = glow.isEmpty ? nil : glow
        }

        // Trigger spout on celebration (not plain hover-stroking, and don't chop an active equal/stronger spout).
        if mood.isHappy && !whaleWasHappy && !petted {
            let activeSpout = PetOutfitEntrance.spoutHeight(
                elapsed: clock - spoutAt, power: spoutPower)
            if !(activeSpout > 0.3 && spoutPower >= 1) {
                spoutAt = clock
                spoutPower = 1
            }
            let ran = whaleBusySince.map { clock - $0 }
                ?? (clock - whaleBusyEndedAt < 5 ? whaleBusyLength : 0)
            if ran > 45 { whaleRainbowAt = clock }
        }
        whaleWasHappy = mood.isHappy

        // Hand-painted water spout rising cleanly off the top crown/headband.
        let spoutHeight = PetOutfitEntrance.spoutHeight(
            elapsed: clock - spoutAt, power: spoutPower)
        if spoutHeight > 0.01, !mood.isPuddle, !isSleeping {
            let box = Self.whaleSpoutBox
            let topRim = rimPoint(skinPoints, angle: 0.5 * .pi)
            let bandTopY = center.y + r * (0.72 + 0.28 * squashY) * 1.04
                + r * 0.08
            let spoutOrigin = PetPoint(
                x: topRim.x + Self.whaleSpoutBase.x * r * form.sx,
                y: max(topRim.y, bandTopY))
            let power = 0.55 + 0.45 * spoutPower
            dressWhaleArt(whaleSpoutArt, name: "spout",
                          points: box.width * r, scale: scale)
            whaleSpoutArt.bounds = CGRect(x: 0, y: 0,
                                          width: box.width * r,
                                          height: box.height * r)
            whaleSpoutArt.anchorPoint = CGPoint(
                x: (Self.whaleSpoutBase.x - box.minX) / box.width,
                y: 0)
            whaleSpoutArt.position = pt(spoutOrigin)
            let across = (0.5 + 0.5 * min(1, spoutHeight))
                * (1 + 0.04 * sin(clock * 16 + 1)) * power
            let up = spoutHeight * (1 + 0.035 * sin(clock * 13)) * power
            whaleSpoutArt.transform = CATransform3DScale(
                CATransform3DMakeRotation(0.035 * sin(clock * 7), 0, 0, 1),
                across, up, 1)
            whaleSpoutArt.opacity = Float(min(1, spoutHeight * 2.5))
            whaleSpoutArt.isHidden = false

            let bow = clock - whaleRainbowAt < 2.4
                ? min(1, spoutHeight)
                    * petClamp((clock - whaleRainbowAt - 0.15) / 0.3, 0, 1)
                : 0
            if bow > 0.02 {
                emitWhaleSprite(
                    "rainbow",
                    at: spoutOrigin + PetPoint(x: 0, y: 0.30 * r * up),
                    width: 1.5 * r * across,
                    anchor: CGPoint(x: 0.5, y: 0.15),
                    opacity: bow, squash: 0.6 + 0.4 * bow)
            }
        } else {
            whaleSpoutArt.isHidden = true
        }

        // Order pad held by the reaching arm when writing/thinking/watching.
        if armOut > 3, !isSleeping, !mood.isPuddle {
            let facing: Double = turn >= 0 ? 1 : -1
            let padWidth = 0.8 * r
            dressWhaleArt(whalePropLayer, name: "pad",
                          points: padWidth, scale: scale)
            whalePropLayer.bounds = CGRect(
                x: 0, y: 0, width: padWidth,
                height: padWidth * WhaleArtLoader.aspect("pad"))
            whalePropLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            whalePropLayer.position = pt(
                armTip + PetPoint(x: facing * 0.22 * r, y: -0.12 * r))
            whalePropLayer.transform = CATransform3DMakeRotation(
                -0.12 * facing, 0, 0, 1)
            whalePropLayer.isHidden = false
        }

        // Bubbles while thinking or sleeping; floating hearts when petted.
        if clock > whaleNextBubble {
            let blowhole = rimPoint(skinPoints, angle: 0.5 * .pi)
            if state.isThinking {
                whaleNextBubble = clock + Double.random(in: 0.8...1.2)
                whaleBubbles.append((
                    p: blowhole + PetPoint(
                        x: Double.random(in: -0.35...0.35) * r,
                        y: r * 0.12),
                    v: PetPoint(x: 0, y: r * 1.0),
                    r: 0.12 * r,
                    life: 1.7,
                    full: Double.random(in: 0.20...0.26) * r))
            } else if isSleeping {
                whaleNextBubble = clock + 1.85
                whaleBubbles.append((
                    p: blowhole + PetPoint(x: r * 0.18, y: r * 0.12),
                    v: PetPoint(x: r * 0.08, y: r * 0.42),
                    r: 0.10 * r,
                    life: 2.2,
                    full: 0.24 * r))
            } else {
                whaleNextBubble = clock + 0.2
            }
        }
        for b in whaleBubbles {
            let popping = b.life < 0.12 ? 1 + (0.12 - b.life) * 3 : 1
            emitWhaleSprite("bubble", at: b.p,
                            width: b.r * 2 * popping,
                            opacity: min(1, b.life / 0.12))
        }

        let stroked = (state.isHovered || state.isPatting) && !isDragged
        if stroked && !whaleWasPetted && !isSleeping {
            whaleHearts.append((
                p: PetPoint(x: c.x + r * 0.95 * squeeze,
                            y: c.y + r * 0.45),
                start: clock))
        }
        whaleWasPetted = stroked
        for h in whaleHearts {
            let u = clock - h.start
            emitWhaleSprite(
                "heart",
                at: h.p + PetPoint(x: sin(u * 5) * 0.08 * r,
                                   y: 0.55 * r * u),
                width: 0.4 * r * min(1, 0.4 + u * 3),
                turnAngle: 0.15 * sin(u * 4),
                opacity: 1.3 - u)
        }
    }

    /// Hand-painted splash crown + water drops for whale entrance & landings.
    func drawWhaleSplash() {
        let r = radius
        for event in splashEvents {
            let elapsed = clock - event.start
            guard let shape = PetOutfitEntrance.splash(elapsed: elapsed)
            else { continue }
            emitWhaleSprite(
                "splash",
                at: PetPoint(x: center.x, y: groundY + 1),
                width: event.widthRadii * r * shape.width,
                anchor: CGPoint(x: 0.5, y: 0.1),
                opacity: shape.opacity,
                squash: shape.height)
        }
        for drop in waterDrops {
            emitWhaleSprite(
                "drop",
                at: drop.p,
                width: drop.r * 2,
                turnAngle: atan2(drop.v.x, -drop.v.y),
                opacity: min(1, drop.life / 0.2))
        }
        for layer in whaleSpritePool[whaleSpriteUsed...] {
            layer.isHidden = true
        }
    }
}

private enum WhaleArtLoader {
    private static var rawImages: [String: CGImage] = [:]
    private static var sizedCache: [String: CGImage] = [:]
    private static var aspectCache: [String: Double] = [:]

    static func image(named name: String) -> CGImage? {
        if let cached = rawImages[name] { return cached }
        let file = "whale-\(name).png"
        var url = Bundle.main.resourceURL?
            .appendingPathComponent("WhaleArt/\(file)")
        if url == nil || !FileManager.default.fileExists(atPath: url!.path) {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/WhaleArt/\(file)")
            if FileManager.default.fileExists(atPath: cwd.path) {
                url = cwd
            }
        }
        if url == nil || !FileManager.default.fileExists(atPath: url!.path) {
            var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            for _ in 0..<5 {
                let candidate = dir.appendingPathComponent("Resources/WhaleArt/\(file)")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    url = candidate
                    break
                }
                dir.deleteLastPathComponent()
            }
        }
        guard let finalURL = url,
              let cg = NSImage(contentsOf: finalURL)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        rawImages[name] = cg
        return cg
    }

    static func aspect(_ name: String) -> Double {
        if let cached = aspectCache[name] { return cached }
        let img = image(named: name)
        let ratio = img.map { Double($0.height) / Double(max(1, $0.width)) } ?? 1
        aspectCache[name] = ratio
        return ratio
    }

    static func sizedImage(named name: String, pixelWidth across: Int) -> CGImage? {
        let key = "\(name)@\(across)"
        if let cached = sizedCache[key] { return cached }
        guard let source = image(named: name) else { return nil }
        let tall = max(1, Int((Double(source.height) * Double(across)
            / Double(max(1, source.width))).rounded()))
        if across < source.width,
           let ctx = CGContext(
                data: nil, width: across, height: tall,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: across, height: tall))
            if let downsampled = ctx.makeImage() {
                sizedCache[key] = downsampled
                return downsampled
            }
        }
        sizedCache[key] = source
        return source
    }
}
