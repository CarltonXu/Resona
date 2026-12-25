import Foundation

// MARK: - Perception pure logic (blueprint §2.9)
//
// Resona is ears + eyes, no hands: it listens, it looks at the one
// window the user explicitly attached the pet to, and it sprouts.
// Everything here is Foundation-only so Tests/CoreTests can cover it
// without AppKit: attach geometry (edge detection / follow offset /
// screen clamp), window identity matching (title/App normalization),
// OCR text cleaning/dedup, and the deterministic minutes source
// header + screen-text section composition. Platform calls
// (CGWindowList / Accessibility / ScreenCaptureKit / Vision) live in
// WindowAttachService.swift; state ownership in PerceptionStore.swift.
//
// Coordinates are AppKit screen coordinates (y-up), like PetRect.
// CGWindowList bounds are y-down from the primary display's top-left;
// `AttachGeometry.appKitFrame(fromCG:primaryHeight:)` converts.

// MARK: - Attached context (persisted, optional field on Recording)

/// The window the user attached the pet to: attention pointing +
/// context binding. Persisted as an optional field on `Recording`
/// (blueprint §6: old records decode without it, old builds ignore
/// it). No window id / pid is persisted — those are session-local.
struct AttachedWindowContext: Codable, Equatable {
    var appName: String
    var bundleID: String?
    var windowTitle: String
    var attachedAt: Date

    init(appName: String, bundleID: String? = nil,
         windowTitle: String, attachedAt: Date = Date()) {
        self.appName = WindowMatching.cleaned(appName)
        self.bundleID = bundleID
        self.windowTitle = WindowMatching.cleanedTitle(windowTitle, appName: appName)
        self.attachedAt = attachedAt
    }

    /// "腾讯会议 · 周会" — app alone when the title is unavailable
    /// (no Screen Recording / Accessibility permission yet), title
    /// alone when the app name is missing.
    var sourceLabel: String {
        switch (appName.isEmpty, windowTitle.isEmpty) {
        case (false, false): return "\(appName) · \(windowTitle)"
        case (false, true): return appName
        case (true, false): return windowTitle
        case (true, true): return ""
        }
    }

    /// Same binding, refreshed title (meeting renamed mid-session).
    func withTitle(_ title: String) -> AttachedWindowContext {
        var copy = self
        copy.windowTitle = WindowMatching.cleanedTitle(title, appName: appName)
        return copy
    }
}

/// One manually-triggered OCR frame of the attached window, cleaned
/// and deduped. Stored in `screen-text.json` beside the recording;
/// the image itself is never persisted (blueprint §2.9).
struct ScreenTextEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var capturedAt: Date
    var appName: String
    var windowTitle: String
    var text: String

    var sourceLabel: String {
        AttachedWindowContext(appName: appName, windowTitle: windowTitle,
                              attachedAt: capturedAt).sourceLabel
    }
}

// MARK: - Window candidates & attach geometry

/// One on-screen window as the platform layer reports it, already
/// converted to AppKit coordinates. `zIndex` is front-to-back order
/// (0 = frontmost) from CGWindowList.
struct WindowCandidate: Equatable {
    var windowID: UInt32
    var pid: Int32
    var appName: String
    var bundleID: String?
    var title: String
    var frame: PetRect
    var layer: Int
    var isOnScreen: Bool
    var zIndex: Int

    var context: AttachedWindowContext {
        AttachedWindowContext(appName: appName, bundleID: bundleID,
                              windowTitle: title)
    }
}

enum AttachEdge: String, Equatable {
    case left, right, top, bottom
}

/// Which side of the window edge the pet perches on. Carlton's
/// rule: when the window edge is flush with (or too near) the
/// screen edge, the pet perches *inside* the window content,
/// hugging that edge from within; when there is room outside
/// the window, it perches outside as before. Decided by how
/// much of the outside placement would actually be visible.
enum AttachSide: String, Equatable {
    case outside
    case inside
}

/// Where the sprite lands when it snaps to a window edge, plus the
/// along-edge ratio (0...1, sprite centre projection) that follow
/// mode preserves across window moves/resizes.
struct AttachPlacement: Equatable {
    var windowID: UInt32
    var edge: AttachEdge
    var side: AttachSide = .outside
    var spriteOrigin: PetPoint
    var alongRatio: Double
    var distance: Double
}

enum AttachGeometry {
    /// Sprite centre within this distance of an edge segment snaps.
    static let snapThreshold: Double = 76
    /// Legacy sprite-frame grip. Kept for reference; placement
    /// is body-hug based (below), because the drawn body sits
    /// low in the sprite frame (centre y = 0.46·height), so a
    /// uniform frame grip left the dome ~16pt off a top edge
    /// it perched inside, vs ~4pt at the bottom — Carlton's
    /// "top attach has a blank gap" feedback.
    static let gripOverlap: Double = 30
    /// Body-to-window-edge gap on every edge and side.
    static let hugGap: Double = 2
    /// Drawn body radius / centre in sprite coordinates
    /// (GooPetView: radius 30, centre x mid, y 0.46·height).
    static let bodyRadius: Double = 30

    static func bodyCentre(spriteSize: PetSize) -> PetPoint {
        PetPoint(x: spriteSize.width / 2,
                 y: spriteSize.height * 0.46)
    }

    /// Where the window edge line falls inside the sprite
    /// (strand anchor coordinate along the edge normal), for
    /// the body-hug origin below. The goo view anchors its
    /// strand feet exactly here, on the glass.
    static func anchorOffset(edge: AttachEdge, side: AttachSide,
                             spriteSize: PetSize) -> Double {
        let c = bodyCentre(spriteSize: spriteSize)
        switch (edge, side) {
        case (.left, .outside), (.right, .inside):
            return c.x + bodyRadius + hugGap
        case (.left, .inside), (.right, .outside):
            return c.x - bodyRadius - hugGap
        case (.top, .inside), (.bottom, .outside):
            return c.y + bodyRadius + hugGap
        case (.top, .outside), (.bottom, .inside):
            return c.y - bodyRadius - hugGap
        }
    }
    // MARK: Magnet preview (drag feelers + pull)
    //
    // While carried near a candidate edge the three strands
    // reach for it (further the closer) and the drag spring
    // target leans into the snap spot, so release feels pulled
    // in. Regression note: the body-hug geometry change made
    // the *preview* strand anchor reuse the attached anchor
    // (hugGap past the body), shrinking feelers from ~20pt
    // beyond the body to 2pt — the magnet vanished visually.
    // Preview anchors are feelerReach past the body; only the
    // attached anchor sits on the edge line.

    /// 0 at the snap threshold, 1 on the edge.
    static func magnetStrength(distance: Double) -> Double {
        min(max(1 - distance / snapThreshold, 0), 1)
    }

    /// Fraction of the way from cursor target to snap spot the
    /// drag spring aims at: a lean at the threshold, a clear
    /// pull up close. Never 1 — the cursor stays in charge.
    static func magnetPull(distance: Double) -> Double {
        let s = magnetStrength(distance: distance)
        return 0.15 + 0.45 * s * s
    }

    /// How far past the body surface a preview feeler reaches.
    static func feelerReach(strength: Double) -> Double {
        16 + 30 * min(max(strength, 0), 1)
    }

    /// Sign of the direction from body centre toward the
    /// candidate window along the edge normal (sprite coords).
    static func feelerDirection(edge: AttachEdge,
                                side: AttachSide) -> Double {
        switch (edge, side) {
        case (.left, .outside), (.right, .inside),
             (.top, .inside), (.bottom, .outside):
            return 1
        case (.left, .inside), (.right, .outside),
             (.top, .outside), (.bottom, .inside):
            return -1
        }
    }

    /// Windows smaller than this are palettes/utilities, not targets.
    static let minWindowWidth: Double = 260
    static let minWindowHeight: Double = 170
    /// Front windows win ties: each z-step costs this much distance.
    static let zIndexPenalty: Double = 3

    /// CGWindowList bounds (y-down, origin at primary display
    /// top-left) to AppKit frame (y-up).
    static func appKitFrame(fromCG cg: PetRect,
                            primaryHeight: Double) -> PetRect {
        PetRect(origin: PetPoint(x: cg.origin.x,
                                 y: primaryHeight - cg.origin.y - cg.size.height),
                size: cg.size)
    }

    static func isAttachable(_ candidate: WindowCandidate,
                             ownPID: Int32) -> Bool {
        candidate.layer == 0
            && candidate.isOnScreen
            && candidate.pid != ownPID
            && candidate.frame.size.width >= minWindowWidth
            && candidate.frame.size.height >= minWindowHeight
            && !WindowMatching.cleaned(candidate.appName).isEmpty
    }

