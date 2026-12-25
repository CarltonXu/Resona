import Foundation

// MARK: - Presentation slice pure logic (blueprint §2.6 / §5.3 slice 5)
//
// Everything in this file is Foundation-only so Tests/CoreTests can cover
// it without AppKit/SwiftUI: multi-screen window clamping, overlay content
// geometry, subtitle scroll-follow policy, desktop-pet physics (throw /
// bounce / squash, tentacle springs), the pet behaviour state machine,
// head-pat detection, body hit-testing and frame-rate policy. The AppKit /
// SwiftUI layer (OctopusPet.swift, SubtitleOverlay.swift) only interprets
// these values; it owns no copies of the rules.

// MARK: Geometry primitives (screen coordinates, y-up like AppKit)

struct PetPoint: Equatable {
    var x: Double
    var y: Double
    static let zero = PetPoint(x: 0, y: 0)

    static func + (a: PetPoint, b: PetPoint) -> PetPoint {
        PetPoint(x: a.x + b.x, y: a.y + b.y)
    }
    static func - (a: PetPoint, b: PetPoint) -> PetPoint {
        PetPoint(x: a.x - b.x, y: a.y - b.y)
    }
    static func * (a: PetPoint, k: Double) -> PetPoint {
        PetPoint(x: a.x * k, y: a.y * k)
    }
    var length: Double { hypot(x, y) }
    var unit: PetPoint {
        let l = length
        return l < 0.001 ? PetPoint(x: 1, y: 0) : PetPoint(x: x / l, y: y / l)
    }
    /// Left-hand normal (rotate 90 degrees counter-clockwise, y-up).
    var normal: PetPoint { PetPoint(x: -y, y: x) }
}

func petMix(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}
func petMix(_ a: PetPoint, _ b: PetPoint, _ t: Double) -> PetPoint {
    PetPoint(x: petMix(a.x, b.x, t), y: petMix(a.y, b.y, t))
}
func petClamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
    min(hi, max(lo, x))
}

struct PetSize: Equatable {
    var width: Double
    var height: Double
}

struct PetRect: Equatable {
    var origin: PetPoint
    var size: PetSize
    var minX: Double { origin.x }
    var minY: Double { origin.y }
    var maxX: Double { origin.x + size.width }
    var maxY: Double { origin.y + size.height }
    var midX: Double { origin.x + size.width / 2 }
    var midY: Double { origin.y + size.height / 2 }

    func intersectionArea(with other: PetRect) -> Double {
        let w = min(maxX, other.maxX) - max(minX, other.minX)
        let h = min(maxY, other.maxY) - max(minY, other.minY)
        return (w > 0 && h > 0) ? w * h : 0
    }

    func contains(_ point: PetPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

enum PresentationGeometry {
    /// Clamp a window frame into the visible area of the screen it overlaps
    /// most. If it overlaps no screen (display unplugged, stale restored
    /// origin), pick the screen whose centre is nearest so the window comes
    /// back on-screen instead of staying lost. A frame larger than the
    /// screen is pinned to the screen's min edge (never pushed negative).
    static func clamp(frame: PetRect, into screens: [PetRect],
                      margin: Double = 8) -> PetRect {
        guard let screen = bestScreen(for: frame, in: screens) else { return frame }
        var out = frame
        out.origin.x = clampAxis(origin: frame.origin.x, length: frame.size.width,
                                 screenMin: screen.minX, screenMax: screen.maxX,
                                 margin: margin)
        out.origin.y = clampAxis(origin: frame.origin.y, length: frame.size.height,
                                 screenMin: screen.minY, screenMax: screen.maxY,
                                 margin: margin)
        return out
    }

    static func bestScreen(for frame: PetRect, in screens: [PetRect]) -> PetRect? {
        guard !screens.isEmpty else { return nil }
        var best: PetRect?
        var bestArea = 0.0
        for screen in screens {
            let area = frame.intersectionArea(with: screen)
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        if let best { return best }
        // No overlap at all: nearest centre wins.
        return screens.min { a, b in
            distanceSquared(frame, a) < distanceSquared(frame, b)
        }
    }

    private static func distanceSquared(_ frame: PetRect, _ screen: PetRect) -> Double {
        let dx = frame.midX - screen.midX
        let dy = frame.midY - screen.midY
        return dx * dx + dy * dy
    }

    private static func clampAxis(origin: Double, length: Double,
                                  screenMin: Double, screenMax: Double,
                                  margin: Double) -> Double {
        let low = screenMin + margin
        let high = screenMax - length - margin
        if high <= low { return screenMin + margin }
        return min(max(origin, low), high)
    }

    /// Overlay compact content width. The panel is exactly `panelWidth`
    /// wide and the SwiftUI content carries `padding` on both sides, so the
    /// content frame must be panelWidth - 2*padding. (The old code framed
    /// content at the full panel width and then padded it, making the
    /// content 16pt wider than the window and clipping both edges.)
    static func overlayContentWidth(panelWidth: Double, padding: Double = 8) -> Double {
        max(0, panelWidth - 2 * padding)
    }
}

// MARK: - Subtitle scroll-follow policy
//
// Auto-scroll only while the reader is pinned to the bottom. Scrolling up
// to re-read pauses following; returning to (near) the bottom resumes it.
// Content growth alone never re-pins a reader who scrolled away.

struct ScrollFollowState: Equatable {
    private(set) var isPinnedToBottom = true
    /// Distance from the bottom (pt) still counted as "at the bottom".
    static let pinThreshold: Double = 28

    /// Feed the current distance between the content's bottom edge and the
    /// viewport's bottom edge. Negative/zero means the bottom is visible.
    mutating func observe(distanceFromBottom: Double) {
        isPinnedToBottom = distanceFromBottom <= Self.pinThreshold
    }

    func shouldAutoScroll(autoScrollEnabled: Bool) -> Bool {
        autoScrollEnabled && isPinnedToBottom
    }

    mutating func reset() { isPinnedToBottom = true }
}

/// Grace window after content growth during which distance
/// *increases* are ignored (growth inflates distance before the
/// follow-scroll lands). The window is anchored at the first
/// change and is NOT extended by later changes: continuous
/// partial updates used to renew it forever, starving the
/// re-observation that honours a reader who scrolled up
/// (PR #7 review). Times are seconds on any monotonic clock.
struct ScrollGraceWindow: Equatable {
    static let duration: Double = 0.45
    private(set) var until: Double = -Double.infinity

    func isActive(now: Double) -> Bool { now < until }

    /// Record a content change. Returns true when a new window
    /// opened (caller should schedule one re-observation at
    /// `until`); changes inside an active window change nothing.
    @discardableResult
    mutating func contentChanged(now: Double) -> Bool {
        guard now >= until else { return false }
        until = now + Self.duration
        return true
    }
}

/// Accidental-stop confirmation lifetime (PR #7 review): the
/// confirm menu must never outlive the session it was opened
/// for, nor linger indefinitely — a stale confirmation could
/// stop the *next* recording.
enum ConfirmStopPolicy {
    static let timeout: Double = 10

    static func shouldClear(isActive: Bool, elapsed: Double) -> Bool {
        !isActive || elapsed >= timeout
    }
}

// MARK: - Pet activity preference

enum PetActivityLevel: String, Equatable {
    /// Reacts (eyes, pat, drag, throw) but never crawls on its own.
    case quiet
    /// Crawls / perches on its own within bounded range and frequency.
    case lively

    static func from(rawValue: String?) -> PetActivityLevel {
        PetActivityLevel(rawValue: rawValue ?? "") ?? .lively
    }

    var mayCrawl: Bool { self == .lively }
}

// MARK: - Pet physics: throw, gravity, bounce, landing squash
//
// Coordinates are panel-origin points in screen space (y up). The floor is
// the bottom of the current screen's visible frame; side walls are its
// left/right edges. Integration is semi-implicit Euler with a clamped dt
// so a stalled frame cannot tunnel the pet through the floor.

/// One collision this step: which surface, how hard, and the
/// surface normal pointing back into the room (y-up). Tako tiers:
/// a floor hit over 420 sprays goo, over 1500 it goes dizzy; a
/// wall/ceiling hit over 620 splats and sticks for a while.
enum PetImpactKind: Equatable { case floor, wall, ceiling }
struct PetImpact: Equatable {
    var kind: PetImpactKind
    var speed: Double
    var normal: PetPoint
    var isSplat: Bool { kind != .floor && speed > PetPhysicsState.splatSpeed }
    var sprays: Bool { speed > 420 }
    var dizzying: Bool { speed > 1500 }
}

struct PetPhysicsState: Equatable {
    var position: PetPoint
    var velocity: PetPoint  // pt/s
    /// 1 = resting shape; < 1 squashed flat, > 1 stretched tall.
    var squash: Double = 1
    var squashVelocity: Double = 0
    var isResting = true

    static let gravity: Double = -1700        // pt/s^2 (Tako's fall)
    static let wallRestitution: Double = 0.4
    static let floorRestitution: Double = 0.3
    static let ceilingRestitution: Double = 0.3
    static let floorFriction: Double = 0.72   // horizontal keep factor per bounce
    static let restSpeed: Double = 90         // below this a bounce settles
    static let splatSpeed: Double = 620       // wall/ceiling hit that sticks
    static let maxStep: Double = 1.0 / 30.0

    mutating func throwWith(velocity: PetPoint) {
        self.velocity = velocity
        isResting = false
        squash = 1.12  // stretch in the throw direction, springs back
        squashVelocity = 0
    }

    /// Advance one step inside `bounds` (the area the panel origin may
    /// occupy). `floorY` may sit above the bounds floor when the pet
    /// lands on a window top. Returns the hardest impact this step.
    @discardableResult
    mutating func step(dt rawDt: Double, bounds: PetRect,
                       floorY: Double? = nil) -> PetImpact? {
        let dt = min(max(rawDt, 0), Self.maxStep)
        stepSquashSpring(dt: dt)
        guard !isResting, dt > 0 else { return nil }

        velocity.y += Self.gravity * dt
        // Air drag, stronger once settled (Tako: pow(0.55, dt) flying).
        velocity.x *= pow(0.55, dt)
        position.x += velocity.x * dt
        position.y += velocity.y * dt

        var impact: PetImpact?
        func record(_ candidate: PetImpact) {
            if candidate.speed > (impact?.speed ?? 0) { impact = candidate }
        }
        if position.x < bounds.minX {
            position.x = bounds.minX
            if velocity.x < 0 {
                record(PetImpact(kind: .wall, speed: -velocity.x,
                                 normal: PetPoint(x: 1, y: 0)))
                velocity.x = -velocity.x * Self.wallRestitution
            }
        } else if position.x > bounds.maxX {
            position.x = bounds.maxX
            if velocity.x > 0 {
                record(PetImpact(kind: .wall, speed: velocity.x,
                                 normal: PetPoint(x: -1, y: 0)))
                velocity.x = -velocity.x * Self.wallRestitution
            }
        }
        if position.y > bounds.maxY {
            position.y = bounds.maxY
            if velocity.y > 0 {
                record(PetImpact(kind: .ceiling, speed: velocity.y,
                                 normal: PetPoint(x: 0, y: -1)))
                velocity.y = -velocity.y * Self.ceilingRestitution
            }
        }

        let floor = max(bounds.minY, floorY ?? bounds.minY)
        if position.y <= floor {
            position.y = floor
            if velocity.y < 0 {
                let speed = -velocity.y
                record(PetImpact(kind: .floor, speed: speed,
                                 normal: PetPoint(x: 0, y: 1)))
                squash = max(0.62, 1 - min(0.38, speed / 2400))
                squashVelocity = 0
                velocity.y = speed * Self.floorRestitution
                velocity.x *= Self.floorFriction
                if velocity.y < Self.restSpeed {
                    velocity = .zero
                    isResting = true
                }
            }
        }
        return impact
    }

    /// Squash is a damped spring back to 1 (landing squash-and-stretch).
    private mutating func stepSquashSpring(dt: Double) {
        guard dt > 0 else { return }
        let stiffness = 300.0
        let damping = 13.5   // under-damped: squash overshoots into a wobble
        let accel = -stiffness * (squash - 1) - damping * squashVelocity
        squashVelocity += accel * dt
        squash += squashVelocity * dt
        if abs(squash - 1) < 0.001 && abs(squashVelocity) < 0.01 {
            squash = 1
            squashVelocity = 0
        }
    }

    var squashSettled: Bool { squash == 1 && squashVelocity == 0 }
}

/// One tentacle tip as a damped spring chasing a moving anchor: drags and
/// throws make tentacles lag and overshoot instead of moving rigidly.
struct TentacleSpring: Equatable {
    var value: Double = 0
    var velocity: Double = 0

    mutating func step(dt rawDt: Double, target: Double,
                       stiffness: Double = 90, damping: Double = 9) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return }
        let accel = -stiffness * (value - target) - damping * velocity
        velocity += accel * dt
        value += velocity * dt
    }
}

// MARK: - Soft-body feel (goo redesign)
//
// The stiff look came from rigid transforms: the panel tracked the
// cursor 1:1, the face was glued to the dome, tentacles shared one
// lag value. These springs give the body its own motion: the panel
// chases the cursor on a spring while carried, the face sloshes
// inside the dome under acceleration, and each tentacle tip chases
// its anchor with its own phase. Parameters are tuned constants —
// adjust here, not in the view.

/// Panel-origin spring used while dragging: the pet is carried, not
/// teleported — it lags, stretches toward the cursor and settles
/// with a small overshoot on release.
struct PetDragSpring: Equatable {
    var position: PetPoint
    var velocity: PetPoint = .zero
    static let stiffness: Double = 260
    static let damping: Double = 26   // zeta ~0.8: quick, slight overshoot

