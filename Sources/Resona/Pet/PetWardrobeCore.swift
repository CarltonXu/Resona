// PetWardrobeCore.swift — pet wardrobe, outfit entrance and outfit physics.
// Split from PresentationCore.swift by responsibility (pure move);
// Foundation-only so Tests/CoreTests can cover it without AppKit.

import Foundation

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