    /// Best snap for the sprite at its current frame, or nil when no
    /// edge is near enough (dropped in open space / deep inside a
    /// window = free placement, the pre-attach behaviour).
    static func bestSnap(spriteFrame: PetRect,
                         candidates: [WindowCandidate],
                         ownPID: Int32,
                         screens: [PetRect] = []) -> AttachPlacement? {
        var best: (placement: AttachPlacement, score: Double)?
        for candidate in candidates where isAttachable(candidate, ownPID: ownPID) {
            for edge in [AttachEdge.left, .right, .top, .bottom] {
                let distance = distanceFromCentre(of: spriteFrame,
                                                  to: edge, of: candidate.frame)
                guard distance <= snapThreshold else { continue }
                let score = distance + Double(candidate.zIndex) * zIndexPenalty
                if let current = best, score >= current.score { continue }
                let ratio = alongRatio(spriteFrame: spriteFrame,
                                       edge: edge, window: candidate.frame)
                let side = placementSide(
                    edge: edge, ratio: ratio,
                    spriteSize: spriteFrame.size,
                    window: candidate.frame, screens: screens)
                best = (AttachPlacement(
                    windowID: candidate.windowID,
                    edge: edge,
                    side: side,
                    spriteOrigin: origin(edge: edge, side: side,
                                         ratio: ratio,
                                         spriteSize: spriteFrame.size,
                                         window: candidate.frame),
                    alongRatio: ratio,
                    distance: distance), score)
            }
        }
        return best?.placement
    }

    /// Distance from the sprite centre to an edge segment (the
    /// projection is clamped to the segment, so corners measure to
    /// the corner point).
    static func distanceFromCentre(of sprite: PetRect, to edge: AttachEdge,
                                   of window: PetRect) -> Double {
        let cx = sprite.midX
        let cy = sprite.midY
        switch edge {
        case .left:
            let y = min(max(cy, window.minY), window.maxY)
            return hypot(cx - window.minX, cy - y)
        case .right:
            let y = min(max(cy, window.minY), window.maxY)
            return hypot(cx - window.maxX, cy - y)
        case .top:
            let x = min(max(cx, window.minX), window.maxX)
            return hypot(cx - x, cy - window.maxY)
        case .bottom:
            let x = min(max(cx, window.minX), window.maxX)
            return hypot(cx - x, cy - window.minY)
        }
    }

    /// Sprite-centre position along an edge as 0...1 (left/bottom
    /// origin, matching AppKit axes), clamped.
    static func alongRatio(spriteFrame: PetRect, edge: AttachEdge,
                           window: PetRect) -> Double {
        switch edge {
        case .left, .right:
            guard window.size.height > 0 else { return 0.5 }
            return min(max((spriteFrame.midY - window.minY)
                           / window.size.height, 0), 1)
        case .top, .bottom:
            guard window.size.width > 0 else { return 0.5 }
            return min(max((spriteFrame.midX - window.minX)
                           / window.size.width, 0), 1)
        }
    }

    /// Sprite origin for an edge + ratio against a (possibly
    /// moved / resized) window frame. The normal-axis position
    /// is body-hug: the drawn body's edge sits `hugGap` from
    /// the window edge on all four edges, inside or outside —
    /// no blank strip at the top (or anywhere). The along-edge
    /// coordinate is clamped so the sprite never slides fully
    /// past a corner. No screen/visibleFrame clamp applies
    /// here: a window flush with the screen top (under the
    /// menu bar) perches inside with the dome hugGap below its
    /// top edge; the transparent panel margin may slide under
    /// the menu bar, the body never does.
    static func origin(edge: AttachEdge, side: AttachSide = .outside,
                       ratio: Double,
                       spriteSize: PetSize, window: PetRect) -> PetPoint {
        let r = min(max(ratio, 0), 1)
        let c = bodyCentre(spriteSize: spriteSize)
        switch edge {
        case .left, .right:
            let centreY = window.minY + r * window.size.height
            let y = clamp(centreY - c.y,
                          window.minY - spriteSize.height * 0.35,
                          window.maxY - spriteSize.height * 0.65)
            let x: Double
            switch (edge, side) {
            case (.left, .outside), (.right, .inside):
                // Body's right edge hugGap from the window edge.
                let edgeX = edge == .left ? window.minX : window.maxX
                x = edgeX - hugGap - (c.x + bodyRadius)
            case (.left, .inside), (.right, .outside):
                // Body's left edge hugGap from the window edge.
                let edgeX = edge == .left ? window.minX : window.maxX
                x = edgeX + hugGap - (c.x - bodyRadius)
            default:
                x = window.minX
            }
            return PetPoint(x: x, y: y)
        case .top, .bottom:
            let centreX = window.minX + r * window.size.width
            let x = clamp(centreX - c.x,
                          window.minX - spriteSize.width * 0.35,
                          window.maxX - spriteSize.width * 0.65)
            let y: Double
            switch (edge, side) {
            case (.top, .inside), (.bottom, .outside):
                // Dome hugGap from the window edge.
                let edgeY = edge == .top ? window.maxY : window.minY
                y = edgeY - hugGap - (c.y + bodyRadius)
            case (.top, .outside), (.bottom, .inside):
                // Body's underside hugGap from the window edge.
                let edgeY = edge == .top ? window.maxY : window.minY
                y = edgeY + hugGap - (c.y - bodyRadius)
            default:
                y = window.minY
            }
            return PetPoint(x: x, y: y)
        }
    }

    /// Inside/outside decision for one edge. The outside
    /// placement is used only when (nearly) all of it would be
    /// visible on some screen — a window flush with the screen
    /// edge, or with only a sliver of desktop beside it, puts
    /// the pet inside instead. Adjacent displays count: an
    /// outside placement landing on the neighbouring screen is
    /// visible and stays outside. `previous` adds hysteresis
    /// while following a moving window so the pet does not
    /// flip sides when the gap hovers at the threshold.
    static func placementSide(edge: AttachEdge, ratio: Double,
                              spriteSize: PetSize, window: PetRect,
                              screens: [PetRect],
                              previous: AttachSide? = nil) -> AttachSide {
        guard !screens.isEmpty else { return .outside }
        let outsideOrigin = origin(edge: edge, side: .outside,
                                   ratio: ratio,
                                   spriteSize: spriteSize, window: window)
        let frame = PetRect(origin: outsideOrigin, size: spriteSize)
        let visible = screens.reduce(0) {
            $0 + frame.intersectionArea(with: $1)
        }
        let fraction = visible
            / max(1, spriteSize.width * spriteSize.height)
        switch previous {
        case .inside:
            // Come back out only when clearly roomy again.
            return fraction >= 0.98 ? .outside : .inside
        case .outside:
            return fraction >= 0.90 ? .outside : .inside
        case nil:
            return fraction >= 0.95 ? .outside : .inside
        }
    }

    /// Follow position: edge origin for the window's current frame,
    /// clamped into the visible screens so a window dragged partly
    /// off-screen never takes the pet fully off-screen with it.
    static func followOrigin(edge: AttachEdge,
                             side: AttachSide = .outside,
                             ratio: Double,
                             spriteSize: PetSize, window: PetRect,
                             screens: [PetRect]) -> PetPoint {
        let raw = origin(edge: edge, side: side, ratio: ratio,
                         spriteSize: spriteSize, window: window)
        // Inside perch: the pet is within the window content,
        // which is itself on-screen; never rescue-clamp it
        // away from the border (top-inside under the menu bar
        // was pulled down off the window's top edge).
        if side == .inside, edge == .top { return raw }
        guard !screens.isEmpty else { return raw }
        let frame = PetRect(origin: raw, size: spriteSize)
        // The sprite may hang past a screen edge by design; only
        // rescue it when it would be mostly lost (less than a
        // third visible on any screen — e.g. the grip-only
        // overhang on a full-screen window's edge, which clamps
        // to just inside the screen, still hugging the edge).
        let visible = screens.map { frame.intersectionArea(with: $0) }.max() ?? 0
        if visible >= spriteSize.width * spriteSize.height / 3 {
            return raw
        }
        return PresentationGeometry.clamp(frame: frame, into: screens,
                                          margin: 4).origin
    }

    private static func clamp(_ value: Double, _ low: Double,
                              _ high: Double) -> Double {
        if high <= low { return low }
        return min(max(value, low), high)
    }
}

/// Raw signals about the attached window between polls, gathered
/// by the platform layer (CGWindowList + owner-app state +
/// Accessibility minimized state). `minimized` is tri-state:
/// true/false only when Accessibility positively answered, nil
/// when untrusted or ambiguous (another window of the app is
/// minimized but cannot be matched to the bound one).
struct AttachedWindowSignals: Equatable {
    var infoExists: Bool
    var isOnScreen: Bool
    var alpha: Double
    var ownerHidden: Bool = false
    var minimized: Bool? = nil
}

/// What happened to the attached window between polls.
///
/// Switching Space must NOT detach (Carlton, 2026-12-24: swiping
/// left/right between desktops pushed the attached pet onto the
/// other desktop and detached it): the binding suspends
/// (`.offSpace`), pet/border/chip stay pinned to the target's
/// Space where macOS hides them, OCR pauses, and switching back
/// resumes in place. Only a truly closed window (`.gone`) or a
/// positively minimized/hidden one (`.hiddenOrMinimized`)
/// detaches. `.missing` is the ambiguous disappearance — off
/// screen with no positive signal and no Space switch to explain
/// it (minimize/hide without Accessibility trust, or the first
/// polls of a Space transition before the notification lands);
/// the store gives it AttachSpacePolicy.missingGrace to resolve
/// into present/offSpace before detaching as hidden.
enum AttachedWindowPresence: Equatable {
    case present
    case offSpace
    case missing
    case hiddenOrMinimized
    case gone