    mutating func step(dt rawDt: Double, target: PetPoint,
                       stiffness: Double = PetDragSpring.stiffness,
                       damping: Double = PetDragSpring.damping) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return }
        // Sub-step so a 60Hz frame stays stable at this stiffness.
        let steps = 2
        let h = dt / Double(steps)
        for _ in 0..<steps {
            velocity.x += ((target.x - position.x) * stiffness
                           - velocity.x * damping) * h
            velocity.y += ((target.y - position.y) * stiffness
                           - velocity.y * damping) * h
            position.x += velocity.x * h
            position.y += velocity.y * h
        }
    }
}

/// Face slosh: offset of the face inside the dome, driven by the
/// body's acceleration (drag, throw, landing). Bounded so the face
/// never leaves the body.
struct PetFaceSlosh: Equatable {
    var offset: PetPoint = .zero
    var velocity: PetPoint = .zero
    static let stiffness: Double = 240
    static let damping: Double = 15
    static let maxOffset: Double = 7

    mutating func step(dt rawDt: Double, bodyAcceleration: PetPoint) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return }
        let drive = 0.012
        velocity.x += (-Self.stiffness * offset.x - Self.damping * velocity.x
                       - bodyAcceleration.x * drive) * dt
        velocity.y += (-Self.stiffness * offset.y - Self.damping * velocity.y
                       - bodyAcceleration.y * drive) * dt
        offset.x += velocity.x * dt
        offset.y += velocity.y * dt
        let length = hypot(offset.x, offset.y)
        if length > Self.maxOffset {
            offset.x *= Self.maxOffset / length
            offset.y *= Self.maxOffset / length
        }
    }

    var isSettled: Bool {
        abs(offset.x) < 0.05 && abs(offset.y) < 0.05
            && abs(velocity.x) < 0.5 && abs(velocity.y) < 0.5
    }
}

/// Per-tentacle tip springs: each tip chases its sway anchor with a
/// phase-shifted spring, so tentacles ripple instead of swinging
/// as one rigid fan.
struct PetTentacleField: Equatable {
    static let count = 6
    var springs: [TentacleSpring] = Array(repeating: TentacleSpring(), count: count)

    mutating func step(dt: Double, targets: [Double]) {
        for i in springs.indices {
            let target = i < targets.count ? targets[i] : 0
            // Outer tentacles are floppier than inner ones.
            let edge = abs(Double(i) - 2.5) / 2.5
            springs[i].step(dt: dt, target: target,
                            stiffness: 130 - edge * 55,
                            damping: 10.5 - edge * 2.5)
        }
    }

    func offset(_ index: Int) -> Double {
        springs.indices.contains(index) ? springs[index].value : 0
    }
}

enum PetEasing {
    /// Overshoot ease for the attach latch: slides in, settles a
    /// touch past the spot, comes back — the "it grabbed on" feel.
    static func easeOutBack(_ t: Double, overshoot: Double = 1.4) -> Double {
        let x = min(max(t, 0), 1) - 1
        return 1 + (overshoot + 1) * x * x * x + overshoot * x * x
    }

    static func smoothstep(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// Crawl speed profile: ease in, cruise, ease out (fraction of
    /// the way to the target), replacing constant-speed gliding.
    static func crawlSpeedFactor(progress: Double) -> Double {
        let p = min(max(progress, 0), 1)
        return 0.25 + 0.75 * sin(p * .pi)
    }
}

/// Smooth eyelid factor (1 = open, 0 = shut) with an irregular blink
/// rhythm, replacing the hard periodic blink toggle.
enum PetBlink {
    static func lidFactor(time t: Double) -> Double {
        // One blink per 3.7s cycle, lids sweeping shut and open.
        let cycle = 3.7
        let phase = t.truncatingRemainder(dividingBy: cycle)
        let blinkStart = 3.42
        guard phase > blinkStart else { return 1 }
        let u = (phase - blinkStart) / (cycle - blinkStart)  // 0...1
        return abs(cos(u * .pi))
    }
}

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

// MARK: - Pet behaviour state machine
//
// Bounded autonomy: crawling only when the activity level allows it, never
// while recording / menu open / hovered / dragged; each crawl is short and
// followed by a long cooldown; long inactivity falls asleep. Randomness is
// injected (unit value) so transitions are deterministic in tests.

enum PetBehaviour: Equatable {
    case idle
    case crawling(direction: Double)   // -1 left, +1 right
    case perched                       // sitting at an edge / Dock area
    case sleeping
    case dragged
    case thrown
    case reacting                      // pat / drop / landing delight
}

struct PetBehaviourContext: Equatable {
    var activity: PetActivityLevel = .lively
    var isRecording = false
    var isMenuOpen = false
    var isHovered = false
    var isDropTargeted = false
    /// Attached to a window edge (blueprint §2.9): the pet is
    /// watching, so it neither crawls away nor falls asleep.
    var isAttached = false
}

enum PetBehaviourAction: Equatable {
    case none
    case startCrawl(direction: Double)
    case stopCrawl
    case perch
    case fallAsleep
    case wakeUp
}

struct PetBehaviourMachine: Equatable {
    private(set) var state: PetBehaviour = .idle
    private(set) var stateTime: Double = 0
    private(set) var crawlCooldown: Double = 0
    private(set) var idleTime: Double = 0

    static let crawlMinDuration: Double = 2.5
    static let crawlMaxDuration: Double = 5
    static let perchDuration: Double = 9
    static let reactDuration: Double = 1.4
    static let sleepAfterIdle: Double = 90
    static let crawlCooldownRange: ClosedRange<Double> = 35...80
    /// Chance per eligible idle second of deciding to crawl (lively only).
    static let crawlChancePerSecond: Double = 0.05

    private var crawlDuration: Double = 3

    /// Whether autonomous movement is currently allowed at all.
    static func mayMoveAutonomously(_ context: PetBehaviourContext) -> Bool {
        context.activity.mayCrawl
            && !context.isRecording
            && !context.isMenuOpen
            && !context.isHovered
            && !context.isDropTargeted
            && !context.isAttached
    }

    mutating func tick(dt: Double, context: PetBehaviourContext,
                       randomUnit: Double) -> PetBehaviourAction {
        guard dt > 0 else { return .none }
        stateTime += dt
        crawlCooldown = max(0, crawlCooldown - dt)

        switch state {
        case .dragged, .thrown:
            idleTime = 0
            return .none
        case .reacting:
            idleTime = 0
            if stateTime >= Self.reactDuration {
                enter(.idle)
            }
            return .none
        case .sleeping:
            if context.isHovered || context.isRecording || context.isMenuOpen
                || context.isAttached {
                enter(.idle)
                idleTime = 0
                return .wakeUp
            }
            return .none
        case .crawling:
            idleTime = 0
            // Recording / menu / hover interrupts a crawl immediately:
            // the pet stays put and keeps quiet company.
            if !Self.mayMoveAutonomously(context) {
                enter(.idle)
                armCooldown(randomUnit: randomUnit)
                return .stopCrawl
            }
            if stateTime >= crawlDuration {
                enter(.perched)
                return .perch
            }
            return .none
        case .perched:
            idleTime += dt
            if context.isRecording || context.isMenuOpen {
                enter(.idle)
                armCooldown(randomUnit: randomUnit)
                return .none
            }
            if stateTime >= Self.perchDuration {
                enter(.idle)
                armCooldown(randomUnit: randomUnit)
            }
            return .none
        case .idle:
            if context.isRecording || context.isMenuOpen || context.isHovered
                || context.isAttached {
                idleTime = 0
            } else {
                idleTime += dt
            }
            if idleTime >= Self.sleepAfterIdle && !context.isRecording
                && !context.isAttached {
                enter(.sleeping)
                return .fallAsleep
            }
            if Self.mayMoveAutonomously(context), crawlCooldown <= 0,
               randomUnit < Self.crawlChancePerSecond * dt {
                let direction = randomUnit < Self.crawlChancePerSecond * dt / 2 ? -1.0 : 1.0
                crawlDuration = Self.crawlMinDuration
                    + (Self.crawlMaxDuration - Self.crawlMinDuration)
                    * min(1, randomUnit / max(Self.crawlChancePerSecond * dt, 0.0001))
                enter(.crawling(direction: direction))
                return .startCrawl(direction: direction)
            }
            return .none
        }
    }

    // User-driven transitions (always win over autonomy).

    mutating func beginDrag() { enter(.dragged); idleTime = 0 }
    mutating func beginThrow() { enter(.thrown); idleTime = 0 }
    mutating func landed() {
        enter(.reacting)
        idleTime = 0
    }
    mutating func react() {
        if state != .dragged && state != .thrown {
            enter(.reacting)
        }
        idleTime = 0
    }
    mutating func wake() {
        if state == .sleeping { enter(.idle) }
        idleTime = 0
    }
    /// Crawl target reached before the duration elapsed: perch there.
    mutating func finishCrawl() {
        if case .crawling = state { enter(.perched) }
    }
    /// Activity switched to quiet (or pet hidden): stop any crawl now.
    mutating func cancelAutonomy() {
        if case .crawling = state { enter(.idle) }
        if state == .perched { enter(.idle) }
    }

    private mutating func enter(_ next: PetBehaviour) {
        state = next
        stateTime = 0
    }

    private mutating func armCooldown(randomUnit: Double) {
        let span = Self.crawlCooldownRange.upperBound - Self.crawlCooldownRange.lowerBound
        crawlCooldown = Self.crawlCooldownRange.lowerBound
            + span * min(max(randomUnit, 0), 1)
    }
}

// MARK: - Head-pat detection
//
// A pat is the cursor scrubbing back and forth over the head zone: several
// horizontal direction reversals within a short window. A single pass or a
// slow drift does not count.

struct HeadPatDetector: Equatable {
    private var lastX: Double?
    private var lastDirection: Double = 0
    private var reversals: [Double] = []   // timestamps
    private(set) var lastPatAt: Double = -1_000

    static let requiredReversals = 3
    static let window: Double = 1.6
    static let minTravel: Double = 7       // pt between reversals
    static let cooldown: Double = 2.5

    private var anchorX: Double?

    /// Feed a cursor sample; `inHeadZone` gates samples to the head area.
    /// Returns true exactly once when a pat is recognised.
    mutating func feed(x: Double, time: Double, inHeadZone: Bool) -> Bool {
        guard inHeadZone else {
            lastX = nil
            anchorX = nil
            lastDirection = 0
            return false
        }
        defer { lastX = x }
        guard let previous = lastX else {
            anchorX = x
            return false
        }
        let dx = x - previous
        guard abs(dx) > 0.5 else { return false }
        let direction = dx > 0 ? 1.0 : -1.0
        if anchorX == nil { anchorX = previous }
        if lastDirection != 0, direction != lastDirection,
           let anchor = anchorX, abs(previous - anchor) >= Self.minTravel {
            reversals.append(time)
            anchorX = previous
        } else if lastDirection == 0 {
            anchorX = previous
        }
        lastDirection = direction
        reversals.removeAll { time - $0 > Self.window }
        if reversals.count >= Self.requiredReversals,
           time - lastPatAt >= Self.cooldown {
            lastPatAt = time
            reversals.removeAll()
            return true
        }
        return false
    }
}

// MARK: - Body hit-testing (transparent-area click-through)
//
// Normalised sprite coordinates: (0,0) top-left, (1,1) bottom-right of the
// sprite frame. Only the head dome, ear cups and tentacle band count as
// "the pet"; everything else lets clicks pass through.

enum PetHitTest {
    static func isOnBody(normalizedX x: Double, normalizedY y: Double) -> Bool {
        // Goo body (radius 30 in the 160x140 sprite, centre y 0.46
        // from the bottom = 0.54 from the top; legs reach 1.6 radii
        // below the centre, Tako's stance).
        if ellipse(x, y, cx: 0.5, cy: 0.54, rx: 0.21, ry: 0.24) { return true }
        // Ear cups.
        if ellipse(x, y, cx: 0.31, cy: 0.52, rx: 0.055, ry: 0.09) { return true }
        if ellipse(x, y, cx: 0.69, cy: 0.52, rx: 0.055, ry: 0.09) { return true }
        // Leg band under the body.
        if y >= 0.72 && y <= 0.94 && x >= 0.28 && x <= 0.72 {
            // Taper the corners so the far corners stay click-through.
            let cornerCut = 0.28 + max(0, y - 0.88) * 0.9
            if x >= cornerCut && x <= 1 - cornerCut { return true }
        }
        return false
    }

