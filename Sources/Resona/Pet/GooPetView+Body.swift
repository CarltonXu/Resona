// GooPetView+Body.swift — drawing helpers, legs, arm and attach strands paths.
// Split from GooPetView.swift by responsibility (pure move).

import AppKit
import QuartzCore
import SwiftUI

extension GooPetView {
    // MARK: - Drawing helpers

    func pt(_ p: PetPoint) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    func ellipse(_ c: PetPoint, _ rx: Double, _ ry: Double) -> CGPath {
        CGPath(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry,
                                 width: rx * 2, height: ry * 2), transform: nil)
    }

    func smoothedSkin() -> [PetPoint] {
        var smooth = skin!.points
        let n = GooSkin.count
        for _ in 0..<2 {
            let before = smooth
            for i in 0..<n {
                smooth[i] = before[(i + n - 1) % n] * 0.25
                    + before[i] * 0.5
                    + before[(i + 1) % n] * 0.25
            }
        }
        return smooth
    }

    func skinPath(_ pts: [PetPoint]) -> CGPath {
        let n = GooSkin.count
        let path = CGMutablePath()
        path.move(to: pt(pts[0]))
        for i in 0..<n {
            let p0 = pts[(i + n - 1) % n], p1 = pts[i]
            let p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            path.addCurve(to: pt(p2),
                          control1: pt(p1 + (p2 - p0) * (1.0 / 6)),
                          control2: pt(p2 - (p3 - p1) * (1.0 / 6)))
        }
        path.closeSubpath()
        return path
    }

    /// Tapered limb through points, Catmull-Rom smoothed (Tako).
    func taper(_ points: [PetPoint], _ w0: Double,
                       _ waist: Double, _ w1: Double,
                       into path: CGMutablePath) {
        var fine: [PetPoint] = []
        func at(_ i: Int) -> PetPoint {
            points[max(0, min(points.count - 1, i))]
        }
        for i in 0..<(points.count - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), e = at(i + 2)
            for step in 0..<6 {
                let t = Double(step) / 6, t2 = t * t, t3 = t2 * t
                func f(_ a: Double, _ b: Double, _ c: Double, _ e: Double) -> Double {
                    0.5 * (2 * b + (c - a) * t
                           + (2 * a - 5 * b + 4 * c - e) * t2
                           + (3 * b - a - 3 * c + e) * t3)
                }
                fine.append(PetPoint(x: f(a.x, b.x, c.x, e.x),
                                     y: f(a.y, b.y, c.y, e.y)))
            }
        }
        fine.append(points[points.count - 1])
        var left: [CGPoint] = [], right: [CGPoint] = []
        for (i, p) in fine.enumerated() {
            let d = (fine[min(fine.count - 1, i + 1)]
                     - fine[max(0, i - 1)]).unit
            let s = Double(i) / Double(fine.count - 1)
            let w = s < 0.5 ? petMix(w0, waist, pow(s * 2, 0.55))
                : petMix(waist, w1, pow((s - 0.5) * 2, 1.8))
            let n = d.normal * w
            left.append(pt(p + n))
            right.append(pt(p - n))
        }
        path.addLines(between: left + right.reversed())
        path.closeSubpath()
    }

    // MARK: - Legs and arm

    private var hasLegs: Bool {
        !state.isWatching && !state.isChatSeated && !isSleeping && !mood.isPuddle
    }

    /// One of the four legs: hip, knee, foot, curled tip (Tako).
    func legPoints(_ k: Int) -> [PetPoint] {
        let c = center, r = radius
        let f = Double(k) - 1.5
        let spread = r * 0.32
        let side: Double = f > 0 ? 1 : -1
        let hip = PetPoint(x: c.x + f * spread * 0.8, y: c.y - r * 0.62)
        if behaviourIsResting || isCrawling {
            let ground = groundY - 0.6 + hopOffset
            let phase = state.crawlPhase + Double(k) * .pi
            let step = creep
            let foot = PetPoint(
                x: c.x + f * spread * 1.5 + sin(phase) * 2.6 * step
                    + state.tentacleLagX * 0.2,
                y: ground + r * 0.1 + max(0, cos(phase)) * 2.4 * step)
            let knee = PetPoint(x: c.x + f * spread * 1.05,
                                y: (hip.y + ground) / 2)
            return [hip, knee, foot,
                    foot + PetPoint(x: side * r * 0.2, y: -r * 0.02),
                    foot + PetPoint(x: side * r * 0.32, y: r * 0.1)]
        }
        // Off the ground they hang and wiggle; at speed they
        // stream out behind it.
        let wiggle = sin(clock * 9 + Double(k) * 1.7) * r * 0.14
        let hang = PetPoint(x: f * r * 0.22 + wiggle
                                + state.tentacleLagX * 0.35,
                            y: -r * 0.62)
        let velocity = PetPoint(x: Double(state.velocity.width),
                                y: Double(state.velocity.height))
        let speed = velocity.length
        let streaming = petClamp((speed - 260) / 500, 0, 1)
        let behind = (velocity * -1).unit
        let across = behind.normal * (f * r * 0.34)
        let foot = hip + petMix(hang, behind * (r * 1.25) + across, streaming)
        let knee = petMix(hip, foot, 0.5) + PetPoint(x: f * r * 0.08, y: 0)
        let curl = petMix(PetPoint(x: side * r * 0.16, y: r * 0.1),
                          behind.normal * (side * r * 0.2), streaming)
        return [hip, knee, foot, foot + curl]
    }

    func legsPath() -> CGPath {
        guard hasLegs else { return CGMutablePath() }
        let c = center, r = radius
        let out = armOut > 3 && !state.isWatching
        // The web between the legs where they leave the body, so
        // no chink of background shows between two of them.
        var joined: CGPath = ellipse(
            PetPoint(x: c.x, y: c.y - r * 0.88), r * 0.5, r * 0.32)
        // Bridges where legs nearly meet, so the goo never closes
        // round a pinhole of background between them.
        let touching = r * 0.28 + 5.2
        let legs = (0..<4).filter { !(out && $0 == armLeg) }
            .map { legPoints($0) }
        for a in 0..<legs.count {
            for b in (a + 1)..<legs.count {
                for joint in [1, 2]
                where (legs[a][joint] - legs[b][joint]).length < touching {
                    let bridge = CGMutablePath()
                    bridge.move(to: pt(legs[a][joint]))
                    bridge.addLine(to: pt(legs[b][joint]))
                    joined = joined.union(bridge.copy(
                        strokingWithWidth: r * 0.24, lineCap: .round,
                        lineJoin: .round, miterLimit: 1))
                }
            }
        }
        for (a, b) in [(0, 1), (2, 3)] where !(out && (a == armLeg || b == armLeg)) {
            let p = legPoints(a), q = legPoints(b)
            joined = joined.union(ellipse(
                (p[1] + q[1] + p[2] + q[2]) * 0.25, r * 0.17, r * 0.2))
        }
        for k in 0..<4 where !(out && k == armLeg) {
            let limb = CGMutablePath()
            taper(legPoints(k), r * 0.22, max(1.7, r * 0.11),
                  max(1.5, r * 0.085), into: limb)
            joined = joined.union(limb)
        }
        return joined
    }

    /// The reaching limb: one soft curve root to tip with a ripple
    /// running its length, thinning as it lengthens, round pad.
    func armPath() -> CGPath? {
        guard armOut > 3 else { return nil }
        let r = radius
        let isLeg = !state.isWatching
        let root = isLeg ? legPoints(armLeg)[0]
            : center + (armTip - center).unit * (r * 0.55)
        let side: Double = armTip.x >= root.x ? 1 : -1
        let reachOut = petClamp(armOut * 0.5, 0, r * 1.5)
        let elbow = isLeg
            ? PetPoint(x: root.x + side * reachOut,
                       y: root.y - petClamp(reachOut * 0.45, 0, r * 0.5))
            : root
        let chord = armTip - root
        let n = chord.unit.normal
        let sag = isLeg ? 0
            : petClamp(armOut * 0.3, 0, 32) * (n.y >= 0 ? -1 : 1)
        let bend = isLeg
            ? elbow + (elbow - petMix(root, armTip, 0.5)) * 0.6
            : petMix(root, armTip, 0.5) + n * (sag * 2)
        var points: [PetPoint] = []
        let steps = 9
        for i in 0...steps {
            let s = Double(i) / Double(steps)
            let base = root * ((1 - s) * (1 - s))
                + bend * (2 * s * (1 - s)) + armTip * (s * s)
            let tangent = ((bend - root) * (2 * (1 - s))
                           + (armTip - bend) * (2 * s)).unit
            let wave = sin(s * 6 - clock * 5)
                * min(isLeg ? 5 : 3, armOut * 0.08) * sin(s * .pi)
            var p = base + tangent.normal * wave
            if armArrived, i == steps {
                p = p + PetPoint(x: 0, y: sin(clock * 14) * 2)  // tap tap
            }
            points.append(p)
        }
        let slim = petClamp((r * 1.6 / max(r * 1.6, armOut)).squareRoot(),
                            0.6, 1) * armThick
        let limb = CGMutablePath()
        if isLeg {
            taper(points, r * 0.24, max(1.7, r * 0.13 * slim),
                  max(1.5, r * 0.1 * slim), into: limb)
            limb.addPath(ellipse(points[points.count - 1],
                                 max(1.6, r * 0.13 * armThick),
                                 max(1.6, r * 0.13 * armThick)))
        } else {
            taper(points, r * 0.36, max(2, r * 0.17 * slim),
                  max(1.6, r * 0.12 * slim), into: limb)
            limb.addPath(ellipse(points[points.count - 1],
                                 r * 0.19 * armThick, r * 0.19 * armThick))
        }
        return limb
    }

    // MARK: - Strands

    /// Anchor on the window edge line: body-hug placement
    /// (AttachGeometry) puts the edge exactly anchorOffset
    /// inside the sprite, so strand feet land on the glass
    /// with the body hugGap away — same on all four edges.
    func anchorPoint(_ i: Int, edge: AttachEdge?) -> PetPoint {
        let c = center, r = radius
        let offset = [-0.42, 0, 0.42][i] * r
            + sin(clock * 0.8 + Double(i) * 2) * 1.2
        let side = state.isWatching
            ? state.attachedSide : state.previewSide
        let e = edge ?? .left
        let anchor: Double
        if state.isWatching {
            // Attached: feet exactly on the edge line.
            anchor = AttachGeometry.anchorOffset(
                edge: e, side: side,
                spriteSize: PetSize(width: Double(bounds.width),
                                    height: Double(bounds.height)))
        } else {
            // Preview: feelers reach past the body toward the
            // candidate edge, further the closer it is. (Using
            // the attached hug anchor here shrank them to 2pt
            // and the magnet disappeared.)
            let centre = (e == .left || e == .right) ? c.x : c.y
            let limit = (e == .left || e == .right)
                ? Double(bounds.width) : Double(bounds.height)
            anchor = petClamp(
                centre + AttachGeometry.feelerDirection(
                    edge: e, side: side)
                    * (r + AttachGeometry.feelerReach(
                        strength: state.previewStrength)),
                2, limit - 2)
        }
        switch e {
        case .left, .right:
            return PetPoint(x: anchor, y: c.y + offset)
        case .top, .bottom:
            return PetPoint(x: c.x + offset, y: anchor)
        }
    }

    func strandPath(_ i: Int) -> CGPath? {
        guard !state.isChatSeated, strands.reach[i] > 0.02 else { return nil }
        // The middle strand becomes the arm while it is reaching
        // into the window it holds.
        if state.isWatching, i == 1, armOut > 3 { return nil }
        let r = radius
        let edge = state.attachedEdge ?? state.previewEdge
        var anchor = anchorPoint(i, edge: edge)
        if !state.strandLengths.isEmpty, i < state.strandLengths.count {
            // Being pulled off: anchors stay on the glass while
            // the body moves away, so the strand stretches thin.
            let dir = PetPoint(x: Double(state.strandDirection.width),
                               y: Double(state.strandDirection.height)).unit
            let along = dir.normal * ([-0.42, 0, 0.42][i] * r)
            anchor = center + dir * state.strandLengths[i] + along
            anchor.x = petClamp(anchor.x, 2, Double(bounds.width) - 2)
            anchor.y = petClamp(anchor.y, 2, Double(bounds.height) - 2)
        }
        let d = (anchor - center).unit
        let n = d.normal
        let base = center + d * (r * 0.55)
        let tip = petMix(base, anchor, strands.reach[i])
        let length = (tip - base).length
        // Stretching thins it, like anything with a fixed amount
        // of goo in it.
        let neck = petClamp(r * 0.32 * (22 / max(22, length)), 1.7, r * 0.32)
        let gripped = strands.stuck[i] ? strands.reach[i]
            : strands.reach[i] * 0.3
        let foot = (i == 1 ? r * 0.34 : r * 0.24) * gripped + neck * 0.5
        let root = r * (i == 1 ? 0.55 : 0.42)
        // A gripping foot lies flat along the window edge.
        let edgeDir = edgeDirection(edge, side: state.isWatching ? state.attachedSide : state.previewSide)
        let alongEdge = edgeDir.normal
        let flat = petMix(n, alongEdge, gripped).unit
        let sag = PetPoint(x: 0,
                           y: -(1.5 + sin(clock * 1.3 + Double(i)))
                               * min(1, length / 40))
        let mid = petMix(base, tip, 0.5) + sag
        let back = d * -1
        let flare = neck + (foot - neck) * 0.12
        let reachBack = max(2, length * 0.3)
        let path = CGMutablePath()
        path.move(to: pt(tip + flat * foot))
        path.addCurve(to: pt(mid + n * neck),
                      control1: pt(tip + back * reachBack + flat * flare),
                      control2: pt(mid + d * (length * 0.14) + n * neck))
        path.addCurve(to: pt(base + n * root),
                      control1: pt(mid + back * (length * 0.14) + n * neck),
                      control2: pt(base + d * (length * 0.2) + n * root))
        path.addLine(to: pt(base - n * root))
        path.addCurve(to: pt(mid - n * neck),
                      control1: pt(base + d * (length * 0.2) - n * root),
                      control2: pt(mid + back * (length * 0.14) - n * neck))
        path.addCurve(to: pt(tip - flat * foot),
                      control1: pt(mid + d * (length * 0.14) - n * neck),
                      control2: pt(tip + back * reachBack - flat * flare))
        path.closeSubpath()
        return path
    }
}