    /// `spaceSwitchSincePresent`: an active-Space change was
    /// noted after the last poll that saw the window present —
    /// the disappearance is explained by the user switching
    /// desktops, not by the window minimizing (a minimize after
    /// switching back has a present poll after the change, so
    /// this is false again). `wasOffSpace`: already suspended;
    /// staying off screen keeps the suspension until the window
    /// returns, closes, or positively minimizes/hides.
    static func classify(signals: AttachedWindowSignals,
                         spaceSwitchSincePresent: Bool = false,
                         wasOffSpace: Bool = false)
        -> AttachedWindowPresence {
        guard signals.infoExists else { return .gone }
        if signals.ownerHidden || signals.minimized == true {
            return .hiddenOrMinimized
        }
        if signals.isOnScreen {
            return signals.alpha > 0.01 ? .present : .hiddenOrMinimized
        }
        if signals.alpha <= 0.01 { return .hiddenOrMinimized }
        // Off screen, opaque, app not hidden, not positively
        // minimized: another Space (or an inactive tab, which
        // Accessibility reports as not minimized) when any
        // signal says so; otherwise ambiguous.
        if signals.minimized == false || spaceSwitchSincePresent
            || wasOffSpace {
            return .offSpace
        }
        return .missing
    }
}

/// Timing/decision rules for Space switches around an
/// attachment (see AttachedWindowPresence). Pure so the
/// transition races are unit-tested without a window server.
enum AttachSpacePolicy {
    /// How long an ambiguous disappearance may last before it
    /// is treated as minimize/hide and detaches. Covers a Space
    /// transition whose activeSpaceDidChange notification lands
    /// after the window already reads off-screen, and a swipe
    /// that bounces back; short enough that a real minimize
    /// (no Accessibility signal) still detaches promptly.
    static let missingGrace: Double = 1.2
    /// After a Space change, wait this long before concluding
    /// "we are back on the pet's Space but the target is gone"
    /// (minimized/hidden while away) or re-pinning panels —
    /// mid-transition isOnActiveSpace/isOnScreen readings are
    /// not settled yet.
    static let settle: Double = 0.8

    /// Suspended on another Space, a later Space change brought
    /// the pet's own Space back to the front, yet the target is
    /// still not on screen and not positively merely tabbed
    /// (`minimizedKnownNotMinimized`): it was minimized/hidden
    /// while the user was away — detach instead of leaving a
    /// border watching empty desktop. No Space change after
    /// suspension (e.g. an inactive tab on this very Space)
    /// never detaches here; selecting the tab resumes.
    static func shouldDetachReturnedTarget(
        wasOffSpace: Bool, panelOnActiveSpace: Bool,
        minimizedKnownNotMinimized: Bool,
        spaceChangedAfterSuspension: Bool,
        secondsSinceSpaceChange: Double?) -> Bool {
        guard wasOffSpace, panelOnActiveSpace,
              !minimizedKnownNotMinimized,
              spaceChangedAfterSuspension,
              let secondsSinceSpaceChange else { return false }
        return secondsSinceSpaceChange >= settle
    }

    /// The target is present on the active Space but the pet
    /// panel is not (the window was carried to another Space,
    /// or it joins all Spaces itself): re-pin the attach panels
    /// onto the active Space once per switch instead of leaving
    /// the pet behind on the old desktop. One attempt only — if
    /// the re-pin does not take, repeating it every tick would
    /// flicker; the next Space change re-arms it.
    static func shouldRepinPanels(
        targetPresent: Bool, panelOnActiveSpace: Bool,
        secondsSinceSpaceChange: Double?,
        alreadyAttempted: Bool) -> Bool {
        guard targetPresent, !panelOnActiveSpace,
              !alreadyAttempted else { return false }
        guard let secondsSinceSpaceChange else { return true }
        return secondsSinceSpaceChange >= settle
    }
}

/// Frame gate for compositor transitions (Carlton, 2026-12-24:
/// switching pages/desktops the pet and its runner border
/// detached from the window mid-switch and only recovered
/// afterwards; in Mission Control the pet jumped without
/// stopping).
///
/// Root cause: during a Space swipe, a Stage Manager / tiling
/// animation, and above all Mission Control, CGWindowList
/// reports the *transformed* bounds — the window sliding with
/// the desktop, or shrunk into its Mission Control thumbnail.
/// The attach panels live on the same Space, so the compositor
/// already moves them with the window; chasing the transformed
/// bounds in absolute coordinates applies the transform twice,
/// which is exactly the visible detachment, and in Mission
/// Control each reposition re-lays-out the thumbnail, which
/// feeds the next poll a new rect — the jumping loop.
///
/// The gate therefore never follows a sample that looks like a
/// compositor transform rather than a real window move:
/// aspect-preserved scaling (thumbnail / zoom transition), a
/// large origin jump with unchanged size (desktop swipe), or
/// a one-poll size change too large for a hand resize. Held
/// samples keep the last stable frame frozen — pet, border,
/// chip and chat stay exactly where they were relative to the
/// window, and the compositor carries them through the
/// transition. A held frame is accepted only once it has been
/// stable for `settleStable` (a real tiling/zoom landing), or
/// immediately when the sample returns to the stable frame
/// (switch bounced back / Mission Control exited onto the
/// same window — recovery is same-poll, no lag). A deep
/// aspect-preserved shrink (a Mission Control thumbnail) is
/// held far longer (`deepSettleStable`): accepting it would
/// corrupt the stable frame and leave the pet offset for a
/// beat after exiting Mission Control. The one legitimate
/// deep change, entering full screen, lands on a screen-sized
/// frame and settles at the ordinary rate. A mouse press
/// exempts origin jumps and moderate scaling (the user is
/// dragging/resizing the window by hand), but never a deep
/// shrink — pressing a Mission Control thumbnail must not
/// adopt the thumbnail rect.
enum AttachTransitionPolicy {
    /// How long a held (suspect) frame must stay put before it
    /// is accepted as the window's real new geometry.
    static let settleStable: Double = 0.45
    /// Deep aspect-preserved shrink/grow (Mission Control
    /// thumbnail scale): held this long before acceptance, so
    /// a normal Mission Control visit never corrupts the
    /// stable frame; a genuine deep zoom still lands, late.
    static let deepSettleStable: Double = 4.0
    /// Origin jump (points, one poll, size unchanged) that no
    /// hand drag produces between display-rate polls.
    static let jumpDistance: Double = 220
    /// One-poll relative size change beyond hand resizing.
    static let abruptSizeChange: Double = 0.35

    static func approxEqual(_ a: PetRect, _ b: PetRect,
                            tolerance: Double = 2) -> Bool {
        abs(a.origin.x - b.origin.x) <= tolerance
            && abs(a.origin.y - b.origin.y) <= tolerance
            && abs(a.size.width - b.size.width) <= tolerance
            && abs(a.size.height - b.size.height) <= tolerance
    }

    /// Aspect-preserved scale of `sample` vs `stable`, nil when
    /// the aspect changed (an ordinary resize) or either frame
    /// is degenerate.
    static func uniformScale(stable: PetRect,
                             sample: PetRect) -> Double? {
        guard stable.size.width > 1, stable.size.height > 1,
              sample.size.width > 1, sample.size.height > 1
        else { return nil }
        let sx = sample.size.width / stable.size.width
        let sy = sample.size.height / stable.size.height
        guard abs(sx - sy) <= 0.03 else { return nil }
        return (sx + sy) / 2
    }

    /// A Mission Control thumbnail (or the deep end of a zoom
    /// transition): uniformly scaled well away from 1.
    static func isDeepScale(stable: PetRect,
                            sample: PetRect) -> Bool {
        guard let scale = uniformScale(stable: stable,
                                       sample: sample)
        else { return false }
        return scale <= 0.82 || scale >= 1.22
    }

    /// Does this sample look like a compositor transform
    /// rather than the window really being there?
    static func isTransformSuspect(stable: PetRect,
                                   sample: PetRect,
                                   mousePressed: Bool) -> Bool {
        if approxEqual(stable, sample) { return false }
        if let scale = uniformScale(stable: stable, sample: sample),
           scale < 0.94 || scale > 1.06 {
            // Hand corner-resize can scale uniformly a little;
            // a deep shrink under a press is a Mission Control
            // thumbnail being clicked, never a resize.
            if mousePressed, scale > 0.82, scale < 1.22 {
                return false
            }
            return true
        }
        let sizeUnchanged = abs(sample.size.width
                                - stable.size.width) <= 2
            && abs(sample.size.height - stable.size.height) <= 2
        if sizeUnchanged, !mousePressed {
            let jump = hypot(sample.origin.x - stable.origin.x,
                             sample.origin.y - stable.origin.y)
            if jump > jumpDistance { return true }
        }
        if !mousePressed, stable.size.width > 1,
           stable.size.height > 1 {
            let dw = abs(sample.size.width - stable.size.width)
                / stable.size.width
            let dh = abs(sample.size.height - stable.size.height)
                / stable.size.height
            if dw > abruptSizeChange || dh > abruptSizeChange {
                return true
            }
        }
        return false
    }

    /// A sample that fills a screen is a full-screen landing,
    /// not a thumbnail: it settles at the ordinary rate even
    /// though the scale change is deep.
    static func fillsScreen(_ sample: PetRect,
                            screens: [PetRect]) -> Bool {
        screens.contains { approxEqual(sample, $0, tolerance: 6) }
    }
}

/// Stateful gate over successive follow samples (see
/// AttachTransitionPolicy). Pure: the store feeds it the last
/// accepted frame, each new sample, and a monotonic clock.
struct AttachFrameGate: Equatable {
    private(set) var pending: PetRect?
    private(set) var pendingSince: Double?
    /// True while a transform-suspect sample is being held:
    /// the controller freezes pet/border/chip/chat placement
    /// and stack ordering for exactly this span.
    var isHolding: Bool { pending != nil }

