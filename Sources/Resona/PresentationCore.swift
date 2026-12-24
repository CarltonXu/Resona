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

struct PetPhysicsState: Equatable {
    var position: PetPoint
    var velocity: PetPoint  // pt/s
    /// 1 = resting shape; < 1 squashed flat, > 1 stretched tall.
    var squash: Double = 1
    var squashVelocity: Double = 0
    var isResting = true

    static let gravity: Double = -1900        // pt/s^2 (goo falls, not drops)
    static let wallRestitution: Double = 0.42
    static let floorRestitution: Double = 0.36
    static let floorFriction: Double = 0.72   // horizontal keep factor per bounce
    static let restSpeed: Double = 90         // below this a bounce settles
    static let maxStep: Double = 1.0 / 30.0

    mutating func throwWith(velocity: PetPoint) {
        self.velocity = velocity
        isResting = false
        squash = 1.12  // stretch in the throw direction, springs back
        squashVelocity = 0
    }

    /// Advance one step inside `bounds` (the area the panel origin may
    /// occupy). Returns the impact speed when the pet hits the floor this
    /// step (for squash / landing reaction), else nil.
    @discardableResult
    mutating func step(dt rawDt: Double, bounds: PetRect) -> Double? {
        let dt = min(max(rawDt, 0), Self.maxStep)
        stepSquashSpring(dt: dt)
        guard !isResting, dt > 0 else { return nil }

        velocity.y += Self.gravity * dt
        position.x += velocity.x * dt
        position.y += velocity.y * dt

        if position.x < bounds.minX {
            position.x = bounds.minX
            velocity.x = -velocity.x * Self.wallRestitution
        } else if position.x > bounds.maxX {
            position.x = bounds.maxX
            velocity.x = -velocity.x * Self.wallRestitution
        }
        if position.y > bounds.maxY {
            position.y = bounds.maxY
            velocity.y = min(velocity.y, 0)
        }

        var impact: Double?
        if position.y <= bounds.minY {
            position.y = bounds.minY
            if velocity.y < 0 {
                impact = -velocity.y
                squash = max(0.62, 1 - min(0.38, impact! / 2400))
                squashVelocity = 0
                velocity.y = impact! * Self.floorRestitution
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

    mutating func step(dt rawDt: Double, target: PetPoint) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return }
        // Sub-step so a 60Hz frame stays stable at this stiffness.
        let steps = 2
        let h = dt / Double(steps)
        for _ in 0..<steps {
            velocity.x += ((target.x - position.x) * Self.stiffness
                           - velocity.x * Self.damping) * h
            velocity.y += ((target.y - position.y) * Self.stiffness
                           - velocity.y * Self.damping) * h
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
    /// toward the cursor and a voice swell, all as outline shaping
    /// (the springs then chase it, which is where the jelly lag
    /// comes from).
    static func restPoints(center: PetPoint, radius: Double,
                           squashY: Double, breath: Double,
                           lean: PetPoint, swell: Double) -> [PetPoint] {
        let squashX = 1 + (1 - squashY) * 0.62
        return (0..<count).map { i in
            let a = Double(i) / Double(count) * 2 * .pi
            let d = PetPoint(x: cos(a), y: sin(a))
            let leanMag = hypot(lean.x, lean.y)
            let toward = leanMag > 0
                ? max(0, (d.x * lean.x + d.y * lean.y) / leanMag) : 0
            let bulge = toward * toward * toward * leanMag * radius
            let r = radius * breath * swell
            return PetPoint(x: center.x + d.x * r * squashX + d.x * bulge,
                            y: center.y + d.y * r * squashY + d.y * bulge)
        }
    }

    mutating func step(dt rawDt: Double, rest: [PetPoint]) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0, rest.count == Self.count else { return }
        let steps = 2
        let h = dt / Double(steps)
        for _ in 0..<steps {
            var accel = [PetPoint](repeating: .zero, count: Self.count)
            for i in 0..<Self.count {
                let prev = points[(i + Self.count - 1) % Self.count]
                let next = points[(i + 1) % Self.count]
                accel[i].x = (rest[i].x - points[i].x) * Self.stiffness
                    + ((prev.x + next.x) / 2 - points[i].x) * Self.coupling
                    - velocities[i].x * Self.damping
                accel[i].y = (rest[i].y - points[i].y) * Self.stiffness
                    + ((prev.y + next.y) / 2 - points[i].y) * Self.coupling
                    - velocities[i].y * Self.damping
            }
            for i in 0..<Self.count {
                velocities[i].x += accel[i].x * h
                velocities[i].y += accel[i].y * h
                points[i].x += velocities[i].x * h
                points[i].y += velocities[i].y * h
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
}

/// Three attach strands: they shoot out one after another when the
/// pet sticks to a window and snap back one after another when it
/// is torn off (reach 0 = tucked in, 1 = fully stuck).
struct GooStrands: Equatable {
    static let count = 3
    var reach: [Double] = [0, 0, 0]
    var velocity: [Double] = [0, 0, 0]
    private(set) var stuck = false

    mutating func setStuck(_ value: Bool) { stuck = value }

    mutating func step(dt rawDt: Double) {
        let dt = min(max(rawDt, 0), PetPhysicsState.maxStep)
        guard dt > 0 else { return }
        for i in 0..<Self.count {
            // Stagger: strand i only starts once the previous one is
            // mostly out (or mostly back), giving the sequential
            // probe / snap feel.
            let gate: Double
            if stuck {
                gate = i == 0 ? 1 : min(1, max(0, (reach[i - 1] - 0.45) / 0.4))
            } else {
                gate = i == 0 ? 1 : min(1, max(0, (0.55 - reach[i - 1]) / 0.4))
            }
            let target = stuck ? 1.0 : 0.0
            let stiffness = 300.0 * gate
            velocity[i] += ((target - reach[i]) * stiffness
                            - velocity[i] * 19) * dt
            reach[i] += velocity[i] * dt
            if reach[i] < 0 { reach[i] = 0; velocity[i] = 0 }
            if reach[i] > 1.12 { reach[i] = 1.12; velocity[i] = 0 }
        }
    }

    var isSettled: Bool {
        let target = stuck ? 1.0 : 0.0
        return reach.allSatisfy { abs($0 - target) < 0.01 }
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
        // Goo body (radius 30 in the 160x140 sprite, centre y 0.40
        // from the bottom = 0.60 from the top).
        if ellipse(x, y, cx: 0.5, cy: 0.60, rx: 0.21, ry: 0.24) { return true }
        // Ear cups.
        if ellipse(x, y, cx: 0.31, cy: 0.58, rx: 0.055, ry: 0.09) { return true }
        if ellipse(x, y, cx: 0.69, cy: 0.58, rx: 0.055, ry: 0.09) { return true }
        // Leg band under the body.
        if y >= 0.76 && y <= 0.94 && x >= 0.28 && x <= 0.72 {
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
        ellipse(x, y, cx: 0.5, cy: 0.52, rx: 0.19, ry: 0.20)
    }
}

// MARK: - Frame-rate policy
//
// Canvas redraws are the pet's main CPU cost. Active interaction runs at
// display rate; recording keeps a smooth level-driven glow; idle breathing
// and sleeping drop to a few fps. The behaviour/physics timer follows the
// same tiers so an idle pet wakes the run loop ~10x/s, not 60x/s.

enum PetFramePolicy {
    static func canvasInterval(behaviour: PetBehaviour, isRecording: Bool,
                               isHovered: Bool, isDropTargeted: Bool) -> Double {
        switch behaviour {
        case .dragged, .thrown, .crawling, .reacting:
            return 1.0 / 60.0
        case .sleeping:
            return 1.0 / 10.0
        case .idle, .perched:
            if isDropTargeted || isHovered { return 1.0 / 60.0 }
            if isRecording { return 1.0 / 30.0 }
            return 1.0 / 20.0   // breathing/sway stays fluid, still cheap
        }
    }

    /// Controller tick (behaviour + gaze + click-through polling).
    /// Attached follow polling needs a steadier cadence so the pet
    /// tracks a moving window without visible lag.
    static func tickInterval(behaviour: PetBehaviour,
                             isAttached: Bool = false) -> Double {
        switch behaviour {
        case .dragged, .thrown, .crawling:
            return 1.0 / 60.0
        case .reacting:
            return 1.0 / 60.0
        case .idle, .perched, .sleeping:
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