    private static func ellipse(_ x: Double, _ y: Double,
                                cx: Double, cy: Double,
                                rx: Double, ry: Double) -> Bool {
        let nx = (x - cx) / rx
        let ny = (y - cy) / ry
        return nx * nx + ny * ny <= 1
    }

    /// Head zone for pat detection (top of the dome).
    static func isOnHead(normalizedX x: Double, normalizedY y: Double) -> Bool {
        ellipse(x, y, cx: 0.5, cy: 0.46, rx: 0.19, ry: 0.20)
    }
}

// MARK: - Goo particles (drops, stains, ink)
//
// Tako's bits of goo: sprayed drops that fall and fade, stains
// left on the glass where a strand snapped (sliding down it), and
// the ink cloud it squirts when poked too much or startled awake.
// Coordinates are sprite points, y-up.

struct PetParticles: Equatable {
    struct Drop: Equatable {
        var position: PetPoint
        var velocity: PetPoint
        var radius: Double
        var life: Double
    }
    struct Stain: Equatable {
        var position: PetPoint
        var radius: Double
        var life: Double
    }
    struct Ink: Equatable {
        var position: PetPoint
        var velocity: PetPoint
        var radius: Double
        var life: Double
    }
    var drops: [Drop] = []
    var stains: [Stain] = []
    var ink: [Ink] = []

    var isEmpty: Bool { drops.isEmpty && stains.isEmpty && ink.isEmpty }

    /// A fan of drops along `direction` (landing spray, strand
    /// snap, poke puff). `randoms` are unit values for radii.
    mutating func spray(at point: PetPoint, count: Int, speed: Double,
                        along direction: PetPoint,
                        randoms: [Double] = []) {
        let d = direction.unit
        for i in 0..<count {
            let spread = Double(i) - Double(count - 1) / 2
            let vel = d * speed + d.normal * (spread * speed * 0.55)
                + PetPoint(x: 0, y: 40)
            let u = i < randoms.count ? randoms[i] : 0.5
            drops.append(Drop(position: point, velocity: vel,
                              radius: 1.2 + u * 1.4, life: 0.8))
        }
    }

    /// Scared or fed up: a cloud of ink away from the threat.
    mutating func squirt(from center: PetPoint, awayFrom threat: PetPoint,
                         randoms: [Double] = []) {
        let d = (center - threat).unit
        for i in 0..<8 {
            let u = { (k: Int) in
                randoms.indices.contains(i * 4 + k) ? randoms[i * 4 + k] : 0.5
            }
            let spread = PetPoint(x: (u(0) * 2 - 1) * 70,
                                  y: (u(1) * 2 - 1) * 70)
            ink.append(Ink(
                position: center,
                velocity: d * (80 + u(2) * 160) + spread,
                radius: 3 + u(3) * 3,
                life: 0.9 + u(0) * 0.6))
        }
    }

    mutating func stain(at point: PetPoint) {
        stains.append(Stain(position: point, radius: 4.2, life: 1.5))
    }

    mutating func step(dt rawDt: Double) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return }
        for i in drops.indices.reversed() {
            drops[i].velocity.y -= 1100 * dt
            drops[i].position = drops[i].position + drops[i].velocity * dt
            drops[i].life -= dt
            if drops[i].life < 0 || drops[i].position.y < -10 {
                drops.remove(at: i)
            }
        }
        for i in stains.indices.reversed() {
            stains[i].life -= dt
            stains[i].position.y -= dt * 7   // slides down the glass
            if stains[i].life < 0 { stains.remove(at: i) }
        }
        for i in ink.indices.reversed() {
            ink[i].life -= dt
            ink[i].position = ink[i].position + ink[i].velocity * dt
            ink[i].velocity = ink[i].velocity * pow(0.08, dt)
            ink[i].radius += dt * 10
            if ink[i].life < 0 { ink.remove(at: i) }
        }
    }
}

// MARK: - Face turn (side-on head)
//
// Holding on to a window's edge it turns its head part way to the
// window, to show itself side on; anywhere else it faces out.
// A point on the front of the head (x, y in radii from its
// middle) comes round with the turn and narrows (Tako `turned`).

enum PetFaceTurn {
    static let sideTurn: Double = 0.55

    static func turned(x: Double, y: Double, turn: Double)
        -> (x: Double, squeeze: Double) {
        guard abs(turn) > 0.001 else { return (x, 1) }
        let z = max(0.3, max(0, 1 - x * x - y * y).squareRoot())
        return (x * cos(turn) + z * sin(turn),
                petClamp(cos(turn) - x * sin(turn) / z, 0.3, 1.3))
    }
}

// MARK: - Window-top platforms
//
// A thrown pet can land and stand on a window's top edge, wander
// there, and be carried by the window (Tako's platforms). Pure
// selection here; enumeration stays in the perception service.

struct PetPlatform: Equatable {
    var windowID: UInt32
    var frame: PetRect   // AppKit screen coordinates, y-up
}

enum PetPlatforms {
    /// The platform whose top the feet crossed this step while
    /// falling, highest first. Feet are a point (sprite centre x,
    /// feet y); the crossing must start above the top edge.
    static func landing(feetX: Double, previousFeetY: Double,
                        newFeetY: Double,
                        platforms: [PetPlatform]) -> PetPlatform? {
        platforms
            .filter { p in
                feetX > p.frame.minX + 4 && feetX < p.frame.maxX - 4
                    && previousFeetY >= p.frame.maxY - 3
                    && newFeetY <= p.frame.maxY
            }
            .max { $0.frame.maxY < $1.frame.maxY }
    }
}

// MARK: - Mood, expressions and idle mischief (Tako's pet life)
//
// The dynamic expressions Carlton asked for, as pure logic: happy
// (eyes squeezed to arcs, wide open smile), oops (sag, sweat,
// sideways look), guilty (whistling, looking anywhere but at you),
// smirk under heavy lids, dizzy spirals after a hard landing or a
// shake, the yawn-stretch, the puddle, peeking, and the small
// things it does on its own — attached glances and window pats,
// free glances, hops, high-fives and doodles. Randomness is
// injected (unit values) so tests are deterministic. The view
// renders; the controller gates eligibility (never while
// recording / quiet / menu open / dragged).

enum PetIdleAct: Equatable {
    case yawnStretch
    case hop
    case glance(direction: Double)
    case smirk
    case puddle
    case peek
    case highFive
    case doodle
    case attachedGlance
    case attachedSmirk
    case attachedKick
    case attachedPat
}

enum PetPokeReaction: Equatable {
    case squashTowards
    case bounceLook
    case hop
    case stretchLook
    case inkPuff
}

struct PetMoodContext: Equatable {
    /// Free-standing and allowed to play (lively, not recording,
    /// no menu, not hovered/dragged/drop-targeted).
    var mayPlayFree = false
    /// Attached and allowed its attached glances/pats.
    var mayPlayAttached = false
    var isSleeping = false
    /// Recording started or activity switched to quiet: cancel any
    /// autonomous play already in flight (scene / puddle / peek),
    /// not just stop new acts from falling due. Distinct from the
    /// mayPlay flags, which also drop for hover/menu — a peek must
    /// survive being hovered (it ducks further).
    var playForbidden = false
}

struct PetMoodMachine: Equatable {
    private(set) var clock: Double = 0
    private(set) var happyUntil: Double = 0
    private(set) var oopsUntil: Double = 0
    private(set) var guiltyUntil: Double = 0
    private(set) var smirkUntil: Double = 0
    private(set) var dizzyUntil: Double = 0
    private(set) var puddleUntil: Double = 0
    private(set) var tallUntil: Double = 0
    private(set) var peekUntil: Double = 0
    private(set) var lookUntil: Double = 0
    private(set) var lookDirection = PetPoint(x: 1, y: 0)
    /// Eye-widening pop, decays over ~0.8s (Tako `pop`).
    private(set) var pop: Double = 0
    /// Current idle scene (high-five / doodle), if any.
    private(set) var scene: PetIdleAct?
    private(set) var sceneUntil: Double = 0
    private(set) var sceneSide: Double = 1

    private var nextAct: Double = 6
    private var nextScene: Double = 45
    private var lastSceneWasHighFive = false
    private var lastPoke = -1
    private var shakes: [Double] = []
    private var lastShakeSign: Double = 0

    var isHappy: Bool { clock < happyUntil }
    var isOops: Bool { clock < oopsUntil }
    var isGuilty: Bool { clock < guiltyUntil }
    var isSmirking: Bool { clock < smirkUntil }
    var isDizzy: Bool { clock < dizzyUntil }
    var isPuddle: Bool { clock < puddleUntil }
    var isYawning: Bool { clock < tallUntil }
    var isPeeking: Bool { clock < peekUntil }
    var isLookingAside: Bool { clock < lookUntil }

    /// Heavy upper lids: up to something (reaching, smirking),
    /// bashful, puddle-flat, or reading the attached window.
    func heavyGoal(reaching: Bool, reading: Bool) -> Double {
        if isPuddle { return 0.42 }
        if reaching || isSmirking { return 0.36 }
        if isOops { return 0.3 }
        if isPeeking { return 0.28 }
        if reading { return 0.2 }
        return 0
    }

    mutating func celebrate() {
        happyUntil = clock + 1.5
        pop = max(pop, 0.6)
        lookUntil = 0
    }

    mutating func fumble() {
        oopsUntil = clock + 2.4
        happyUntil = 0
    }

    mutating func makeDizzy(seconds: Double) {
        dizzyUntil = max(dizzyUntil, clock + seconds)
    }

    mutating func caughtReaching() {
        guiltyUntil = clock + 1.9
    }

    mutating func startPuddle() {
        puddleUntil = clock + 7
    }

    mutating func endPuddle() {
        puddleUntil = 0
    }

    /// A single tap is play, answered at once, never the same
    /// reaction twice running (Tako `poked`).
    mutating func poke(randomUnit: Double) -> PetPokeReaction {
        var pick = min(4, max(0, Int(randomUnit * 5)))
        if pick == lastPoke { pick = (pick + 1) % 5 }
        lastPoke = pick
        switch pick {
        case 0: return .squashTowards
        case 1:
            lookUntil = clock + 0.7
            return .bounceLook
        case 2: return .hop
        case 3:
            tallUntil = clock + 0.45
            lookUntil = clock + 0.6
            return .stretchLook
        default: return .inkPuff
        }
    }

    /// Shaken while held: enough fast direction reversals inside
    /// 1.2s and it gets dizzy. Returns true on the shake that
    /// tips it over.
    mutating func feedDragVelocityX(_ vx: Double) -> Bool {
        let sign: Double = abs(vx) > 420 ? (vx > 0 ? 1 : -1) : 0
        if sign != 0 && sign != lastShakeSign {
            if lastShakeSign != 0 { shakes.append(clock) }
            lastShakeSign = sign
        }
        shakes.removeAll { clock - $0 > 1.2 }
        if shakes.count >= 4 {
            shakes.removeAll()
            makeDizzy(seconds: 3.2)
            return true
        }
        return false
    }

    /// Advance timers; returns an idle act when one falls due and
    /// the context allows play. Acts are bodily only — the view
    /// and controller decide how they move the panel.
    mutating func tick(dt: Double, context: PetMoodContext,
                       randomUnit: Double) -> PetIdleAct? {
        guard dt > 0 else { return nil }
        clock += dt
        pop = max(0, pop - dt * 1.3)
        if context.playForbidden {
            scene = nil
            puddleUntil = 0
            peekUntil = 0
            tallUntil = 0
        }
        if let scene, clock >= sceneUntil {
            _ = scene
            self.scene = nil
        }
        guard !context.isSleeping, !isDizzy, !isGuilty else { return nil }

        if context.mayPlayAttached, clock >= nextAct {
            nextAct = clock + 7 + randomUnit * 11
            switch min(3, Int(randomUnit * 997) % 4) {
            case 0:
                lookUntil = clock + 1.6
                lookDirection = PetPoint(x: -1, y: randomUnit - 0.5)
                return .attachedGlance
            case 1:
                lookUntil = clock + 0.9
                smirkUntil = clock + 0.9
                return .attachedSmirk
            case 2:
                return .attachedKick
            default:
                return .attachedPat
            }
        }

        if context.mayPlayFree, scene == nil, clock >= nextScene {
            // Rare local scenes, alternating (Tako: every 90-150s;
            // Resona's pet is bigger on screen, a touch sooner).
            nextScene = clock + 60 + randomUnit * 60
            lastSceneWasHighFive.toggle()
            let act: PetIdleAct = lastSceneWasHighFive ? .highFive : .doodle
            scene = act
            sceneUntil = clock + (act == .highFive ? 4.5 : 4.8)
            sceneSide = randomUnit < 0.5 ? -1 : 1
            return act
        }

        if context.mayPlayFree, scene == nil, !isPuddle,
           clock >= nextAct {
            nextAct = clock + 9 + randomUnit * 13
            switch min(6, Int(randomUnit * 997) % 7) {
            case 0:
                tallUntil = clock + 1.3
                return .yawnStretch
            case 1:
                return .hop
            case 2:
                peekUntil = clock + 6
                return .peek
            case 3:
                startPuddle()
                return .puddle
            case 4:
                smirkUntil = clock + 2
                lookUntil = clock + 2
                return .smirk
            default:
                lookUntil = clock + 1.4
                lookDirection = PetPoint(
                    x: randomUnit < 0.5 ? 1 : -1,
                    y: randomUnit * 0.7 - 0.5)
                return .glance(direction: lookDirection.x)
            }
        }
        return nil
    }