    mutating func reset() {
        pending = nil
        pendingSince = nil
    }

    /// Accept `sample` as the window's real frame?
    mutating func decide(stable: PetRect, sample: PetRect,
                         mousePressed: Bool,
                         screens: [PetRect] = [],
                         now: Double) -> Bool {
        // Back where we were (swipe bounced, Mission Control
        // exited onto the same window): accept this very poll
        // so recovery has no settle lag.
        if AttachTransitionPolicy.approxEqual(stable, sample) {
            reset()
            return true
        }
        guard AttachTransitionPolicy.isTransformSuspect(
            stable: stable, sample: sample,
            mousePressed: mousePressed) else {
            reset()
            return true
        }
        // Suspect: hold the stable frame. The pending frame
        // only starts its settle clock once it stops moving —
        // transition intermediates keep resetting it, so the
        // gate opens on the landing frame, never mid-flight.
        if let pending,
           AttachTransitionPolicy.approxEqual(pending, sample) {
            let deep = AttachTransitionPolicy.isDeepScale(
                stable: stable, sample: sample)
                && !AttachTransitionPolicy.fillsScreen(
                    sample, screens: screens)
            let settle = deep
                ? AttachTransitionPolicy.deepSettleStable
                : AttachTransitionPolicy.settleStable
            if let since = pendingSince, now - since >= settle {
                reset()
                return true
            }
            return false
        }
        // The user grabbed the (really resized) window and is
        // moving it: a pressed origin move of the pending
        // frame is a hand on the window, not a thumbnail.
        if mousePressed, let pending,
           hypot(sample.origin.x - pending.origin.x,
                 sample.origin.y - pending.origin.y) > 8 {
            reset()
            return true
        }
        pending = sample
        pendingSince = now
        return false
    }
}

// MARK: - Window identity matching / normalization

enum WindowMatching {
    /// Trim + collapse internal whitespace (incl. full-width space).
    static func cleaned(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{3000}" })
            .joined(separator: " ")
    }

    /// Display title: cleaned, with a trailing "- AppName" style
    /// suffix removed (Chrome/Office append it; the source label
    /// already carries the app name separately).
    static func cleanedTitle(_ title: String, appName: String) -> String {
        var result = cleaned(title)
        let app = cleaned(appName)
        guard !app.isEmpty else { return result }
        for separator in [" - ", " — ", " – ", " | ", " · "] {
            let suffix = separator + app
            if result.lowercased().hasSuffix(suffix.lowercased()),
               result.count > suffix.count {
                result = cleaned(String(result.dropLast(suffix.count)))
                break
            }
        }
        return result
    }

    static func normalizedKey(_ text: String) -> String {
        cleaned(text).lowercased()
    }

    /// Identity comparison for "is this still the window we bound":
    /// bundle id wins when both sides have one; an empty title on
    /// either side (permission not yet granted) does not break the
    /// match, a different non-empty title does.
    static func sameWindow(_ a: AttachedWindowContext,
                           _ b: AttachedWindowContext) -> Bool {
        if let lhs = a.bundleID, let rhs = b.bundleID, !lhs.isEmpty, !rhs.isEmpty {
            guard lhs == rhs else { return false }
        } else {
            guard normalizedKey(a.appName) == normalizedKey(b.appName) else {
                return false
            }
        }
        if a.windowTitle.isEmpty || b.windowTitle.isEmpty { return true }
        return normalizedKey(a.windowTitle) == normalizedKey(b.windowTitle)
    }
}

// MARK: - OCR text cleaning / dedup

enum OCRTextCleaner {
    static let maxLines = 120
    static let maxCharacters = 6000

    /// Clean one frame's recognized lines: trim, drop symbol-only
    /// noise and single Latin characters (window chrome artifacts),
    /// dedupe preserving order. Single CJK characters are kept —
    /// they carry meaning (e.g. a lone agenda item).
    static func clean(lines: [String]) -> String {
        var seen: Set<String> = []
        var kept: [String] = []
        for raw in lines {
            let line = WindowMatching.cleaned(raw)
            guard isMeaningful(line) else { continue }
            let key = comparisonKey(line)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            kept.append(line)
            if kept.count >= maxLines { break }
        }
        var text = kept.joined(separator: "\n")
        if text.count > maxCharacters {
            text = String(text.prefix(maxCharacters))
        }
        return text
    }

    static func isMeaningful(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        let meaningful = line.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        guard !meaningful.isEmpty else { return false }
        if meaningful.count == 1 {
            // Keep a lone CJK character, drop a lone Latin/digit.
            return meaningful.first.map { $0.value >= 0x2E80 } ?? false
        }
        return true
    }

    /// Whitespace/punctuation-insensitive key for dedup: OCR of the
    /// same slide rarely reproduces spacing or punctuation exactly.
    static func comparisonKey(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }.map { Character($0) })
    }

    /// Merge a new entry into the session's list. A re-OCR of the
    /// same frame (equal key, or one text containing the other)
    /// keeps the longer text instead of stacking duplicates.
    /// Returns the merged list and whether anything changed.
    // Containment dedup used to recompute every entry's comparison
    // key for every pair and run naive String.contains over
    // multi-thousand-character OCR texts: 300 daily 所见 entries
    // took 16–48 s on the main thread (measured on Mac mini),
    // freezing the whole UI on every OCR entry and page switch.
    // The helpers below keep the exact same semantics (same scan
    // order, same equal/contained/replace outcomes) but compute
    // each key once as scalars and use a 32-scalar window-hash
    // index to find containment candidates: if A contains B, B's
    // first window occurs in A, so only owners of that window
    // hash can contain B. Candidates are verified exactly.
    private static let windowSize = 32

    private static func comparisonScalars(_ text: String) -> [UInt32] {
        text.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map { $0.value }
    }

    private static func windowHash(_ scalars: ArraySlice<UInt32>) -> UInt64 {
        var hash: UInt64 = 0
        for value in scalars {
            hash = hash &* 31 &+ UInt64(value) &+ 1
        }
        return hash
    }

    private static func firstWindowHash(_ scalars: [UInt32]) -> UInt64? {
        guard scalars.count >= windowSize else { return nil }
        return windowHash(scalars.prefix(windowSize))
    }

    private static func allWindowHashes(_ scalars: [UInt32]) -> Set<UInt64> {
        guard scalars.count >= windowSize else { return [] }
        var hashes = Set<UInt64>()
        hashes.reserveCapacity(scalars.count)
        var hash = windowHash(scalars.prefix(windowSize))
        hashes.insert(hash)
        var power: UInt64 = 1
        for _ in 0..<(windowSize - 1) { power = power &* 31 }
        for index in windowSize..<scalars.count {
            hash = (hash &- (UInt64(scalars[index - windowSize]) &+ 1) &* power)
                &* 31 &+ UInt64(scalars[index]) &+ 1
            hashes.insert(hash)
        }
        return hashes
    }

    /// Window hashes at stride offsets, for the owner index:
    /// indexing every window of every kept entry is 1.8M entries
    /// at daily-record scale; stride 8 keeps the index small and
    /// probing the new key's windows at offsets 0..<8 still finds
    /// every possible containment (the aligned window is one of
    /// those probes whenever the new key is at least
    /// windowSize + stride long).
    private static let indexStride = 8

    private static func indexedWindowHashes(
        _ scalars: [UInt32]
    ) -> Set<UInt64> {
        guard scalars.count >= windowSize else { return [] }
        var hashes = Set<UInt64>()
        var start = 0
        while start + windowSize <= scalars.count {
            hashes.insert(windowHash(
                scalars[start..<(start + windowSize)]))
            start += indexStride
        }
        return hashes
    }

    /// Probe hashes for finding owners that could contain a key:
    /// nil when the key is too short for the stride index (caller
    /// falls back to checking every entry; the needle is short).
    private static func probeHashes(_ scalars: [UInt32]) -> [UInt64]? {
        guard scalars.count >= windowSize + indexStride else {
            return nil
        }
        return (0..<indexStride).map {
            windowHash(scalars[$0..<($0 + windowSize)])
        }
    }

    private static func containsScalars(
        _ haystack: [UInt32], _ needle: [UInt32]
    ) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else {
            return false
        }
        let first = needle[0]
        outer: for start in 0...(haystack.count - needle.count)
        where haystack[start] == first {
            for offset in 1..<needle.count
            where haystack[start + offset] != needle[offset] {
                continue outer
            }
            return true
        }
        return false
    }

    /// One ordered merge scan over precomputed keys. `ownersOfNew`
    /// restricts the existing-contains-new check to entries whose
    /// first window could match; nil means check every entry
    /// (short new key). Returns the index to replace, or nil with
    /// `isDuplicate` distinguishing dup from append.
    private static func mergeDecision(
        newKey: [UInt32],
        keys: [[UInt32]],
        ownersOfNew: Set<Int>?
    ) -> (replaceIndex: Int?, isDuplicate: Bool) {
        let newWindows = allWindowHashes(newKey)
        for (index, existingKey) in keys.enumerated() {
            if existingKey == newKey {
                return (nil, true)
            }
            if existingKey.count >= newKey.count,
               ownersOfNew?.contains(index) ?? true,
               containsScalars(existingKey, newKey) {
                return (nil, true)
            }
            if existingKey.count < newKey.count {
                let contained: Bool
                if let first = firstWindowHash(existingKey) {
                    contained = newWindows.contains(first)
                        && containsScalars(newKey, existingKey)
                } else {
                    contained = containsScalars(newKey, existingKey)
                }
                if contained {
                    return (index, false)
                }
            }
        }
        return (nil, false)
    }

    static func merging(_ entry: ScreenTextEntry,
                        into entries: [ScreenTextEntry])
        -> (entries: [ScreenTextEntry], changed: Bool) {
        let newKey = comparisonScalars(entry.text)
        guard !newKey.isEmpty else { return (entries, false) }
        let keys = entries.map { comparisonScalars($0.text) }
        var owners: Set<Int>? = nil
        if let probes = probeHashes(newKey) {
            let probeSet = Set(probes)
            owners = Set(keys.indices.filter {
                keys[$0].count >= newKey.count
                    && !indexedWindowHashes(keys[$0])
                        .isDisjoint(with: probeSet)
            })
        }
        let decision = mergeDecision(
            newKey: newKey, keys: keys, ownersOfNew: owners)
        if decision.isDuplicate {
            return (entries, false)
        }
        if let index = decision.replaceIndex {
            var out = entries
            out[index] = entry
            return (out, true)
        }
        return (entries + [entry], true)
    }

    static func deduped(_ entries: [ScreenTextEntry]) -> [ScreenTextEntry] {
        var kept: [ScreenTextEntry] = []
        var keys: [[UInt32]] = []
        // First-window hash -> kept indices that contain that
        // window somewhere (candidate owners for containment).
        var ownersByWindow: [UInt64: [Int]] = [:]
        for entry in entries {
            let newKey = comparisonScalars(entry.text)
            guard !newKey.isEmpty else { continue }
            var owners: Set<Int>? = nil
            if let probes = probeHashes(newKey) {
                owners = Set(probes.flatMap {
                    ownersByWindow[$0] ?? []
                })
            }
            let decision = mergeDecision(
                newKey: newKey, keys: keys, ownersOfNew: owners)
            if decision.isDuplicate {
                continue
            }
            if let index = decision.replaceIndex {
                kept[index] = entry
                keys[index] = newKey
                // Stale owner entries for the replaced slot are
                // harmless: candidates are verified against the
                // slot's current key. Index the new key's windows.
                for hash in indexedWindowHashes(newKey) {
                    ownersByWindow[hash, default: []].append(index)
                }
                continue
            }
            let index = kept.count
            kept.append(entry)
            keys.append(newKey)
            for hash in indexedWindowHashes(newKey) {
                ownersByWindow[hash, default: []].append(index)
            }
        }
        return kept
    }
}

