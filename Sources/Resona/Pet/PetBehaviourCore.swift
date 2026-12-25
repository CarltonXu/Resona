// PetBehaviourCore.swift — behaviour/mood machines, head-pat, hit-testing, character grab.
// Split from PresentationCore.swift by responsibility (pure move);
// Foundation-only so Tests/CoreTests can cover it without AppKit.

import Foundation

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