    /// Cursor came near a puddle: it pulls itself together.
    mutating func disturbPuddle() -> Bool {
        guard isPuddle else { return false }
        puddleUntil = 0
        return true
    }
}

// MARK: - Frame-rate policy (Tako's pace tiers)
//
// `busy`: anything moves, every frame the display gives (60).
// `looking`: only eyes/lids catching up (30). `ambient`: slow
// things only — strands swaying on an edge, a held limb rippling
// (12), attached sway (3). `still`: breath and dreams only; the
// view keeps a low breath rate instead of Tako's paused display
// link + Core Animation breath, because the fixed panel's menu
// and gaze state arrive through SwiftUI updates.

enum PetPace: Equatable {
    case busy
    case looking
    case ambient(Double)
    case still

    var framesPerSecond: Double {
        switch self {
        case .busy: return 60
        case .looking: return 30
        case .ambient(let rate): return rate
        case .still: return 15
        }
    }
}

enum PetFramePolicy {
    static func pace(behaviour: PetBehaviour, isRecording: Bool,
                     isHovered: Bool, isDropTargeted: Bool,
                     isAttached: Bool = false,
                     strandsMoving: Bool = false,
                     moodActive: Bool = false,
                     reaching: Bool = false) -> PetPace {
        switch behaviour {
        case .dragged, .thrown, .crawling, .reacting:
            return .busy
        case .sleeping:
            return .ambient(8)
        case .idle, .perched:
            if isDropTargeted || moodActive || strandsMoving {
                return .busy
            }
            if reaching { return .ambient(12) }
            if isHovered || isRecording { return .looking }
            if isAttached { return .ambient(12) }
            return .still
        }
    }

    static func canvasInterval(behaviour: PetBehaviour, isRecording: Bool,
                               isHovered: Bool, isDropTargeted: Bool) -> Double {
        1.0 / pace(behaviour: behaviour, isRecording: isRecording,
                   isHovered: isHovered,
                   isDropTargeted: isDropTargeted).framesPerSecond
    }

    /// Controller tick (behaviour + gaze + click-through polling).
    /// Attached follow polling needs a steadier cadence so the pet
    /// tracks a moving window without visible lag. While the
    /// attached window may be moving under the user's hand
    /// (`attachBusy`: a mouse button is down, or the window moved
    /// a moment ago) the tick runs at display rate, Tako-style:
    /// its frame loop refreshes the target window every frame
    /// while pressed/moving and only a few times a second
    /// otherwise. The old fixed 30 Hz tick + 15 Hz follow poll
    /// let the border trail a dragged window by up to ~66 ms
    /// (tens of points at drag speed) before snapping back.
    static func tickInterval(behaviour: PetBehaviour,
                             isAttached: Bool = false,
                             attachBusy: Bool = false) -> Double {
        switch behaviour {
        case .dragged, .thrown, .crawling:
            return 1.0 / 60.0
        case .reacting:
            return 1.0 / 60.0
        case .idle, .perched, .sleeping:
            // attachBusy is only raised by the controller while
            // attached or standing on a window, i.e. exactly
            // when a window under the user's hand carries the pet.
            if attachBusy { return 1.0 / 120.0 }
            return isAttached ? 1.0 / 30.0 : 1.0 / 20.0
        }
    }
}

// MARK: - Double-click policy
//
// Double-click starts recording when idle (unchanged), but stopping a live
// recording by double-click was too easy to trigger by accident: it now
// opens a confirmation in the pet menu instead of stopping directly.

enum PetDoubleClickDecision: Equatable {
    case startRecording
    case confirmStop
    case ignore  // finalizing / transitioning
}

enum PetDoubleClickPolicy {
    static func decide(isActive: Bool, isFinalizing: Bool) -> PetDoubleClickDecision {
        if isFinalizing { return .ignore }
        return isActive ? .confirmStop : .startRecording
    }
}

// MARK: - Pet panel geometry (tight panel + body-aware clamp)
//
// v0.14.4 field feedback: the 240x310 panel kept the sprite at the
// bottom under ~164pt of menu/bubble space, so the pet could never
// reach the top of the screen — the panel hit the edge while the
// body sat far below it, and the transparent slab above read as an
// invisible box. The menu/bubble now live in their own auxiliary
// panel (PetAuxPlacement below), so the pet panel is a fixed tight
// 240x168 with the sprite centred, and clamping is body-aware: the
// *visual* body rect is kept inside the visible screen while the
// transparent margins may hang off-screen. The body can therefore
// hug the top/bottom/left/right edge, and no transparent area ever
// needs to sit on-screen to keep it there. Fixed size, no SwiftUI
// size negotiation — the v0.14.2 crash fix is preserved.

enum PetPanelGeometry {
    static let panelSize = PetSize(width: 240, height: 168)
    static let spriteSize = PetSize(width: 160, height: 140)
    /// Sprite origin inside the panel (y-up). Centred both axes.
    static let spriteOrigin = PetPoint(x: 40, y: 14)
    /// Peek sidle offset. Bounded so the body (not the sprite
    /// frame) stays inside the panel.
    static let peekOffset: Double = 34
    /// Panel-origin y to feet (sprite origin + stance ground line).
    static let feetOffset: Double = 30
    /// Where the drawn body actually is inside the panel: ear
    /// cups at the sides (centre x=120, cup edge ~82), feet at
    /// y=30, dome/hat tip at y~128. Tightened from the earlier
    /// 76/26/88x104, whose extra headroom kept the dome visibly
    /// off the top edge even when clamped (v0.14.4 feedback).
    /// Clamping keeps this rect on-screen; everything outside
    /// it is transparent.
    static let visualRect = PetRect(
        origin: PetPoint(x: 80, y: 28),
        size: PetSize(width: 80, height: 100))

    /// The rect the pet body may occupy on one screen: full
    /// frame on the left/right/top, visible-frame bottom.
    /// `visibleFrame` excludes the menu bar (~25-37pt), so
    /// clamping to it left a blank strip above the dome while
    /// the other three sides hugged their edges; the top now
    /// uses the full frame like Tako's glass-hugging pet. The
    /// bottom still respects `visibleFrame.minY` so the feet
    /// rest above the Dock instead of behind it. (A side Dock
    /// can still overlap the body's flank — accepted, matching
    /// the left/right full-frame rule.) The aux menu keeps
    /// using the plain visible frame: it must never slide
    /// under the menu bar.
    static func mixedBounds(full: PetRect,
                            visible: PetRect) -> PetRect {
        let minY = max(full.minY, visible.minY)
        return PetRect(
            origin: PetPoint(x: full.minX, y: minY),
            size: PetSize(width: full.size.width,
                           height: max(0, full.maxY - minY)))
    }

    static func spriteFrame(panelOrigin: PetPoint,
                            peek: Bool = false) -> PetRect {
        PetRect(origin: PetPoint(
                    x: panelOrigin.x + spriteOrigin.x
                        + (peek ? peekOffset : 0),
                    y: panelOrigin.y + spriteOrigin.y),
                size: spriteSize)
    }

    static func panelOrigin(forSpriteOrigin origin: PetPoint) -> PetPoint {
        PetPoint(x: origin.x - spriteOrigin.x,
                 y: origin.y - spriteOrigin.y)
    }

    /// Clamp a panel origin so the visual body rect sits inside
    /// the visible area of the screen it overlaps most (nearest
    /// screen when it overlaps none). Transparent margins may
    /// extend past the screen edge — that is the point.
    static func clampPanelOrigin(_ origin: PetPoint,
                                 screens: [PetRect],
                                 margin: Double = 4) -> PetPoint {
        let visual = PetRect(
            origin: PetPoint(x: origin.x + visualRect.origin.x,
                             y: origin.y + visualRect.origin.y),
            size: visualRect.size)
        guard let screen = PresentationGeometry.bestScreen(
            for: visual, in: screens) else { return origin }
        let clamped = PresentationGeometry.clamp(
            frame: visual, into: [screen], margin: margin)
        return PetPoint(x: clamped.origin.x - visualRect.origin.x,
                        y: clamped.origin.y - visualRect.origin.y)
    }

    /// Panel-origin range the physics/crawl may occupy on one
    /// screen: body-aware, so the floor line puts feet at the
    /// visible bottom and the ceiling puts the dome at the top.
    static func originBounds(screen: PetRect,
                             margin: Double = 4) -> PetRect {
        let minX = screen.minX + margin - visualRect.origin.x
        let minY = screen.minY + margin - visualRect.origin.y
        let maxX = screen.maxX - margin
            - (visualRect.origin.x + visualRect.size.width)
        let maxY = screen.maxY - margin
            - (visualRect.origin.y + visualRect.size.height)
        return PetRect(
            origin: PetPoint(x: minX, y: minY),
            size: PetSize(width: max(0, maxX - minX),
                           height: max(0, maxY - minY)))
    }
}

// MARK: - Auxiliary panel placement (menu / confirm / bubble / chip)
//
// The quick menu used to render inside the pet panel above the
// sprite, where only ~158pt of height existed for a 200pt+ menu:
// it clipped at the top and covered the pet at the bottom
// (v0.14.4 screenshot). Menu, confirm-stop, sprout bubble and
// attach chips now render in a separate fixed-size auxiliary
// panel placed by this pure logic: candidate sides around the
// sprite (above preferred, then below, right, left), each clamped
// into the visible screen the sprite overlaps most, scored by
// sprite overlap (dominant), clamp displacement and side
// preference. The winner is fully on-screen and, whenever any
// side fits, does not cover the pet. On a screen too small for
// the content the panel is capped to the visible area and the
// content scrolls instead of clipping.

enum PetAuxSide: Equatable {
    case above, below, right, left
}

struct PetAuxPlacement: Equatable {
    var frame: PetRect
    var side: PetAuxSide
    /// True when the content is taller than the visible screen
    /// allows and must scroll inside the capped frame.
    var scrollable: Bool
}

enum PetAuxGeometry {
    static let width: Double = 232
    /// Shadow margin around the card inside the aux panel; the
    /// hosting view's hit-test rejects this transparent ring.
    static let shadowMargin: Double = 8
    static let gap: Double = 6
    static let screenMargin: Double = 8

    static func place(contentSize: PetSize, sprite: PetRect,
                      screens: [PetRect]) -> PetAuxPlacement {
        guard let screen = PresentationGeometry.bestScreen(
            for: sprite, in: screens) else {
            return PetAuxPlacement(
                frame: PetRect(origin: PetPoint(
                                   x: sprite.midX - contentSize.width / 2,
                                   y: sprite.maxY + gap),
                               size: contentSize),
                side: .above, scrollable: false)
        }
        let cappedHeight = min(
            contentSize.height,
            max(80, screen.size.height - screenMargin * 2))
        let size = PetSize(
            width: min(contentSize.width,
                       max(120, screen.size.width - screenMargin * 2)),
            height: cappedHeight)
        let scrollable = cappedHeight < contentSize.height - 0.5
        let candidates: [(side: PetAuxSide, origin: PetPoint,
                          preference: Double)] = [
            (.above, PetPoint(x: sprite.midX - size.width / 2,
                              y: sprite.maxY + gap), 0),
            (.below, PetPoint(x: sprite.midX - size.width / 2,
                              y: sprite.minY - gap - size.height), 40),
            (.right, PetPoint(x: sprite.maxX + gap,
                              y: sprite.midY - size.height / 2), 80),
            (.left, PetPoint(x: sprite.minX - gap - size.width,
                             y: sprite.midY - size.height / 2), 90),
        ]
        var best: (placement: PetAuxPlacement, score: Double)?
        for candidate in candidates {
            let raw = PetRect(origin: candidate.origin, size: size)
            let clamped = PresentationGeometry.clamp(
                frame: raw, into: [screen], margin: screenMargin)
            let displacement = abs(clamped.origin.x - raw.origin.x)
                + abs(clamped.origin.y - raw.origin.y)
            // Covering the pet is the failure being fixed: it
            // outweighs any amount of sliding along the edge.
            let overlap = clamped.intersectionArea(with: sprite)
            let score = overlap * 10 + displacement
                + candidate.preference
            if let current = best, score >= current.score { continue }
            best = (PetAuxPlacement(frame: clamped, side: candidate.side,
                                    scrollable: scrollable), score)
        }
        return best!.placement
    }
}

