// PetPhysicsCore.swift — pet activity, physics, soft-body feel, particles, face turn, platforms.
// Split from PresentationCore.swift by responsibility (pure move);
// Foundation-only so Tests/CoreTests can cover it without AppKit.

import Foundation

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
