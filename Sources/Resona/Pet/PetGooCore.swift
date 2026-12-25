// PetGooCore.swift — goo skin and attach strands pure logic.
// Split from PresentationCore.swift by responsibility (pure move);
// Foundation-only so Tests/CoreTests can cover it without AppKit.

import Foundation

// MARK: - Goo soft body (Tako-style form, Resona colours)
//
// Third pet iteration (Carlton, 2026-12-24): the form and motion
// follow the goo soft-body approach popularised by Tako
// (github.com/JoeSangAI/Tako, MIT): one liquid blob whose skin is a
// ring of spring points coupled to their neighbours, limbs and
// attach strands drawn into the same blurred/thresholded layer so
// everything fuses. Implemented here from that idea; no Tako code
// is copied. Pure logic lives here so CoreTests cover it; the
// CALayer rendering is in GooPetView.swift.

/// Ring of skin points, each springing toward its rest position on
/// the body outline and coupled to its neighbours, so a poke,
/// landing or drag deforms the whole outline like jelly instead of
/// moving a rigid shape.
struct GooSkin: Equatable {
    static let count = 28
    var points: [PetPoint]
    var velocities: [PetPoint]
    static let stiffness: Double = 420
    static let damping: Double = 17
    static let coupling: Double = 260

    init(center: PetPoint, radius: Double) {
        points = (0..<Self.count).map { i in
            let a = Double(i) / Double(Self.count) * 2 * .pi
            return PetPoint(x: center.x + cos(a) * radius,
                            y: center.y + sin(a) * radius)
        }
        velocities = Array(repeating: .zero, count: Self.count)
    }

    /// Rest outline for one frame: breathing, squash, lean bulge
    /// toward the cursor, a voice swell, the tall yawn-stretch and
    /// the splat/puddle flattening against a surface (wide along
    /// it, thin across it), all as outline shaping (the springs
    /// then chase it, which is where the jelly lag comes from).
    /// `splatNormal` points from the surface into the room.
    static func restPoints(center: PetPoint, radius: Double,
                           squashY: Double, breath: Double,
                           lean: PetPoint, swell: Double,
                           tall: Double = 0,
                           splatNormal: PetPoint = PetPoint(x: 0, y: 1),
                           splatAmount: Double = 0,
                           puddle: Bool = false,
                           bob: Double = 0) -> [PetPoint] {
        let squashX = 1 + (1 - squashY) * 0.62
        let stretch = (1 + bob) / (1 + tall * 0.28)
        return (0..<count).map { i in
            let a = Double(i) / Double(count) * 2 * .pi
            let d = PetPoint(x: cos(a), y: sin(a))
            let leanMag = hypot(lean.x, lean.y)
            let toward = leanMag > 0
                ? max(0, (d.x * lean.x + d.y * lean.y) / leanMag) : 0
            let bulge = toward * toward * toward * leanMag * radius
            let r = radius * breath * swell
            var shape = PetPoint(x: d.x * r * squashX * stretch + d.x * bulge,
                                 y: d.y * r * squashY / stretch + d.y * bulge)
            if splatAmount > 0.01 {
                let n = splatNormal.unit
                let across = d.x * n.x + d.y * n.y
                let along = PetPoint(x: d.x - across * n.x,
                                     y: d.y - across * n.y)
                let flat = along * (1 + (puddle ? 1 : 0.42) * splatAmount)
                    + n * (across * (1 - (puddle ? 0.58 : 0.46) * splatAmount))
                shape = petMix(shape, flat * radius, splatAmount)
            }
            return center + shape
        }
    }

    mutating func step(dt rawDt: Double, rest: [PetPoint],
                       radius: Double = 30, tremble: Double = 0,
                       clock: Double = 0) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0, rest.count == Self.count else { return }
        let steps = 2
        let h = dt / Double(steps)
        for _ in 0..<steps {
            var accel = [PetPoint](repeating: .zero, count: Self.count)
            for i in 0..<Self.count {
                let prev = points[(i + Self.count - 1) % Self.count]
                let next = points[(i + 1) % Self.count]
                let a = Double(i) / Double(Self.count) * 2 * .pi
                let dir = PetPoint(x: cos(a), y: sin(a))
                accel[i].x = (rest[i].x - points[i].x) * Self.stiffness
                    + ((prev.x + next.x) / 2 - points[i].x) * Self.coupling
                    - velocities[i].x * Self.damping
                    + dir.x * tremble * sin(clock * 40 + Double(i))
                accel[i].y = (rest[i].y - points[i].y) * Self.stiffness
                    + ((prev.y + next.y) / 2 - points[i].y) * Self.coupling
                    - velocities[i].y * Self.damping
                    + dir.y * tremble * sin(clock * 40 + Double(i))
            }
            for i in 0..<Self.count {
                velocities[i].x += accel[i].x * h
                velocities[i].y += accel[i].y * h
                points[i].x += velocities[i].x * h
                points[i].y += velocities[i].y * h
                // However hard the hit, the skin never comes away
                // from the body it wraps (Tako: 0.62 radii).
                let away = points[i] - rest[i]
                let limit = radius * 0.62
                if away.length > limit {
                    points[i] = rest[i] + away.unit * limit
                    velocities[i] = velocities[i] * 0.5
                }
            }
        }
    }

    /// Impulse at one outline point (poke / landing kick): nearby
    /// points take a share, so the dent is local and wobbles out.
    mutating func kick(at index: Int, velocity: PetPoint) {
        for offset in -3...3 {
            let i = (index + offset + Self.count) % Self.count
            let falloff = 1 - Double(abs(offset)) / 4
            velocities[i].x += velocity.x * falloff
            velocities[i].y += velocity.y * falloff
        }
    }

    /// Whole-body startle: every point pushed out, unevenly, so
    /// the outline wobbles instead of pulsing cleanly (Tako kick).
    mutating func kickAll(strength: Double, phase: Double) {
        for i in 0..<Self.count {
            let a = Double(i) / Double(Self.count) * 2 * .pi
            let dir = PetPoint(x: cos(a), y: sin(a))
            velocities[i] = velocities[i]
                + dir * (strength * (0.72 + 0.28 * sin(a * 3 + phase)))
        }
    }

    /// One side meets something: that side flattens and the rest
    /// bulges, then the skin springs back (Tako squash-towards).
    /// `side` points from the body toward the surface.
    mutating func squashTowards(side: PetPoint, strength: Double) {
        let s = side.unit
        for i in 0..<Self.count {
            let a = Double(i) / Double(Self.count) * 2 * .pi
            let dir = PetPoint(x: cos(a), y: sin(a))
            let facing = dir.x * s.x + dir.y * s.y
            velocities[i] = velocities[i]
                + s * (-strength * max(0, facing))
                + dir * (strength * 0.3 * (1 - abs(facing)))
        }
    }
}