// MARK: - Pet native menu model (right-click NSMenu)
//
// The quick menu used to be a SwiftUI card in the aux panel: a
// long flat list with paragraph-length hint/privacy/summary
// blocks inline. It is now a native NSMenu (Tako's right-click
// menu is the model, MIT): grouped with separators, common
// actions first, wardrobe/activity as submenus with checkmarks,
// long explanations folded into a details submenu or tooltips,
// system appearance/icons/shortcut presentation for free, and
// AppKit's own on-screen placement at screen edges. The aux
// panel keeps only chips and the sprout bubble.
//
// This model is the pure structure; OctopusPet.swift maps each
// id to its localized title, SF Symbol and action. Tests pin
// the grouping and that no existing entry is lost in any state.

enum PetMenuItemID: String, Equatable, CaseIterable {
    case sessionStatus        // disabled header while recording
    case pauseResumeSession
    case stopSession
    case whisper
    case startMeeting
    case startMemo
    case importMedia
    case watchingHeader       // disabled "正在看 …" header
    case askPet               // ask about the attached window
    case viewScreenRecord     // open 所见记录 (daily / live minutes)
    case perceptionDetails    // submenu: summary/privacy/hints
    case detailSummary        // disabled lines inside details
    case detailPrivacy
    case detailPermissionHint
    case detailReplyHint      // disabled: reply-sprout state/gate
    case replySproutToggle    // checked: draft replies while attached
    case pauseResumeWatching
    case lookOnce
    case continuousToggle
    case openPermissionSettings
    case restartApp
    case detach
    case attachHint           // disabled short hint, unattached
    case outfit               // submenu
    case outfitOccasions
    case outfitCorgi
    case outfitWhale
    case outfitNone
    case activity             // submenu
    case activityQuiet
    case activityLively
    case voiceTalk            // click-voice: speak a command/question
    case wakeToggle           // checked: wake-word listening
    case speechToggle         // checked: spoken replies (TTS)
    case openMain
}

struct PetMenuEntry: Equatable {
    enum Kind: Equatable {
        case item
        case separator
        case submenu([PetMenuEntry])
    }
    var id: PetMenuItemID?
    var kind: Kind = .item
    var enabled = true
    var checked = false

    static func item(_ id: PetMenuItemID, enabled: Bool = true,
                     checked: Bool = false) -> PetMenuEntry {
        PetMenuEntry(id: id, kind: .item,
                     enabled: enabled, checked: checked)
    }
    static var separator: PetMenuEntry {
        PetMenuEntry(id: nil, kind: .separator)
    }
    static func submenu(_ id: PetMenuItemID,
                        _ children: [PetMenuEntry]) -> PetMenuEntry {
        PetMenuEntry(id: id, kind: .submenu(children))
    }

    /// Every id in this entry, itself and submenu descendants.
    var allIDs: [PetMenuItemID] {
        var out: [PetMenuItemID] = id.map { [$0] } ?? []
        if case .submenu(let children) = kind {
            out += children.flatMap(\.allIDs)
        }
        return out
    }
}

struct PetMenuFlags: Equatable {
    var isActive = false
    var isPaused = false
    var isFinalizing = false
    var whisperAvailable = false
    var whisperListening = false
    var hasMicrophone = true
    var canImport = true
    var attached = false
    var permissionNeeded = false
    var continuousWatching = false
    var watchingPaused = false
    var ocrRunning = false
    /// A screen-text record exists to open (today's daily
    /// 所见 record, or the live session's minutes section).
    var canViewScreenRecord = false
    /// Reply sprout enabled (draft + bubble, copy-only).
    var replySprout = false
    /// LLM configured: the pet can be asked about the window.
    var askPetAvailable = false
    var outfitChoice: PetOutfitChoice = .occasions
    var activityLevel: PetActivityLevel = .lively
    /// Wake-word listening enabled (checked state; the live
    /// status line lives in settings).
    var wakeEnabled = true
    /// Spoken replies enabled (checked state).
    var speechEnabled = true
}

enum PetNativeMenu {
    static func entries(flags: PetMenuFlags) -> [PetMenuEntry] {
        var out: [PetMenuEntry] = []
        // Group 1: the session — what the pet is for, first.
        if flags.isActive {
            out.append(.item(.sessionStatus, enabled: false))
            out.append(.item(.pauseResumeSession))
            out.append(.item(.stopSession))
            if flags.whisperAvailable {
                out.append(.item(.whisper,
                                 checked: flags.whisperListening))
            }
        } else {
            out.append(.item(.startMeeting,
                             enabled: !flags.isFinalizing))
            out.append(.item(.startMemo,
                             enabled: flags.hasMicrophone
                                 && !flags.isFinalizing))
            out.append(.item(.importMedia,
                             enabled: flags.canImport
                                 && !flags.isFinalizing))
        }
        out.append(.separator)
        // Group 2: the attached window (or how to attach).
        if flags.attached {
            out.append(.item(.watchingHeader, enabled: false))
            out.append(.item(.askPet,
                             enabled: flags.askPetAvailable))
            var details: [PetMenuEntry] = []
            if flags.continuousWatching {
                details.append(.item(.detailSummary, enabled: false))
                details.append(.item(.detailPrivacy, enabled: false))
                details.append(.item(.detailReplyHint, enabled: false))
            }
            if flags.permissionNeeded {
                if !details.isEmpty { details.append(.separator) }
                details.append(.item(.detailPermissionHint,
                                     enabled: false))
            }
            if !details.isEmpty {
                out.append(.submenu(.perceptionDetails, details))
            }
            out.append(.item(.viewScreenRecord,
                             enabled: flags.canViewScreenRecord))
            if flags.continuousWatching {
                out.append(.item(.pauseResumeWatching))
            } else {
                out.append(.item(.lookOnce,
                                 enabled: !flags.ocrRunning))
            }
            out.append(.item(.continuousToggle,
                             checked: flags.continuousWatching))
            if flags.continuousWatching {
                out.append(.item(.replySproutToggle,
                                 checked: flags.replySprout))
            }
            if flags.permissionNeeded {
                out.append(.item(.openPermissionSettings))
                out.append(.item(.restartApp,
                                 enabled: !flags.isActive))
            }
            out.append(.item(.detach))
        } else {
            out.append(.item(.attachHint, enabled: false))
            if flags.canViewScreenRecord {
                out.append(.item(.viewScreenRecord))
            }
        }
        out.append(.separator)
        // Group 3: the pet itself — wardrobe and activity as
        // checked submenus (Tako's outfit submenu shape:
        // occasions, separator, outfits, separator, none).
        // Carlton 2026-12-24: the wardrobe menu lists only
        // follow-the-festivals / corgi / whale (+ none). The
        // year's festival outfits (Santa included) are never
        // user-selectable — they appear automatically under
        // occasions on their dates.
        let outfitIDs: [(PetMenuItemID, PetOutfitChoice)] = [
            (.outfitOccasions, .occasions),
            (.outfitCorgi, .corgi),
            (.outfitWhale, .whale),
            (.outfitNone, .none),
        ]
        var outfitChildren: [PetMenuEntry] = []
        for (index, pair) in outfitIDs.enumerated() {
            if index == 1 || index == outfitIDs.count - 1 {
                outfitChildren.append(.separator)
            }
            outfitChildren.append(.item(
                pair.0, checked: flags.outfitChoice == pair.1))
        }
        out.append(.submenu(.outfit, outfitChildren))
        out.append(.submenu(.activity, [
            .item(.activityQuiet,
                  checked: flags.activityLevel == .quiet),
            .item(.activityLively,
                  checked: flags.activityLevel == .lively),
        ]))
        // Group 4: voice — talk to it, and the two explicit
        // switches (wake listening is on by default, so its
        // off switch must be one right-click away).
        out.append(.separator)
        out.append(.item(.voiceTalk))
        out.append(.item(.wakeToggle, checked: flags.wakeEnabled))
        out.append(.item(.speechToggle,
                         checked: flags.speechEnabled))
        out.append(.item(.openMain))
        return out
    }
}

/// Fixed aux-panel content sizes (chip / sprout bubble). The
/// panel is fixed-size per variant — no SwiftUI size
/// negotiation, preserving the v0.14.2 crash fix.
enum PetAuxContentSize {
    static let chip = PetSize(
        width: PetAuxGeometry.width, height: 44 + 16)
    static let bubble = PetSize(
        width: PetAuxGeometry.width, height: 84 + 16)
    /// Reply-sprout bubble: recommendation + alternatives +
    /// copy/dismiss. Fixed size like every aux variant.
    static let replyBubble = PetSize(
        width: PetAuxGeometry.width, height: 196 + 16)
    /// Card width inside the aux panel (panel width minus the
    /// shadow margins on both sides).
    static var cardWidth: Double {
        PetAuxGeometry.width - PetAuxGeometry.shadowMargin * 2
    }
    /// "问问它" chat card beside the pet: fixed size like every
    /// aux variant (panel = card + shadow margins), so opening
    /// it never starts a SwiftUI size negotiation.
    static let chatCard = PetSize(width: 340, height: 460)
    static var chat: PetSize {
        PetSize(width: chatCard.width
                    + PetAuxGeometry.shadowMargin * 2,
                height: chatCard.height
                    + PetAuxGeometry.shadowMargin * 2)
    }
}

// MARK: - Pet chat ("问问它") model + history policy
//
// A small chat beside the pet about the attached window:
// message stream, follow-ups with context, copy-only answers.
// History is privacy-gated exactly like the screen text it may
// quote: prior Q&A (whose answers can contain screen-derived
// content) is only sent back to the model while the
// screen-text-to-LLM gate is on AND a fresh frame of the
// currently attached window is in context. Paused / gate-off /
// no fresh frame = no screen text and no old history either —
// the question goes out standalone.

struct PetChatMessage: Identifiable, Equatable {
    enum Role: Equatable { case user, assistant, error }
    var id: UUID = UUID()
    var role: Role
    var text: String
    var createdAt: Date = Date()
}

enum PetChatPolicy {
    /// Stored message cap (oldest drop first).
    static let maxMessages = 60
    /// Prior Q&A pairs carried into one follow-up prompt.
    static let maxHistoryPairs = 6
    /// Per-answer cap in the history block.
    static let maxHistoryAnswerChars = 800

    /// Complete user->assistant pairs from `messages`, oldest
    /// first, capped. Empty unless `screenContextAllowed`
    /// (gate on + fresh frame): never resurrect old context
    /// once the user has paused watching or closed the gate.
    static func history(
        messages: [PetChatMessage],
        screenContextAllowed: Bool
    ) -> [(question: String, answer: String)] {
        guard screenContextAllowed else { return [] }
        var pairs: [(question: String, answer: String)] = []
        var pendingQuestion: String?
        for message in messages {
            switch message.role {
            case .user:
                pendingQuestion = message.text
            case .assistant:
                if let question = pendingQuestion {
                    pairs.append((question: question,
                                  answer: String(message.text.prefix(
                                      maxHistoryAnswerChars))))
                    pendingQuestion = nil
                }
            case .error:
                pendingQuestion = nil
            }
        }
        return Array(pairs.suffix(maxHistoryPairs))
    }

    static func capped(_ messages: [PetChatMessage])
        -> [PetChatMessage] {
        Array(messages.suffix(maxMessages))
    }
}

// MARK: - Attach stacking + follow cadence (Tako Windows.swift)
//
// Carlton's field feedback: attached, the pet (mainMenu+1) and
// the border (.floating) floated above *every* normal window,
// so a newly opened window got the border/pet stamped over it.
// Tako's answer, adopted here: attached panels drop to .normal
// level and are ordered *immediately* above the target window
// (border, then pet, then the watching chip), re-asserted
// whenever the z-order says they slipped; windows in front of
// the target then cover them like any other window, and
// bringing the target forward restores them on top of it.
// Free (or carried) the pet keeps its above-the-menu-bar level
// so it can hug the top edge of the screen.

enum AttachPanelLevel: Equatable {
    /// Free/carried pet: one step above the menu bar.
    case freeTop
    /// Attached to a window: ordinary window level, stacked
    /// immediately above the target by ordering, not level.
    case attachedNormal
    /// Aux chip/bubble that is not part of the attachment.
    case floating
}

enum AttachLevelPolicy {
    static func petLevel(attached: Bool,
                         dragging: Bool) -> AttachPanelLevel {
        attached && !dragging ? .attachedNormal : .freeTop
    }

    /// Whether the pet joins all Spaces. Attached it belongs to
    /// the target window's Space only (Tako drops
    /// canJoinAllSpaces while attached); free it is on the glass
    /// everywhere.
    static func petJoinsAllSpaces(attached: Bool,
                                  dragging: Bool) -> Bool {
        !(attached && !dragging)
    }
}