// MARK: - Minutes source header + screen-text section
//
// The header and the trailing screen-text section are composed
// deterministically by the app, not by the LLM: the source must be
// exact even when the model paraphrases, and regeneration must
// replace the section instead of stacking copies. The HTML-comment
// marker delimits the managed section; `strippingManaged` removes
// both managed parts before a draft is fed back to the LLM.

enum MinutesSourceComposer {
    static let screenTextMarker = "<!-- resona:screen-text -->"
    /// Entries kept in the composed 画面文字 section. Carlton
    /// (2026-12-25): the 所见 timeline must show the full day —
    /// screen-text.json keeps 300, so the section does too
    /// (it used to cap at the 60-entry session window). LLM
    /// context stays bounded separately by contextBlock's
    /// character budget, so this cannot blow up prompts.
    static let maxSectionEntries = ScreenWatchDailyPolicy.maxEntriesPerDay

    static func headerLine(source: AttachedWindowContext,
                           isChinese: Bool) -> String? {
        let label = source.sourceLabel
        guard !label.isEmpty else { return nil }
        return isChinese ? "> 来源：\(label)" : "> Source: \(label)"
    }

    /// Apply/replace the managed header + screen-text section.
    /// Idempotent: applying twice yields the same document.
    static func applying(source: AttachedWindowContext?,
                         screenTexts: [ScreenTextEntry],
                         to markdown: String,
                         isChinese: Bool,
                         timeZone: TimeZone = .current) -> String {
        var body = strippingManaged(from: markdown)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let source, let header = headerLine(source: source,
                                               isChinese: isChinese) {
            body = body.isEmpty ? header : header + "\n\n" + body
        }
        let entries = OCRTextCleaner.capped(
            OCRTextCleaner.deduped(screenTexts)
                .filter { !$0.text.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty },
            max: maxSectionEntries)
        guard !entries.isEmpty else { return body }
        var section = [screenTextMarker,
                       isChinese ? "## 画面文字" : "## Screen Text", ""]
        for entry in entries {
            let stamp = timestamp(entry.capturedAt, timeZone: timeZone)
            let label = entry.sourceLabel
            let attribution = label.isEmpty
                ? "> \(stamp)"
                : (isChinese ? "> 来源：\(label) · \(stamp)"
                             : "> Source: \(label) · \(stamp)")
            section.append(attribution)
            section.append("")
            section.append(entry.text)
            section.append("")
        }
        let sectionText = section.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? sectionText : body + "\n\n" + sectionText
    }