/// Three attach strands (Tako's grip): they shoot out one after
/// another when the pet sticks to a window, stretch out as feelers
/// toward a candidate edge while it is carried near one, thin and
/// snap one by one when it is pulled too far from its anchors, and
/// snap back in when torn off. Reach 0 = tucked in, 1 = fully stuck.
struct GooStrands: Equatable {
    static let count = 3
    /// Anchor distance (pt, body centre to anchor) at which each
    /// strand lets go while being pulled off. The middle strand
    /// holds longest, as in Tako (62/96/78 at radius 15, scaled to
    /// Resona's larger body and shorter grip).
    static let snapLimits: [Double] = [88, 122, 100]
    var reach: [Double] = [0, 0, 0]
    var velocity: [Double] = [0, 0, 0]
    private(set) var stuck: [Bool] = [false, false, false]
    /// Feeler goal while carried near a candidate edge (0...1),
    /// nil when no edge is in reach.
    private(set) var preview: Double?

    var anyStuck: Bool { stuck.contains(true) }
    var allStuck: Bool { stuck.allSatisfy { $0 } }

    /// Set down on an edge: strands take hold one after another.
    mutating func stick() {
        preview = nil
        for i in 0..<Self.count {
            stuck[i] = true
            reach[i] = max(reach[i], 0.15)
        }
    }

    /// Torn off / detached: every strand lets go and snaps home.
    mutating func tearOff() {
        for i in 0..<Self.count where stuck[i] {
            stuck[i] = false
            velocity[i] = -7
        }
        preview = nil
    }

    mutating func setStuck(_ value: Bool) {
        if value { stick() } else { tearOff() }
    }

    mutating func setPreview(strength: Double?) {
        preview = strength.map { petClamp($0, 0, 1) }
    }

    /// Feeler goal for strand i: further the closer the edge is,
    /// each strand breathing a beat apart (Tako's candidate feelers).
    func goal(_ i: Int, clock: Double) -> Double {
        if stuck[i] { return 1 }
        if let preview {
            return petClamp(preview, 0.3, 0.92)
                * (0.9 + 0.1 * sin(clock * 5 + Double(i) * 2))
        }
        return 0
    }

    /// Advance; `lengths` is the current body-centre-to-anchor
    /// distance per strand while being pulled off (empty when not
    /// stretching). Returns the strands that snapped this step.
    @discardableResult
    mutating func step(dt rawDt: Double, clock: Double = 0,
                       lengths: [Double] = []) -> [Int] {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return [] }
        var snapped: [Int] = []
        for i in 0..<Self.count {
            if stuck[i], i < lengths.count,
               lengths[i] > Self.snapLimits[i] {
                stuck[i] = false
                velocity[i] = -7
                snapped.append(i)
            }
            // Stagger: strand i only starts once the previous one
            // is mostly out (or mostly back), giving the
            // sequential probe / snap feel. Preview feelers and
            // snapped strands move freely.
            let target = goal(i, clock: clock)
            let gate: Double
            if preview != nil || !snapped.isEmpty
                || (stuck[i] && target <= reach[i]) {
                // Preview/snap move freely; a stuck strand that
                // overshot its goal must also settle back freely —
                // gating it on the previous strand (fully out)
                // froze it past the goal forever.
                gate = 1
            } else if target > reach[i] {
                gate = i == 0 ? 1 : petClamp((reach[i - 1] - 0.45) / 0.4, 0, 1)
            } else {
                gate = i == 0 ? 1 : petClamp((0.55 - reach[i - 1]) / 0.4, 0, 1)
            }
            let stiffness = 300.0 * gate
            velocity[i] += ((target - reach[i]) * stiffness
                            - velocity[i] * 19) * dt
            reach[i] += velocity[i] * dt
            if reach[i] < 0 { reach[i] = 0; velocity[i] = 0 }
            if reach[i] > 1.08 { reach[i] = 1.08; velocity[i] = 0 }
        }
        return snapped
    }

    var isSettled: Bool {
        (0..<Self.count).allSatisfy { i in
            abs(reach[i] - goal(i, clock: 0)) < 0.03
                && abs(velocity[i]) < 0.4
        }
    }
}