/// Collection behaviour for every pet panel (pet, border, aux,
/// chat), as pure flags the controller maps to
/// NSWindow.CollectionBehavior.
///
/// `transient` is the Mission Control fix (Carlton,
/// 2026-12-24: the pet jumped without stopping in Mission
/// Control): unspecified, AppKit derives the Exposé behaviour
/// from the window level — attached panels sit at .normal, so
/// they defaulted to *managed* and Mission Control laid each
/// one out as its own thumbnail card, while the follow poll
/// chased the target's thumbnail rect and the stack keeper
/// re-ordered them, re-laying-out the cards every tick.
/// Transient windows are hidden by Exposé/Mission Control and
/// otherwise behave like ordinary windows (Space association
/// still comes from `joinsAllSpaces` alone), so the panels
/// simply are not there while the owner picks a window, and
/// reappear in place — still attached — on exit. The free pet
/// (above-menu-bar level) was already transient by default;
/// stating it keeps that true at every level. `ignoresCycle`
/// keeps the panels out of Cmd-` window cycling for the same
/// reason: they are not windows the owner switches between.
struct AttachPanelBehavior: Equatable {
    var joinsAllSpaces: Bool
    var transient: Bool = true
    var ignoresCycle: Bool = true
    var fullScreenAuxiliary: Bool = true
}

enum AttachPanelBehaviorPolicy {
    static func behavior(joinsAllSpaces: Bool)
        -> AttachPanelBehavior {
        AttachPanelBehavior(joinsAllSpaces: joinsAllSpaces)
    }
}

/// One re-ordering the stack keeper must perform, back to front.
enum AttachStackOrder: Equatable {
    case borderAboveTarget
    case petAboveBorderOrTarget
    case auxAbovePetOrBorderOrTarget
}

enum AttachStackPolicy {
    /// Decide re-orderings from the layer-0 z-order above the
    /// target, front-to-back, with the target itself last
    /// (CGWindowList .optionOnScreenAboveWindow + target).
    /// `border`/`pet`/`aux` are window numbers, nil when that
    /// panel is hidden or not part of the stack (pet while
    /// carried). A panel already immediately above its anchor
    /// is left alone — in particular a new window opened in
    /// front of everything does *not* trigger a re-order, so
    /// it correctly covers the border and pet. A panel missing
    /// from the list sits below the target (target was brought
    /// forward) and must be lifted back above it; lifting one
    /// panel invalidates the adjacency read for the panels
    /// above it, so they are re-ordered too (Tako's inkMoved).
    static func orders(zOrderFrontToBack: [Int], target: Int,
                       border: Int?, pet: Int?,
                       aux: Int?) -> [AttachStackOrder] {
        var out: [AttachStackOrder] = []
        var anchor = target
        var anchorMoved = false
        func check(_ window: Int?, _ order: AttachStackOrder) {
            guard let window else { return }
            let windowIndex = zOrderFrontToBack.firstIndex(of: window)
            let anchorIndex = zOrderFrontToBack.firstIndex(of: anchor)
            let immediatelyAbove = windowIndex != nil
                && anchorIndex != nil
                && windowIndex! + 1 == anchorIndex!
            if anchorMoved || !immediatelyAbove {
                out.append(order)
                anchorMoved = true
            }
            anchor = window
        }
        check(border, .borderAboveTarget)
        check(pet, .petAboveBorderOrTarget)
        check(aux, .auxAbovePetOrBorderOrTarget)
        return out
    }
}

enum AttachFollowPolicy {
    /// Seconds between target-window geometry polls. Zero while
    /// busy (button down / window just moved): poll every tick
    /// so border and pet move in the same frame as the window.
    /// Idle, a few times a second is enough to notice a
    /// keyboard-driven move/resize (Tako refreshes at 0.1 s,
    /// 1 s at a slow pace).
    static func pollInterval(busy: Bool) -> Double {
        busy ? 0 : 0.1
    }

    /// How long after the last observed window move the follow
    /// stays at display rate (Tako keeps `moving` for 20 frames
    /// after a change; a drag's pauses between moves are
    /// shorter than this, so the border never drops cadence
    /// mid-drag).
    static let busyTail: Double = 0.35

    /// Z-order re-check cadence when nothing is pressed (Tako
    /// scans at 0.4 s; while pressed or just after a press
    /// change it checks every frame, because a click brings a
    /// window forward on the press, not the release).
    static let stackCheckInterval: Double = 0.4
    static let stackBusyTail: Double = 0.5
}

// MARK: - Hover stability (no left-right jitter)
//
// Three coupled causes made the pet shake sideways on hover:
// 1. Peek oscillation: hover turned peek off, the sprite jumped
//    46pt, the cursor was suddenly off the body, hover dropped,
//    peek came back — a 20Hz feedback loop. Fixed in the
//    controller (peek no longer toggles on hover; the goo ducks
//    further instead) and by the latch below.
// 2. Lean sign flip: the lean bulge used the cursor's unit
//    vector at near-full strength, so crossing the body centre
//    flipped the bulge left/right discontinuously.
//    `PetLeanPolicy` fades the lean to zero at the centre.
// 3. Shy-glance square wave: eyes snapped left/right on
//    sin(hoverTime*9)'s sign every ~0.35s. `PetHoverLook` is one
//    smooth glance aside and back, sign fixed by cursor side.
// The latch adds enter/exit hysteresis so a cursor resting on
// the body outline cannot toggle hover per tick.

struct PetHoverLatch: Equatable {
    private(set) var isHovered = false
    /// Exit zone is the body test scaled out by this margin
    /// (normalised sprite coordinates).
    static let exitMarginX: Double = 0.14
    static let exitMarginY: Double = 0.12

    mutating func update(normalizedX x: Double,
                         normalizedY y: Double) -> Bool {
        if isHovered {
            // Still hovered while inside the expanded outline:
            // test the body at the point pulled toward centre.
            let px = 0.5 + (x - 0.5) / (1 + Self.exitMarginX * 2)
            let py = 0.54 + (y - 0.54) / (1 + Self.exitMarginY * 2)
            if !PetHitTest.isOnBody(normalizedX: px, normalizedY: py) {
                isHovered = false
            }
        } else if PetHitTest.isOnBody(normalizedX: x, normalizedY: y) {
            isHovered = true
        }
        return isHovered
    }

    mutating func reset() { isHovered = false }
}

enum PetLeanPolicy {
    /// Lean bulge toward the cursor. Continuous everywhere,
    /// including through the centre: strength carries a
    /// distance/(distance+36) fade so a cursor on the body
    /// centre leans nowhere, and crossing it sweeps smoothly.
    static func vector(cursorOffset: PetPoint,
                       gazeOffset: PetPoint) -> PetPoint {
        let distance = cursorOffset.length
        // No dead zone: the distance fade below already brings
        // the lean to zero at the centre; a cutoff would jump.
        guard distance > 0.5, distance < 210 else {
            return PetPoint(
                x: petClamp(gazeOffset.x * 0.045, -0.22, 0.22),
                y: petClamp(-gazeOffset.y * 0.035, -0.12, 0.12))
        }
        let amount = petClamp(1 - distance / 210, 0, 1) * 0.3
            * (distance / (distance + 36))
        return cursorOffset.unit * amount
    }
}

enum PetHoverLook {
    static let start: Double = 0.15
    static let duration: Double = 1.0

    /// One shy glance: smoothstep in, hold briefly, smoothstep
    /// back. Direction is away from the cursor side and never
    /// flips mid-glance. Returns nil outside the glance window
    /// (caller falls back to gaze following).
    static func look(hoverTime: Double,
                     cursorSide: Double) -> PetPoint? {
        guard hoverTime >= start,
              hoverTime <= start + duration else { return nil }
        let t = (hoverTime - start) / duration
        let envelope = sin(t * .pi)          // 0 -> 1 -> 0, smooth
        let side = cursorSide >= 0 ? -1.0 : 1.0
        return PetPoint(x: side * envelope, y: -0.1 * envelope)
    }
}

// MARK: - Pet wardrobe (Tako-style outfits)
//
// Adapted from Tako's Wardrobe.swift (MIT, see NOTICE): a small
// wardrobe, the owner's choice persisted, "occasions" (follow
// the festivals) the default. Resona's festival rules:
//   santa  Dec 18-26 automatically (Tako's window).
//   corgi  debut window Dec 27 2026 + 14 days (the wardrobe's
//          first outing, right after the Santa window so both
//          are seen), then every New Year Jan 1-7.
//   whale  never automatic — Tako ties her to a model service,
//          Resona has no such concept, so she is a permanent
//          wardrobe piece the owner picks by hand.
// A specific choice is always honoured (every outfit is in the
// wardrobe from the start); "none" is bare; an unknown stored
// value falls back to occasions. The pre-wardrobe hat setting
// migrates: auto -> occasions, christmas -> santa, none -> none.

enum PetOutfit: String, Equatable, CaseIterable {
    case corgi
    case santa
    case whale
    case springFestival
    case lantern
    case valentine
    case womensDay
    case labour
    case children
    case dragonBoat
    case qixi
    case midAutumn
    case nationalDay
    case halloween
    case thanksgiving
    case birthday
}

enum PetOutfitChoice: String, Equatable, CaseIterable {
    case occasions
    case corgi
    case whale
    case none

    /// Stored values from when every festival outfit was
    /// selectable (santa/springFestival/...) fall back to
    /// occasions: those outfits now only ever appear
    /// automatically on their dates.
    static func from(rawValue: String?) -> PetOutfitChoice {
        PetOutfitChoice(rawValue: rawValue ?? "") ?? .occasions
    }

    /// Migration from the old petHatStyle values; nil when the
    /// old value is absent/unknown (caller uses the default).
    /// "christmas" meant Santa-by-date, which is occasions now.
    static func migrated(fromHatStyle raw: String?)
        -> PetOutfitChoice? {
        switch raw {
        case "auto", "christmas": return .occasions
        case "none": return PetOutfitChoice.none
        default: return nil
        }
    }

    var outfit: PetOutfit? {
        PetOutfit(rawValue: rawValue)
    }
}

enum PetWardrobe {
    /// Corgi debut: first day of its 14-day window.
    static let corgiDebut = (year: 2026, month: 12, day: 27)
    static let corgiDebutDays = 14

    static func isSantaDay(month: Int, day: Int) -> Bool {
        month == 12 && (18...26).contains(day)
    }

    static func isCorgiDay(year: Int, month: Int, day: Int) -> Bool {
        if month == 1 && (1...7).contains(day) { return true }
        let gone = daysFromCivil(year: year, month: month, day: day)
            - daysFromCivil(year: corgiDebut.year,
                            month: corgiDebut.month,
                            day: corgiDebut.day)
        return gone >= 0 && gone < corgiDebutDays
    }

    // Festival calendar, deep-redesigned 2026-12-24 late
    // (Carlton: not all hats — each outfit changes the
    // silhouette: lion dance, held lantern, cupid wings,
    // bouquet, workwear+tools, dragon-boat paddle, magpie
    // bridge, moon-cloud, flag+fireworks, cape, harvest
    // cornucopia). Labour/National Day/Women's/Qixi/
    // Thanksgiving are back with distinct forms; Qingming
    // stays deleted (solemn, not a cute-pet occasion; a
    // stored "qingming" falls back to occasions). Lunar
    // dates (Spring, Lantern, Dragon Boat, Qixi, Mid-Autumn) use
    // a 2026-2030 table; after 2030 those four simply stop
    // auto-wearing until the table is extended.
    // Windows are inclusive offsets around the festival day.
    static let lunarTable: [PetOutfit: [Int: (Int, Int)]] = [
        .springFestival: [2026:(2,17),2027:(2,6),2028:(1,26),2029:(2,13),2030:(2,3)],
        .lantern: [2026:(3,3),2027:(2,20),2028:(2,9),2029:(2,27),2030:(2,17)],
        .dragonBoat: [2026:(6,19),2027:(6,9),2028:(5,28),2029:(6,16),2030:(6,5)],
        .qixi: [2026:(8,19),2027:(8,8),2028:(7,28),2029:(8,16),2030:(8,5)],
        .midAutumn: [2026:(9,25),2027:(9,15),2028:(10,3),2029:(9,22),2030:(9,12)],
    ]
    /// (outfit, month, day, daysBefore, daysAfter) fixed dates.
    static let fixedTable: [(PetOutfit, Int, Int, Int, Int)] = [
        (.valentine, 2, 14, 2, 0),
        (.womensDay, 3, 8, 1, 0),
        (.labour, 5, 1, 1, 1),
        (.children, 6, 1, 1, 0),
        (.nationalDay, 10, 1, 1, 2),
        (.halloween, 10, 31, 1, 0),
    ]
    /// Thanksgiving: fourth Thursday of November.
    static func thanksgivingDay(year: Int) -> Int {
        // Weekday of Nov 1 via daysFromCivil (1970-01-01 Thu).
        let z = daysFromCivil(year: year, month: 11, day: 1)
        let weekday = ((z + 4) % 7 + 7) % 7  // 0 Sun ... 4 Thu
        let firstThursday = 1 + (4 - weekday + 7) % 7
        return firstThursday + 21
    }
    static func inWindow(year: Int, month: Int, day: Int,
                         center: (Int, Int, Int),
                         before: Int, after: Int) -> Bool {
        let d = daysFromCivil(year: year, month: month, day: day)
            - daysFromCivil(year: center.0, month: center.1,
                            day: center.2)
        return d >= -before && d <= after
    }
    /// What occasions mode puts on today. Priority: the
    /// owner's birthday, then lunar festivals, Santa/corgi,
    /// then fixed-date festivals.
    static func occasion(year: Int, month: Int, day: Int,
                         birthdayMonth: Int = 0,
                         birthdayDay: Int = 0) -> PetOutfit? {
        if birthdayMonth == month && birthdayDay == day
            && birthdayMonth != 0 {
            return .birthday
        }
        let lunarWindows: [(PetOutfit, Int, Int)] = [
            (.springFestival, 2, 6), (.lantern, 1, 1),
            (.dragonBoat, 1, 1), (.qixi, 1, 1),
            (.midAutumn, 1, 1),
        ]
        for (outfit, before, after) in lunarWindows {
            if let md = lunarTable[outfit]?[year],
               inWindow(year: year, month: month, day: day,
                        center: (year, md.0, md.1),
                        before: before, after: after) {
                return outfit
            }
        }
        if isSantaDay(month: month, day: day) { return .santa }
        if isCorgiDay(year: year, month: month, day: day) {
            return .corgi
        }
        for (outfit, m, d, before, after) in fixedTable
        where inWindow(year: year, month: month, day: day,
                       center: (year, m, d),
                       before: before, after: after) {
            return outfit
        }
        if inWindow(year: year, month: month, day: day,
                    center: (year, 11, thanksgivingDay(year: year)),
                    before: 1, after: 0) {
            return .thanksgiving
        }
        return nil
    }