    /// Remove the managed header line and screen-text section,
    /// leaving the LLM-authored body.
    static func strippingManaged(from markdown: String) -> String {
        var text = markdown
        if let markerRange = text.range(of: screenTextMarker) {
            text = String(text[..<markerRange.lowerBound])
        }
        var lines = text.components(separatedBy: "\n")
        // Managed header is the first non-empty line when present.
        if let first = lines.firstIndex(where: {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }) {
            let line = lines[first].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("> 来源：") || line.hasPrefix("> Source:") {
                lines.remove(at: first)
            }
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prompt context block for minutes/insight/QA. Empty when
    /// there is nothing bound — prompts stay byte-identical to the
    /// pre-perception shape in that case.
    static func contextBlock(source: AttachedWindowContext?,
                             screenTexts: [ScreenTextEntry],
                             isChinese: Bool) -> String {
        var parts: [String] = []
        if let source, !source.sourceLabel.isEmpty {
            parts.append(isChinese
                ? "来源窗口：\(source.sourceLabel)"
                : "Source window: \(source.sourceLabel)")
        }
        // Latest entries within a character budget: continuous
        // watching can accrue many frames; prompts stay bounded
        // and the freshest screen state wins.
        var entries: [ScreenTextEntry] = []
        var budget = 12000
        for entry in OCRTextCleaner.deduped(screenTexts)
            .filter({ !$0.text.isEmpty }).reversed() {
            if entry.text.count > budget, !entries.isEmpty { break }
            budget -= entry.text.count
            entries.insert(entry, at: 0)
            if budget <= 0 { break }
        }
        if !entries.isEmpty {
            let heading = isChinese
                ? "画面文字（吸附期间持续本地 OCR，可能有识别误差；与逐字稿一起理解）："
                : "Screen text (continuous local OCR while attached; may contain recognition errors; read together with the transcript):"
            let body = entries.map { entry -> String in
                let stamp = timestamp(entry.capturedAt,
                                      timeZone: .current)
                return entry.sourceLabel.isEmpty
                    ? "[\(stamp)]\n\(entry.text)"
                    : "[\(entry.sourceLabel) · \(stamp)]\n\(entry.text)"
            }.joined(separator: "\n---\n")
            parts.append(heading + "\n" + body)
        }
        return parts.joined(separator: "\n\n")
    }

    static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Seen timeline (所见时间线 presentation)
//
// Carlton's field feedback (2026-12-25): switching to the 所见
// minutes page flashed an initialization state, then loaded.
// Root cause: the daily record is a stream of up to 300 OCR
// entries, but the page rendered it as one giant Markdown
// document — every view recreation re-parsed it off-main and
// showed a plain-text prefix until the parse landed, and the
// first frame paid for laying out thousands of blocks.
//
// The fix is presentation, not storage: minutes.md stays the
// on-disk format (no migration), but a document carrying the
// managed screen-text section is parsed once into a structured
// timeline — LLM summary on top, one card per OCR entry — and
// rendered lazily, so the first frame only ever builds the
// visible cards. Parsing is a single linear scan, cheap enough
// to run synchronously on a cache miss (measured on a synthetic
// 300-entry record), and MinutesTimelineCache makes every
// revisit (tab switch, session switch, window re-summon) a
// cache hit applied in the view's first frame: no placeholder,
// no prefix, no swap. Ordinary meeting minutes without the
// managed section parse to nil and keep the Markdown renderer.

struct SeenTimelineEntry: Identifiable, Equatable, Sendable {
    /// Chronological index in the stored document (stable
    /// across the newest-first display order).
    var id: Int
    /// "腾讯会议 · 周会"; empty when the entry had no label.
    var source: String
    /// "2026-12-25 09:41" exactly as composed.
    var timestamp: String
    var text: String
    /// Whitespace-collapsed head of the text for the card face;
    /// the full text stays one tap away (expand).
    var preview: String
    var hasMore: Bool

    var timeLabel: String { String(timestamp.suffix(5)) }
    var dateLabel: String { String(timestamp.prefix(10)) }
}

struct SeenTimeline: Equatable, Sendable {
    /// LLM-authored minutes body above the screen-text section
    /// (managed header stripped); empty for a pure 所见 record.
    var summaryMarkdown: String
    /// Chronological, as stored. Views display newest first.
    var entries: [SeenTimelineEntry]
    var distinctSources: Int
}

enum SeenTimelineParser {
    static let previewLimit = 280

    /// Parse a minutes document carrying the managed
    /// screen-text section. Nil when there is no such section
    /// or it holds no attributable entries (the caller falls
    /// back to the Markdown renderer — never a blank page).
    static func parse(_ markdown: String) -> SeenTimeline? {
        guard let marker = markdown.range(
            of: MinutesSourceComposer.screenTextMarker)
        else { return nil }
        let section = markdown[marker.upperBound...]
        // Lines scanned on UTF-8 bytes, zero-copy: a 300-entry
        // day is ~12k lines / ~900 KB, and grapheme-aware
        // splitting (or components(separatedBy:) bridging every
        // line to a fresh String) dominated the parse.
        var entries: [SeenTimelineEntry] = []
        entries.reserveCapacity(64)
        var current: (source: String, timestamp: String)?
        var bodyStart: String.Index?
        var previousBlank = true

        func flush(upTo end: String.Index) {
            guard let current, let bodyStart else { return }
            var raw = section[bodyStart..<end]
            while let first = raw.first, first.isWhitespace {
                raw = raw.dropFirst()
            }
            while let last = raw.last, last.isWhitespace {
                raw = raw.dropLast()
            }
            guard !raw.isEmpty else { return }
            let text = String(raw)
            let (preview, previewCount) =
                collapsedPreview(of: text)
            entries.append(SeenTimelineEntry(
                id: entries.count,
                source: current.source,
                timestamp: current.timestamp,
                text: text,
                preview: preview,
                hasMore: previewCount >= previewLimit
                    || text.utf8.count
                        > preview.utf8.count + 40))
        }

        var lineStart = section.startIndex
        while lineStart < section.endIndex {
            let lineEnd = section.utf8[lineStart...]
                .firstIndex(of: 0x0A) ?? section.endIndex
            let line = section[lineStart..<lineEnd]
            lineStart = lineEnd < section.endIndex
                ? section.index(after: lineEnd) : section.endIndex
            // No per-line trimming allocation: attribution and
            // heading lines have the composer's exact shape,
            // and blankness stops at the first visible byte.
            if current == nil, entries.isEmpty,
               line == "## 画面文字" || line == "## Screen Text" {
                previousBlank = true
                continue
            }
            // An attribution line only opens an entry after a
            // blank line (the composer's shape), so OCR text
            // quoting a similar line mid-entry cannot split it.
            if previousBlank, line.hasPrefix("> "),
               let attribution = parseAttribution(line) {
                flush(upTo: line.startIndex)
                current = attribution
                bodyStart = line.endIndex
                previousBlank = false
                continue
            }
            previousBlank = line.utf8.allSatisfy {
                $0 == 0x20 || $0 == 0x09 || $0 == 0x0D
            }
        }
        flush(upTo: section.endIndex)
        guard !entries.isEmpty else { return nil }
        return SeenTimeline(
            summaryMarkdown: summary(
                before: markdown[..<marker.lowerBound]),
            entries: entries,
            distinctSources: Set(entries.map(\.source)
                .filter { !$0.isEmpty }).count)
    }

    /// Whitespace-collapsed head of the entry text, built
    /// character by character with an early stop at the limit
    /// (splitting + joining the first 1,200 chars per entry
    /// cost more than the rest of the parse combined).
    private static func collapsedPreview(
        of text: String) -> (String, Int) {
        var preview = ""
        preview.reserveCapacity(previewLimit)
        var count = 0
        var pendingSpace = false
        for char in text {
            if char.isWhitespace {
                pendingSpace = count > 0
                continue
            }
            if pendingSpace {
                preview.append(" ")
                count += 1
                pendingSpace = false
            }
            preview.append(char)
            count += 1
            if count >= previewLimit { break }
        }
        return (preview, count)
    }

    /// LLM body above the marker with the managed source
    /// header removed — the prefix only, never a second scan
    /// of the whole document.
    private static func summary(before prefix: Substring) -> String {
        var lines = prefix.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: {
            !$0.allSatisfy { $0.isWhitespace }
        }) {
            let line = lines[first]
                .trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("> 来源：")
                || line.hasPrefix("> Source:") {
                lines.remove(at: first)
            }
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "> 来源：腾讯会议 · 周会 · 2026-12-25 09:41",
    /// "> Source: Zoom · 2026-12-25 09:41", or "> 2026-12-25 09:41".
    private static func parseAttribution(
        _ line: Substring
    ) -> (source: String, timestamp: String)? {
        guard line.hasPrefix("> ") else { return nil }
        let rest = String(line.dropFirst(2))
        guard rest.count >= 16 else { return nil }
        let stamp = String(rest.suffix(16))
        guard isTimestamp(stamp) else { return nil }
        var source = String(rest.dropLast(16))
        if source.hasSuffix(" · ") { source = String(source.dropLast(3)) }
        else if !source.isEmpty { return nil }
        if source.hasPrefix("来源：") { source = String(source.dropFirst(3)) }
        if source.hasPrefix("Source: ") { source = String(source.dropFirst(8)) }
        return (source.trimmingCharacters(in: .whitespaces), stamp)
    }

    /// "yyyy-MM-dd HH:mm" shape check (digits + separators).
    private static func isTimestamp(_ s: String) -> Bool {
        let chars = Array(s)
        guard chars.count == 16 else { return false }
        for (index, char) in chars.enumerated() {
            switch index {
            case 4, 7: guard char == "-" else { return false }
            case 10: guard char == " " else { return false }
            case 13: guard char == ":" else { return false }
            default: guard char.isNumber else { return false }
            }
        }
        return true
    }
}

/// Last-few parsed timelines keyed by the exact document, so
/// recreating the minutes view (tab switch, window re-summon,
/// switching back to a viewed record) renders the timeline in
/// its first frame instead of re-parsing behind a placeholder.
/// Negative results are cached too: an ordinary meeting's
/// minutes must not re-scan for the marker on every revisit.
/// Thread-safe; the library prewarms it off-main while loading
/// a large record, before the minutes are published.
final class MinutesTimelineCache: @unchecked Sendable {
    static let shared = MinutesTimelineCache()
    private let lock = NSLock()
    private var entries: [(markdown: String, timeline: SeenTimeline?)] = []
    private let capacity = 6

    /// Byte-exact document identity. String == on a ~900 KB
    /// Chinese document walks grapheme clusters (~4.6 ms
    /// measured); UTF-8 byte comparison is a memcmp.
    private static func sameDocument(
        _ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count
            && a.utf8.elementsEqual(b.utf8)
    }

    func timeline(for markdown: String) -> SeenTimeline? {
        lock.lock()
        if let hit = entries.firstIndex(where: {
            Self.sameDocument($0.markdown, markdown)
        }) {
            let found = entries.remove(at: hit)
            entries.append(found)
            lock.unlock()
            return found.timeline
        }
        lock.unlock()
        let parsed = SeenTimelineParser.parse(markdown)
        lock.lock()
        entries.removeAll {
            Self.sameDocument($0.markdown, markdown)
        }
        entries.append((markdown, parsed))
        while entries.count > capacity { entries.removeFirst() }
        lock.unlock()
        return parsed
    }
}

// MARK: - Continuous watching (sustained perception)
//
// Carlton's product upgrade: attaching is not "look once" any
// more. While attached (and not paused, and Screen Recording
// granted), the attached window is OCR'd locally on a throttled
// cadence; only material changes become screen-text entries, so
// a static slide costs one entry and a changing chat/document
// accrues timestamped context for minutes/Scout/Copilot. The
// image is still never persisted or uploaded; only cleaned OCR
// text is kept, and whether that text may join LLM context is
// a separate user setting (see AppSettings.screenTextToLLM).
// Generic attached-window OCR only — no per-app (e.g. WeChat)
// scraping, no Accessibility content reads, no hands.

enum ContinuousWatchPolicy {
    /// Seconds between OCR captures while attached. OCR is local
    /// Vision on a capped frame; 10s keeps CPU negligible while
    /// still tracking slides/chat closely enough for minutes.
    static let interval: Double = 10
    /// Faster cadence when the target window exposes its Accessibility
    /// text tree directly (< 10ms read, zero GPU/Vision cost).
    static let axInterval: Double = 3
    /// First capture happens this soon after attach/resume so
    /// the summary chip is useful immediately.
    static let initialDelay: Double = 1.5
    /// Consecutive capture failures before degrading to
    /// listen-only with a notice (permission loss stops at once).
    static let maxConsecutiveFailures = 3
    /// Session screen-text entries kept (latest wins).
    static let maxSessionEntries = 60

    /// Whether the watching loop may be started at all. The
    /// store must consult this *before* creating the task and
    /// must never re-enter the start path from a permission
    /// refresh: refreshPermissions() once called the starter,
    /// which refreshed permissions again, recursing until the
    /// main-thread stack overflowed on attach (SIGSEGV,
    /// 2026-12-24). Authorization is checked separately after
    /// a leaf permission read, so it is not an input here.
    static func shouldStart(attached: Bool, enabled: Bool,
                            alreadyRunning: Bool) -> Bool {
        attached && enabled && !alreadyRunning
    }

    static func shouldCapture(now: Date, lastCaptureAt: Date?,
                              attached: Bool, paused: Bool,
                              enabled: Bool,
                              authorized: Bool,
                              offSpace: Bool = false,
                              minInterval: Double = interval) -> Bool {
        // Suspended on another Space: never capture a window
        // the user is not looking at; resume on switch-back.
        guard attached, enabled, authorized, !paused, !offSpace
        else { return false }
        guard let lastCaptureAt else { return true }
        return now.timeIntervalSince(lastCaptureAt) >= minInterval
    }

    /// Material change between two cleaned OCR texts: enough
    /// new lines (by comparison key) that this is a new slide /
    /// new messages, not a clock tick or cursor blink. A first
    /// frame is always material; an empty frame never is.
    static func isMaterialChange(previous: String, next: String) -> Bool {
        let nextLines = lineKeys(next)
        guard !nextLines.isEmpty else { return false }
        let previousLines = lineKeys(previous)
        guard !previousLines.isEmpty else { return true }
        if previousLines == nextLines { return false }
        let added = nextLines.subtracting(previousLines)
        let removed = previousLines.subtracting(nextLines)
        let churn = Double(added.count + removed.count)
            / Double(max(previousLines.count, nextLines.count))
        // One genuinely new line in a small frame counts; in a
        // dense frame require proportional churn so timestamps
        // and read-receipts do not mint entries.
        if nextLines.count <= 6, !added.isEmpty { return true }
        return churn >= 0.22
    }

    private static func lineKeys(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").map {
            OCRTextCleaner.comparisonKey(String($0))
        }.filter { !$0.isEmpty })
    }

    /// One-line "what I currently see" for the pet menu.
    static func summary(of text: String, maxCharacters: Int = 84) -> String {
        let lines = text.split(separator: "\n")
            .map { WindowMatching.cleaned(String($0)) }
            .filter { !$0.isEmpty }
        var out = ""
        for line in lines {
            let candidate = out.isEmpty ? line : out + " · " + line
            if candidate.count > maxCharacters {
                if out.isEmpty {
                    out = String(line.prefix(maxCharacters))
                }
                break
            }
            out = candidate
        }
        return out
    }
}

/// Static-page OCR economy (Carlton 2026-12-25: a static
/// page was re-OCR'd and re-stored every 10 s). Three pure
/// gates, in order, before Vision ever runs:
///
/// 1. Frame differencing: a tiny grayscale thumbnail of the
///    captured frame is compared with the last OCR'd frame;
///    an unchanged frame skips OCR entirely.
/// 2. Static heartbeat: while frames stay unchanged, the
///    confirming re-OCR interval backs off 10→20→40→60 s
///    (cap), so a static page costs ~1 OCR/min steady-state
///    instead of 6/min; any change resets to the base rate.
/// 3. Text similarity: a heartbeat OCR whose text is ≥92%
///    line-identical to the last is the same content — only
///    its timestamp refreshes, no new entry is stored.
enum FrameDiffPolicy {
    /// Thumbnail geometry for the signature (48×27 gray).
    static let thumbWidth = 48
    static let thumbHeight = 27
    /// Mean absolute gray difference (0–255) below which two
    /// frames are "the same page". Cursor blink / clock
    /// seconds move a handful of thumbnail cells by a lot;
    /// a new chat line moves a whole row. The changed-cell
    /// fraction below separates those.
    static let meanDiffThreshold: Double = 2.0
    static let changedCellThreshold: Int = 24
    static let changedFractionThreshold: Double = 0.02

    /// Whether `next` differs materially from `previous`.
    /// Mismatched/empty signatures always count as changed
    /// (never suppress OCR on missing evidence).
    static func isChanged(previous: [UInt8], next: [UInt8]) -> Bool {
        guard !previous.isEmpty, previous.count == next.count
        else { return true }
        var totalDiff = 0
        var changedCells = 0
        for i in previous.indices {
            let d = abs(Int(previous[i]) - Int(next[i]))
            totalDiff += d
            if d >= changedCellThreshold { changedCells += 1 }
        }
        let mean = Double(totalDiff) / Double(previous.count)
        let fraction = Double(changedCells)
            / Double(previous.count)
        return mean >= meanDiffThreshold
            || fraction >= changedFractionThreshold
    }
}

/// Backoff state for confirming OCRs of an unchanged frame.
struct StaticHeartbeat: Equatable {
    /// Confirming-OCR intervals while static, seconds.
    static let ladder: [Double] = [10, 20, 40, 60]
    private(set) var rung = 0
    private(set) var lastOCRAt: Date?

    var currentInterval: Double {
        Self.ladder[min(rung, Self.ladder.count - 1)]
    }

    /// A frame was OCR'd (first frame, change, or heartbeat).
    mutating func noteOCR(at now: Date) {
        lastOCRAt = now
    }

    /// Frame unchanged since the last OCR: true when the
    /// heartbeat confirming OCR is due. Each due heartbeat
    /// climbs one rung (capped); call noteOCR when it runs.
    mutating func heartbeatDue(now: Date) -> Bool {
        guard let lastOCRAt else { return true }
        guard now.timeIntervalSince(lastOCRAt)
            >= currentInterval else { return false }
        rung = min(rung + 1, Self.ladder.count - 1)
        return true
    }

    /// Real change: back to the base cadence.
    mutating func noteChange() {
        rung = 0
    }

    mutating func reset() {
        rung = 0
        lastOCRAt = nil
    }
}

enum OCRSimilarity {
    static let nearDuplicateThreshold: Double = 0.92

    /// Line-key Jaccard similarity of two cleaned OCR texts.
    static func similarity(previous: String, next: String)
        -> Double {
        let a = lineKeys(previous)
        let b = lineKeys(next)
        if a.isEmpty && b.isEmpty { return 1 }
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count)
            / Double(a.union(b).count)
    }

    static func isNearDuplicate(previous: String, next: String)
        -> Bool {
        !previous.isEmpty
            && similarity(previous: previous, next: next)
                >= nearDuplicateThreshold
    }

    private static func lineKeys(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").map {
            OCRTextCleaner.comparisonKey(String($0))
        }.filter { !$0.isEmpty })
    }
}

/// Generation gate for the continuous-watching loop: every
/// start mints a generation, every stop invalidates it. A loop
/// that ends (cancelled, detached, failed) may clear the
/// store's task handle only while its generation is still
/// current — otherwise a slow-exiting old loop would nil out
/// the handle of a newer loop, orphaning it (duplicate OCR
/// loops, stop no longer stopping anything).
struct ContinuousWatchGate: Equatable {
    private(set) var generation = 0

    mutating func begin() -> Int {
        generation += 1
        return generation
    }

    mutating func invalidate() {
        generation += 1
    }

    func isCurrent(_ candidate: Int) -> Bool {
        candidate == generation
    }
}

extension OCRTextCleaner {
    /// Keep only the latest `max` entries (continuous watching
    /// over a long session must not grow without bound).
    static func capped(_ entries: [ScreenTextEntry],
                       max: Int = ContinuousWatchPolicy.maxSessionEntries)
        -> [ScreenTextEntry] {
        entries.count <= max ? entries : Array(entries.suffix(max))
    }
}

// MARK: - Screen-watch status + daily record (所见记录)
//
// Carlton's follow-up: the menu said "正在看，画面文字马上就来…"
// forever, and screen text collected while *not* recording had
// no visible home. Two fixes, both pure logic here:
//
// 1. Status is explicit: waiting-for-first-frame (with since
//    when), seen (summary + when it last updated + how many
//    entries this attachment minted), no-text-yet (frames read,
//    nothing recognized, last attempt), paused, unauthorized,
//    failed. "马上就来" is only ever the first-frame state and
//    always carries its start time, so a stuck state is visible
//    as a stuck state instead of a promise.
//
// 2. Non-recording screen text lands in a daily 所见 record: a
//    Recording of kind .screenWatch in the library (one per
//    local day), screen-text.json + the deterministic 画面文字
//    minutes section, deletable like any recording, kept until
//    the user deletes it. It is local-only: nothing is sent to
//    an LLM from it unless the user explicitly generates
//    minutes/insight/QA on it *and* the screen-text-to-LLM
//    setting is on. Entries taken just before a recording still
//    also queue in memory and join that session, as before.

enum ScreenWatchStatus: Equatable {
    case notAttached
    case paused
    case unauthorized
    /// Attached + authorized, no frame read yet.
    case waitingFirstFrame(since: Date)
    /// Frames read but no text recognized yet.
    case noTextYet(framesRead: Int, lastAttemptAt: Date)
    /// Latest recognized summary and when it last changed/was
    /// confirmed; entries = material entries this attachment.
    case seen(summary: String, updatedAt: Date, entries: Int)
    /// Capture is failing (degraded to listen-only).
    case failed(lastAttemptAt: Date)

    static func decide(attached: Bool, paused: Bool,
                       authorized: Bool, continuousEnabled: Bool,
                       attachedAt: Date?,
                       summary: String?, summaryAt: Date?,
                       entriesThisAttach: Int,
                       framesRead: Int,
                       lastAttemptAt: Date?,
                       consecutiveFailures: Int) -> ScreenWatchStatus {
        guard attached else { return .notAttached }
        if paused { return .paused }
        if !authorized { return .unauthorized }
        if let summary, !summary.isEmpty, let summaryAt {
            return .seen(summary: summary, updatedAt: summaryAt,
                         entries: entriesThisAttach)
        }
        if consecutiveFailures
            >= ContinuousWatchPolicy.maxConsecutiveFailures,
           let lastAttemptAt {
            return .failed(lastAttemptAt: lastAttemptAt)
        }
        if framesRead > 0, let lastAttemptAt {
            return .noTextYet(framesRead: framesRead,
                              lastAttemptAt: lastAttemptAt)
        }
        // Continuous off: no frame is coming until the user asks
        // for one — still "waiting", anchored at attach time so
        // the menu can say since when, not "马上".
        _ = continuousEnabled
        return .waitingFirstFrame(since: attachedAt ?? Date())
    }
}