    static func pick(choice: PetOutfitChoice,
                     year: Int, month: Int, day: Int,
                     birthdayMonth: Int = 0,
                     birthdayDay: Int = 0) -> PetOutfit? {
        switch choice {
        case .none: return nil
        case .occasions:
            return occasion(year: year, month: month, day: day,
                            birthdayMonth: birthdayMonth,
                            birthdayDay: birthdayDay)
        default: return choice.outfit
        }
    }

    /// Days since civil 1970-01-01 (Howard Hinnant's algorithm),
    /// so debut-window arithmetic needs no Calendar.
    static func daysFromCivil(year: Int, month: Int, day: Int)
        -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }
}

enum PetOutfitPolicy {
    /// Outfit tilt follows the head: side turn toward the held
    /// window, lean, and a sleepy extra flop. Bounded so ears /
    /// hat never detach visually from the dome.
    static func tilt(turn: Double, leanX: Double,
                     sleeping: Bool) -> Double {
        petClamp(turn * 0.45 + leanX * 0.5
                 + (sleeping ? 0.18 : 0), -0.55, 0.55)
    }
}

/// Putting an outfit on is a little show, Tako's showOff
/// (MIT): the whale girl lands with a splash round her feet,
/// her apron pops on, her tail springs out, she spouts and
/// celebrates; the corgi dashes (zoomies — here, ear-flap
/// happy wiggle in place, the panel is fixed); Santa's hat
/// drops on with a bell swing and a puff of stars/snow; the
/// festival outfits pop on with their motif particles. Pure
/// timeline so the beats are unit-tested; GooPetView renders.
enum PetOutfitEntrance {
    /// Seconds the entrance stays "busy" (full frame rate).
    static func duration(outfit: PetOutfit) -> Double {
        switch outfit {
        case .whale: return 2.0
        case .corgi: return 1.6
        case .santa: return 1.8
        default: return 1.2
        }
    }

    /// 0 until `at` seconds in, then a springy 0 -> 1 with a
    /// little overshoot (Tako's popIn, overshoot 2.6).
    static func popIn(elapsed: Double, at: Double) -> Double {
        guard elapsed > at else { return 0 }
        let u = (elapsed - at) / 0.4
        return u >= 1 ? 1 : PetEasing.easeOutBack(u, overshoot: 2.6)
    }

    /// Whale beats (Tako dressUp/drawWhale): splash at 0,
    /// apron pops at 0.35, tail springs at 0.7, spout at
    /// 1.15, celebrate at 1.6.
    static let whaleSplashAt: Double = 0
    static let whaleApronAt: Double = 0.35
    static let whaleTailAt: Double = 0.7
    static let whaleSpoutAt: Double = 1.15
    static let whaleCelebrateAt: Double = 1.6

    /// Splash crown shape over its 0.8 s life (Tako drawSea):
    /// grows with overshoot, then falls back and fades.
    /// Returns (widthScale, heightScale, opacity).
    static func splash(elapsed: Double)
        -> (width: Double, height: Double, opacity: Double)? {
        guard elapsed >= 0, elapsed < 0.8 else { return nil }
        let u = elapsed / 0.8
        let grow = u < 0.25
            ? PetEasing.easeOutBack(u / 0.25, overshoot: 1.4) : 1
        let fall = u > 0.55 ? (u - 0.55) / 0.45 : 0
        return (width: 0.75 + 0.25 * grow,
                height: max(0.05, (0.3 + 0.7 * grow)
                            * (1 - 0.6 * fall)),
                opacity: 1 - fall)
    }

    /// Landing splash size for the whale girl coming down
    /// from a height (Tako landsInWater): nothing under a
    /// gentle landing, wider and more drops the harder she
    /// hits. `speed` is the impact speed in points/second.
    static func landingSplash(speed: Double)
        -> (widthRadii: Double, drops: Int)? {
        guard speed > 450 else { return nil }
        return (widthRadii: 2.2 + min(1.2, (speed - 450) / 800),
                drops: 4 + min(4, Int((speed - 450) / 200)))
    }

    /// Spout height 0...~1.1 (Tako spoutHeight): shoots up
    /// fast with overshoot, holds, sinks back. `power` 1 is
    /// the big happy spout.
    static func spoutHeight(elapsed: Double,
                            power: Double) -> Double {
        let length = 0.9 + 0.7 * power
        guard elapsed > 0, elapsed < length else { return 0 }
        if elapsed < 0.24 {
            return PetEasing.easeOutBack(elapsed / 0.24,
                                         overshoot: 1.8)
        }
        let fall = petClamp((length - elapsed) / 0.35, 0, 1)
        return fall * fall * (3 - 2 * fall)
    }
}

/// Santa loose-part physics after Tako Christmas.swift:
/// hat bend/swing, bell and scarf tails are separate springs
/// driven by body velocity and vertical jolt, so dragging
/// makes the tip lag, the bell ring on its own phase and the
/// scarf stream behind — never one rigid rotation.
enum PetSantaPhysics {
    static func bendGoal(sleeping: Bool, sorry: Bool,
                         pop: Double, happy: Bool,
                         grabbed: Bool) -> Double {
        if sleeping { return 1.05 }
        if sorry { return 1.12 }
        if pop > 0.3 { return 0.45 }
        if happy { return 0.62 }
        if grabbed { return 0.95 }
        return 0.86
    }
    static func swingGoal(velocityX: Double, thinking: Bool,
                          listening: Bool, working: Bool,
                          clock: Double) -> Double {
        var goal = petClamp(-velocityX / 800, -0.55, 0.55)
        if thinking { goal += 0.12 * sin(clock * 1.3) }
        if listening { goal += 0.10 * sin(clock * 3.4) }
        if working { goal += 0.05 * sin(clock * 7) }
        return goal
    }
    static func bellGoal(swing: Double, velocityX: Double) -> Double {
        -swing * 0.5 + petClamp(-velocityX / 1200, -0.6, 0.6)
    }
    static func scarfGoal(velocityX: Double, velocityY: Double) -> Double {
        petClamp(-velocityX / 700, -0.7, 0.7)
            + petClamp(velocityY / 2500, -0.3, 0.3)
    }
    /// A hop/landing jolt flicks bend and bell (Tako thresholds).
    static func joltImpulse(accelerationY: Double)
        -> (bend: Double, bell: Double) {
        guard abs(accelerationY) > 2500 else { return (0, 0) }
        let j = petClamp(accelerationY, -30000, 30000)
        return (j * 0.00012, j * 0.0003)
    }
}

/// Whale water as particles, not solid shapes (Tako Whale):
/// splash = expanding ripple rings + crown arcs + drops
/// thrown to both sides under gravity; spout = several
/// arcing streams whose droplets rise, separate and fall.
enum PetWhaleWater {
    struct DropSpec: Equatable {
        var side: Double; var delay: Double
        var vx: Double; var vy: Double; var radius: Double
    }
    static func splashDrops(count: Int) -> [DropSpec] {
        (0..<max(0, count)).map { i in
            let side: Double = i % 2 == 0 ? -1 : 1
            let f = Double(i / 2)
            return DropSpec(side: side, delay: f * 0.035,
                            vx: side * (0.65 + 0.28 * f),
                            vy: 3.4 + 0.45 * Double(i % 4),
                            radius: 0.10 + 0.012 * Double(i % 3))
        }
    }
    /// Ripple ring i: radius/alpha over the 0.8 s splash life.
    static func ripple(index: Int, elapsed: Double)
        -> (scale: Double, alpha: Double)? {
        let start = Double(index) * 0.14
        guard elapsed >= start, elapsed < 0.8 else { return nil }
        let u = (elapsed - start) / (0.8 - start)
        return (0.35 + 0.85 * u, (1 - u) * 0.75)
    }
    /// Spout stream droplet: parabolic arc from the crown.
    /// lane -2...2, phase 0...1 along its flight.
    static func spoutDrop(lane: Int, phase: Double,
                          height: Double)
        -> (x: Double, y: Double, r: Double, alpha: Double)? {
        guard height > 0.01, phase >= 0, phase <= 1 else { return nil }
        let spread = Double(lane) * 0.34
        let x = spread * phase
        let y = height * (1.25 * phase - 0.85 * phase * phase)
        return (x, y, 0.055 + 0.035 * phase,
                min(1, height * 2.5) * (1 - phase * 0.55))
    }
}

/// Attach ceremony after Tako Enchant: ink spreads both
/// ways from the grip (0.75 s), the window picture ripples
/// like jelly from the grip (0.85 s, bump scale decaying
/// -0.24*exp(-5.2t)*cos(17t)), peel runs back in 0.32 s.
enum PetAttachCeremony {
    static let spreadDuration: Double = 0.75
    static let jellyDuration: Double = 0.85
    static let peelDuration: Double = 0.32
    static func jellyScale(elapsed: Double) -> Double {
        guard elapsed >= 0, elapsed < jellyDuration else { return 0 }
        return -0.24 * exp(-elapsed * 5.2) * cos(elapsed * 17)
    }
    static func jellyRadius(elapsed: Double,
                            windowLongSide: Double) -> Double {
        windowLongSide * 0.42 * (1 + max(0, elapsed) * 1.2)
    }
    /// Grip point on the window edge, normalized 0...1 in
    /// AppKit axes (x right, y up): where the pet holds on.
    /// The ink spreads from here and the jelly ripples out
    /// of here (Tako Enchant contact point).
    static func gripPoint(edge: AttachEdge, along: Double)
        -> (x: Double, y: Double) {
        let a = petClamp(along, 0, 1)
        switch edge {
        case .left: return (0, a)
        case .right: return (1, a)
        case .top: return (a, 1)
        case .bottom: return (a, 0)
        }
    }
}

/// Dragging the attached window: the pet is pulled along by
/// its strands, so it lags, stretches and struggles — and a
/// hard enough shake/fling throws it off (detach), Tako's
/// "shaking the window hard throws it off" (Windows.swift:
/// 4 horizontal direction reversals of >2 pt within 1.1 s,
/// dizzy, tear off at (sign*260, -320 in Tako y-down
/// coords = +320 AppKit up here)). On top of the shake
/// rule, sustained violent acceleration builds strain past
/// the strands' limit and flings it off the same way.
/// Gentle drags only lag: strain stays low and the lag
/// spring settles back onto the edge. Pure logic; the
/// controller feeds window-origin deltas while the mouse is
/// down (programmatic moves / Space transitions never feed
/// it, so the follow gate semantics are untouched).
struct AttachDragStrain: Equatable {
    private(set) var strain: Double = 0        // 0...1+
    private(set) var lag = PetPoint(x: 0, y: 0)  // pet offset, pt
    private var velocity = PetPoint(x: 0, y: 0)  // smoothed pt/s
    private var lastSign: Double = 0
    private var legTravel: Double = 0  // signed pt this leg
    private var shakes: [Double] = []
    private var clock: Double = 0
    private var pressedFor: Double = 0