enum ScreenWatchDailyPolicy {
    /// Latest entries kept per day. At one material entry per
    /// ~10 s of continuous change this is hours of watching;
    /// older same-day entries roll off rather than growing the
    /// record without bound.
    static let maxEntriesPerDay = 300

    /// One daily record per local calendar day: reuse the
    /// screenWatch recording started on the entry's day.
    static func isSameDay(_ a: Date, _ b: Date,
                          calendar: Calendar) -> Bool {
        calendar.isDate(a, inSameDayAs: b)
    }

    static func cappedDaily(
        _ entries: [ScreenTextEntry]) -> [ScreenTextEntry] {
        entries.count <= maxEntriesPerDay
            ? entries
            : Array(entries.suffix(maxEntriesPerDay))
    }
}

// MARK: - Reply sprout (拟回复发芽)
//
// Carlton's ask: attached to a chat window (WeChat or any
// other), the pet watches the conversation and, when a new
// message from the other side looks unanswered, sprouts in
// the background and bubbles "要我帮你拟回复吗？可以这样回：…".
// Hard boundary, unchanged from his earlier rejection of
// computer-use / replying on his behalf: the suggestion is
// copy-only. It is never typed into the input box and never
// sent — the send key stays with the user.
//
// Trigger discipline (this policy, pure + tested):
// - The first material frame after attach is a baseline, never
//   a trigger: attaching to an old conversation must not
//   immediately draft a reply to history.
// - A later material change arms a pending candidate; it only
//   fires after the content has been stable for
//   `stabilityDelay` (debounce: a newer material change
//   supersedes and re-arms, so the user typing / replying /
//   the other side still sending all cancel the stale draft).
//   A hard cap (`maxStabilityWait`) stops a busy chat from
//   deferring forever.
// - Cooldown between bubbles, and a longer snooze after the
//   user dismisses one: default-on but restrained.
// - Whether the change is even a chat awaiting a reply is the
//   LLM's judgement at generation time (needed=false = silent);
//   this policy only decides *when* asking is allowed.
// Gates (reply-sprout toggle, screen-text-to-LLM master gate,
// LLM configured) are checked by the store before any text
// leaves the machine; recording/quiet mode suppress the
// bubble but still record the sprout.

struct ReplySuggestion: Identifiable, Equatable {
    var id: UUID = UUID()
    var sourceLabel: String
    /// The one recommended reply (copy target).
    var reply: String
    /// Up to two alternatives, different tone/length.
    var alternatives: [String] = []
    var createdAt: Date = Date()
}

enum ReplySproutPolicy {
    /// Content must be unchanged this long before generating.
    /// Snappy 4.5 s pause for live chat: if the user replies meanwhile,
    /// that frame supersedes the candidate.
    static let stabilityDelay: Double = 4.5
    /// Debounce cap: fire at most this long after first arm.
    static let maxStabilityWait: Double = 32
    /// Minimum seconds between two bubbles.
    static let cooldown: Double = 35
    /// After a needed=false verdict or a failed request, do
    /// not ask again this long: a non-chat window that keeps
    /// changing must not re-send its text every OCR cycle.
    static let negativeCooldown: Double = 55
    /// A suggestion bubbles at most this long; after that it
    /// is stale (recording/quiet suppression must not turn
    /// into a delayed bubble minutes later).
    static let bubbleLifetime: Double = 180
    /// After the user dismisses a bubble, stay quiet this long.
    static let dismissSnooze: Double = 600
    /// OCR text handed to the LLM is capped (latest lines win
    /// upstream; this is the hard bound).
    static let maxContextCharacters = 4000

    enum Decision: Equatable {
        /// First frame after attach: remember, never trigger.
        case baseline
        /// Arm/re-arm the stability timer; fire after `delay`.
        case arm(delay: Double)
        /// Cooldown/snooze: keep the candidate, re-check then.
        case suppressed(until: Date)
    }

    /// Decide on one material screen-text change.
    /// `hasBaseline` false = first frame of this attachment.
    /// `pendingSince` = when the current candidate first armed
    /// (nil = no candidate pending).
    static func decide(hasBaseline: Bool,
                       now: Date,
                       pendingSince: Date?,
                       suppressedUntil: Date?) -> Decision {
        guard hasBaseline else { return .baseline }
        if let suppressedUntil, now < suppressedUntil {
            return .suppressed(until: suppressedUntil)
        }
        if let pendingSince {
            let waited = now.timeIntervalSince(pendingSince)
            if waited >= maxStabilityWait - stabilityDelay {
                // Busy chat kept changing: fire on the cap
                // instead of deferring forever.
                return .arm(delay: max(0, maxStabilityWait - waited))
            }
        }
        return .arm(delay: stabilityDelay)
    }

    /// Whether a fired timer may still generate (suppression
    /// may have started while it slept).
    static func mayGenerate(now: Date,
                            suppressedUntil: Date?) -> Bool {
        guard let suppressedUntil else { return true }
        return now >= suppressedUntil
    }

    /// Latest-lines context for the LLM, bounded. Chat replies
    /// hinge on the tail of the conversation, not its head.
    static func contextText(from screenText: String) -> String {
        let trimmed = screenText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard trimmed.count > maxContextCharacters else {
            return trimmed
        }
        return String(trimmed.suffix(maxContextCharacters))
    }
}

/// Parse the LLM's reply-draft verdict. Strict: anything that
/// is not an explicit needed=true with a non-empty reply is
/// "do not disturb" (nil). Alternatives are deduped against
/// the recommendation and capped at two.
enum ReplySuggestionParser {
    static func parse(_ raw: String, sourceLabel: String,
                      now: Date = Date()) -> ReplySuggestion? {
        var text = raw.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if let s = text.firstIndex(of: "{"),
           let e = text.lastIndex(of: "}"), s < e {
            text = String(text[s...e])
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              (obj["needed"] as? Bool) == true,
              let reply = (obj["reply"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !reply.isEmpty, reply.count <= 300
        else { return nil }
        var alternatives: [String] = []
        if let rawAlts = obj["alternatives"] as? [Any] {
            for rawAlt in rawAlts {
                guard let alt = (rawAlt as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !alt.isEmpty, alt.count <= 200, alt != reply,
                      !alternatives.contains(alt)
                else { continue }
                alternatives.append(alt)
                if alternatives.count >= 2 { break }
            }
        }
        return ReplySuggestion(
            sourceLabel: sourceLabel, reply: reply,
            alternatives: alternatives, createdAt: now)
    }
}

// MARK: - Hybrid AX + OCR Perception & Draft-Only Fill Policy

enum CaptureSource: Equatable {
    case none
    case ax
    case ocr
}

/// Tracks real typing activity in an attached app's focused compose box.
/// Static pre-existing drafts or placeholder labels never lock out Reply Sprout;
/// only live edits suppress replies for `graceSeconds`.
struct TypingActivityTracker: Equatable {
    private(set) var lastObservedText: String?
    private(set) var lastChangedAt: Date?
    let graceSeconds: Double

    init(graceSeconds: Double = 4.0) {
        self.graceSeconds = graceSeconds
    }

    mutating func reset() {
        lastObservedText = nil
        lastChangedAt = nil
    }

    mutating func update(focusedText: String?, now: Date) -> Bool {
        let normalized = focusedText?.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { lastObservedText = normalized }

        guard let clean = normalized else {
            return false
        }

        if let prev = lastObservedText {
            if clean != prev {
                if clean.isEmpty {
                    // Input cleared (e.g. message sent) -> allow Reply Sprout immediately.
                    lastChangedAt = nil
                    return false
                }
                lastChangedAt = now
                return true
            }
        }

        if let lastChangedAt,
           !clean.isEmpty,
           now.timeIntervalSince(lastChangedAt) < graceSeconds {
            return true
        }
        return false
    }
}

enum HybridPerceptionPolicy {
    /// Decide whether text extracted from macOS Accessibility tree is rich
    /// enough to bypass Vision OCR for the current frame. Empty shells or
    /// strings matching only the window title fall back to OCR.
    static func isSubstantialAXText(_ lines: [String], windowTitle: String?) -> Bool {
        let cleaned = OCRTextCleaner.clean(lines: lines)
        guard !cleaned.isEmpty else { return false }
        let titleKey = OCRTextCleaner.comparisonKey(windowTitle ?? "")
        if !titleKey.isEmpty,
           OCRTextCleaner.comparisonKey(cleaned) == titleKey {
            return false
        }
        let lineCount = cleaned.split(separator: "\n").count
        let compactCount = cleaned.filter { !$0.isWhitespace && !$0.isNewline }.count
        return lineCount >= 3 || compactCount >= 16
    }
}

enum DraftFillOutcome: Equatable {
    case filledAXValue
    case filledPasteboard
    case needsAccessibilityPermission
    case windowNotFound
    case inputNotFound

    var succeeded: Bool {
        self == .filledAXValue || self == .filledPasteboard
    }
}