    // Carlton 2026-12-24: a slight window nudge threw it off.
    // Two misfires: Tako's >2 pt reversal rule counts ordinary
    // nudging back-and-forth into place, and raw per-tick
    // acceleration spikes on every drag start/stop (velocity
    // sampled at variable tick rate). Now only a deliberate
    // violent shake — 4 reversals whose legs each travel
    // >=55 pt inside 1.4 s — or sustained extreme smoothed
    // acceleration lets go. Ordinary slow/fast/steady drags,
    // nudges and start/stop transients never detach.
    static let shakeLegMin: Double = 55
    static let shakeWindow: Double = 1.4
    static let shakeReversals: Int = 4
    static let accelThreshold: Double = 30_000
    static let grabGrace: Double = 0.3

    /// Feed one window-origin delta. Returns the fling
    /// velocity when the strands let go this step, else nil.
    mutating func step(dx: Double, dy: Double, dt: Double,
                       pressed: Bool) -> PetPoint? {
        let h = min(max(dt, 1.0 / 240), 0.1)
        clock += h
        guard pressed else {
            // Released: strain bleeds off, lag springs home.
            pressedFor = 0
            legTravel = 0
            shakes.removeAll()
            strain = max(0, strain - h * 2.5)
            velocity = PetPoint(x: velocity.x * 0.8,
                                y: velocity.y * 0.8)
            lag = PetPoint(x: lag.x * exp(-h * 10),
                           y: lag.y * exp(-h * 10))
            if abs(lag.x) < 0.05 { lag.x = 0 }
            if abs(lag.y) < 0.05 { lag.y = 0 }
            return nil
        }
        pressedFor += h
        // A sampling gap (poll throttle, hitch) makes the
        // instantaneous velocity meaningless: re-baseline
        // instead of minting a fake acceleration spike.
        let gap = dt > 0.05
        let raw = PetPoint(x: dx / h, y: dy / h)
        let alpha = 1 - exp(-h * 18)
        let smoothed = gap ? raw : PetPoint(
            x: velocity.x + (raw.x - velocity.x) * alpha,
            y: velocity.y + (raw.y - velocity.y) * alpha)
        let accel = gap ? 0
            : hypot(smoothed.x - velocity.x,
                    smoothed.y - velocity.y) / h
        velocity = smoothed
        let v = smoothed
        if pressedFor > Self.grabGrace, !gap {
            // Violent shake: count a reversal only when the
            // leg that just ended travelled far enough that
            // no ordinary repositioning explains it.
            if abs(dx) > 2 {
                let sign: Double = dx > 0 ? 1 : -1
                if sign != lastSign {
                    if lastSign != 0,
                       abs(legTravel) >= Self.shakeLegMin {
                        shakes.append(clock)
                    }
                    lastSign = sign
                    legTravel = dx
                } else {
                    legTravel += dx
                }
                shakes.removeAll {
                    clock - $0 > Self.shakeWindow
                }
                if shakes.count >= Self.shakeReversals {
                    shakes.removeAll()
                    return PetPoint(x: sign * 260, y: 320)
                }
            } else {
                legTravel += dx
            }
            // Sustained extreme acceleration builds strain;
            // per-step cap + fast decay keep transients out.
            if accel > Self.accelThreshold {
                let inc = (accel - Self.accelThreshold)
                    / Self.accelThreshold * h * 1.5
                strain += min(inc, 0.05)
            } else {
                strain = max(0, strain - h * 2.5)
            }
        }
        // Lag: pulled opposite the window's motion, capped,
        // spring-smoothed so it stretches and settles.
        let cap = 26.0
        var target = PetPoint(x: -v.x * 0.016, y: -v.y * 0.016)
        let mag = hypot(target.x, target.y)
        if mag > cap {
            target = PetPoint(x: target.x / mag * cap,
                              y: target.y / mag * cap)
        }
        let k = 1 - exp(-h * 14)
        lag = PetPoint(x: lag.x + (target.x - lag.x) * k,
                       y: lag.y + (target.y - lag.y) * k)
        if strain >= 1 {
            strain = 0
            let sign: Double = v.x >= 0 ? 1 : -1
            return PetPoint(x: sign * 260 + v.x * 0.25,
                            y: 320 + v.y * 0.25)
        }
        return nil
    }

    mutating func reset() { self = AttachDragStrain() }
}

// MARK: - Attach border runner (Tako Enchant-style)
//
// Tako Enchant verbatim (MIT): uneven ink band on the four
// edges, one ink runner segment travelling it while it reads
// or works (reading 5 s/tail 0.09, working 2.2 s/tail 0.16),
// nothing else — no brand marquee, no glow, no dashed frame.
// Paused/un-authorized is Tako's idle: ink band only, runner
// hidden — the frame never claims to be looking when it is
// not. Reduce Motion parks the runner segment.

enum AttachBorderMode: Equatable {
    case watching   // attached, between OCR frames
    case active     // OCR running or recording while attached
    case paused     // watching paused / not authorized
}

struct AttachBorderRunner: Equatable {
    var period: Double      // seconds per lap
    var tail: Double        // segment length, fraction of edge
    var animated: Bool
}

enum AttachBorderPolicy {
    static func runner(mode: AttachBorderMode,
                       reduceMotion: Bool) -> AttachBorderRunner {
        switch mode {
        case .paused:
            // Carlton 2026-12-24: un-authorized/paused must
            // still read as attached — a slow short runner
            // over the ink band, never an invisible frame.
            return AttachBorderRunner(period: 8, tail: 0.06,
                                      animated: !reduceMotion)
        case .watching:
            return AttachBorderRunner(period: 5, tail: 0.09,
                                      animated: !reduceMotion)
        case .active:
            return AttachBorderRunner(period: 2.2, tail: 0.16,
                                      animated: !reduceMotion)
        }
    }

    /// Stroke window at lap fraction `t` (0..<1): a segment of
    /// `tail` length whose head has travelled t of the edge.
    /// Values may leave 0...1 at the wrap, exactly as the
    /// Core Animation strokeStart/strokeEnd pair is driven.
    static func strokeWindow(t: Double, tail: Double)
        -> (start: Double, end: Double) {
        let head = t - floor(t)
        return (start: head - tail, end: head)
    }
}

// MARK: - Screen-capture prompt policy (Tako Permissions-style)
//
// Attaching is the explicit "watch this window" act, so that
// is the one moment the system prompt may appear unprompted —
// and only once ever (Tako's asked-once rule). After a refusal
// the menu/bubble carry the guidance (open Settings, restart
// may be needed); re-attaching never re-prompts. Explicit menu
// actions (look once / enable continuous) may always ask.

enum ScreenCapturePromptPolicy {
    static func shouldPromptOnAttach(authorized: Bool,
                                     askedBefore: Bool) -> Bool {
        !authorized && !askedBefore
    }
}

// MARK: - Character grab (OCR characters flown home)
//
// When a continuous OCR frame materially changes (or a manual
// look finds new text), the pet stretches a tentacle toward
// the watched content, plucks a few of the frame's real
// characters and flies them back into its body. Pure timeline
// here; GooPetView only renders. Characters exist only in
// this transient animation — nothing new is persisted.
// Restrained: at most one grab per OCR frame, change-only
// (the store dedups), quiet activity / Reduce Motion off,
// and while recording it shrinks (fewer, smaller characters)
// instead of disappearing, since meetings are when it reads.

enum PetCharGrab {
    static let reachDuration: Double = 0.45
    static let flyDuration: Double = 1.05
    static var totalDuration: Double { reachDuration + flyDuration }
    static let maxCharacters = 8
    static let recordingMaxCharacters = 4

    /// Whether a grab may play at all.
    static func shouldPlay(activityLively: Bool,
                           reduceMotion: Bool,
                           isWatching: Bool) -> Bool {
        activityLively && !reduceMotion && isWatching
    }

    static func characterLimit(isRecording: Bool) -> Int {
        isRecording ? recordingMaxCharacters : maxCharacters
    }

    /// Pick the characters to fly: real OCR characters, spread
    /// across the text so a long frame still shows variety,
    /// whitespace/punctuation-only glyphs skipped.
    static func characters(from text: String,
                           limit: Int) -> [Character] {
        let pool = text.filter {
            !$0.isWhitespace && !$0.isNewline
        }
        guard limit > 0, !pool.isEmpty else { return [] }
        if pool.count <= limit { return Array(pool) }
        var out: [Character] = []
        for i in 0..<limit {
            let index = pool.index(
                pool.startIndex,
                offsetBy: i * pool.count / limit)
            out.append(pool[index])
        }
        return out
    }

    /// Tentacle extension 0...1 at `elapsed`: shoots out with
    /// an ease, holds while characters board, retracts as the
    /// last one lands.
    static func extensionAmount(elapsed: Double) -> Double {
        if elapsed <= 0 { return 0 }
        if elapsed < reachDuration {
            let t = elapsed / reachDuration
            return 1 - pow(1 - t, 3)
        }
        let retractStart = totalDuration - 0.3
        if elapsed > retractStart {
            let t = min(1, (elapsed - retractStart) / 0.3)
            return 1 - t * t
        }
        return 1
    }

    /// One character's flight: from the grab point (tentacle
    /// tip, toward the content) arcing into the body centre,
    /// staggered by index, shrinking as it is absorbed.
    /// Returns position in sprite coordinates plus scale/alpha.
    static func particle(index: Int, count: Int,
                         elapsed: Double, center: PetPoint,
                         direction: PetPoint, radius: Double)
        -> (position: PetPoint, scale: Double, alpha: Double)? {
        let stagger = Double(index) * 0.09
        let start = reachDuration * 0.8 + stagger
        let duration = flyDuration - stagger
        guard elapsed >= start, duration > 0 else { return nil }
        let t = (elapsed - start) / duration
        guard t <= 1 else { return nil }
        let dir = direction.unit
        let grab = center + dir * (radius * 2.45)
            + dir.normal * (Double(index)
                            - Double(max(0, count - 1)) / 2) * 16
        // Quadratic arc: control point lifted off the chord so
        // characters swoop instead of sliding straight in.
        let control = petMix(grab, center, 0.5)
            + dir.normal * (radius * 0.55)
            + PetPoint(x: 0, y: radius * 0.35)
        let eased = t * t * (3 - 2 * t)
        let a = petMix(grab, control, eased)
        let b = petMix(control, center, eased)
        let position = petMix(a, b, eased)
        let scale = petMix(1.15, 0.3, eased)
        let alpha = t < 0.12 ? t / 0.12
            : (t > 0.85 ? (1 - t) / 0.15 : 1)
        return (position, scale, alpha)
    }

    /// Grab point the tentacle reaches for (content side).
    static func grabPoint(center: PetPoint,
                          direction: PetPoint,
                          radius: Double) -> PetPoint {
        center + direction.unit * (radius * 2.45)
    }
}

// MARK: - Main window responsive layout
//
// Carlton (2026-12-25): in a small main window the four edges
// clipped and the middle content / input boxes squeezed and
// deformed. Root cause: sidebar min 250 + fixed 330/356 side
// panels + fixed 20pt padding left the detail column a few
// hundred points, and SwiftUI compressed/clipped instead of
// reflowing. Policy: a real minimum window, a narrower
// flexible sidebar that auto-collapses when narrow, tighter
// padding when narrow, and side panels that overlay (never
// squeeze) when the detail column cannot give the main
// column its minimum readable width.

enum MainWindowLayoutPolicy {
    static let minWindowWidth: Double = 720
    static let minWindowHeight: Double = 520
    static let sidebarMinWidth: Double = 210
    static let sidebarIdealWidth: Double = 252
    static let sidebarMaxWidth: Double = 300
    /// Below this window width the sidebar auto-collapses so
    /// the detail column keeps a usable width; crossing back
    /// restores it. Manual toggles inside a band are kept.
    static let sidebarCollapseBelow: Double = 840
    /// Minimum width the main detail column must keep; a side
    /// panel only sits beside it when both fit.
    static let mainColumnMinWidth: Double = 520

    static func sidebarCollapsed(windowWidth: Double) -> Bool {
        windowWidth < sidebarCollapseBelow
    }

    static func detailPadding(detailWidth: Double) -> Double {
        detailWidth < 640 ? 12 : 20
    }

    enum PanelPlacement: Equatable {
        case side
        case overlay
    }

    static func panelPlacement(detailWidth: Double,
                               panelWidth: Double) -> PanelPlacement {
        let needed = mainColumnMinWidth + panelWidth + 14
            + detailPadding(detailWidth: detailWidth) * 2
        return detailWidth >= needed ? .side : .overlay
    }

    /// Overlay panel width: full panel width when it fits with
    /// a margin, never wider than the detail column minus a
    /// sliver of content showing behind it.
    static func overlayPanelWidth(detailWidth: Double,
                                  panelWidth: Double) -> Double {
        min(panelWidth, max(280, detailWidth - 32))
    }
}
