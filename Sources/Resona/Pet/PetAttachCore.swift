// PetAttachCore.swift — attach stacking/follow, hover, border runner, screen-capture prompt.
// Split from PresentationCore.swift by responsibility (pure move);
// Foundation-only so Tests/CoreTests can cover it without AppKit.

import Foundation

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
    /// Attached when target window is active/unoccluded: 1 step above
    /// `.normal` so clicks inside the target never raise it past the pet
    /// for a vblank frame inside WindowServer (zero click flash).
    case attachedFront
    /// Attached when another normal window covers the target: ordinary
    /// window level, stacked immediately above the target.
    case attachedNormal
    /// Aux chip/bubble that is not part of the attachment.
    case floating
}

enum AttachLevelPolicy {
    static func petLevel(attached: Bool,
                         dragging: Bool) -> AttachPanelLevel {
        attached && !dragging ? .attachedNormal : .freeTop
    }

    /// Promote attached panels 1 step above `.normal` while the attached
    /// app is frontmost and no non-Resona layer-0 window covers `target`.
    /// Whenever another window or app comes in front, drop back to
    /// `.attachedNormal` so covering windows paint naturally above pet/border.
    static func effectiveAttachedLevel(
        targetIsFrontmostApp: Bool,
        zOrderFrontToBack: [Int],
        target: Int,
        ownWindowIDs: Set<Int>
    ) -> AttachPanelLevel {
        guard targetIsFrontmostApp else { return .attachedNormal }
        let occluded = zOrderFrontToBack.contains {
            $0 != target && !ownWindowIDs.contains($0)
        }
        return occluded ? .attachedNormal : .attachedFront
    }

    /// Keep `.canJoinAllSpaces` disabled for single-screen attached panels so
    /// macOS hides them cleanly on Space swipe; enable `.canJoinAllSpaces` when
    /// dragging, cross-screen latching, or straddling a multi-display seam under
    /// Separate Spaces so WindowServer never clips or fights Space ownership at
    /// display boundaries (while `hideAttachedPanelsForOffSpace()` hides them explicitly).
    static func petJoinsAllSpaces(attached: Bool,
                                  dragging: Bool,
                                  crossScreenLatching: Bool = false,
                                  multiScreenSeparateSpaces: Bool = false,
                                  straddlesDisplaySeam: Bool = false) -> Bool {
        if dragging || crossScreenLatching {
            return true
        }
        if multiScreenSeparateSpaces && straddlesDisplaySeam {
            return true
        }
        if attached {
            return false
        }
        return true
    }

    static func frameStraddlesScreenSeam(
        _ rect: PetRect,
        screens: [PetRect],
        margin: Double = 2
    ) -> Bool {
        guard screens.count > 1,
              rect.size.width > 0, rect.size.height > 0
        else { return false }
        let expanded = PetRect(
            origin: PetPoint(x: rect.origin.x - margin, y: rect.origin.y - margin),
            size: PetSize(width: rect.size.width + margin * 2,
                          height: rect.size.height + margin * 2)
        )
        var hitCount = 0
        for screen in screens {
            let inter = expanded.intersection(screen)
            if inter.size.width > 0.5 && inter.size.height > 0.5 {
                hitCount += 1
                if hitCount >= 2 { return true }
            }
        }
        return false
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

// MARK: - Window MakeRoom planner (Tako MakeRoom.swift)
//
// When the user opens the Ask-Pet drawer while attached to a target window
// (WeChat, Lark, Slack, Chrome, etc.), MakeRoom slides and/or narrows the
// target window left just enough to reveal the right-side chat drawer cleanly
// without covering it — and persists the original bounds so close / detach /
// crash recovery restores the user's window back where it was.

struct MovedWindowRecord: Codable, Equatable {
    let pid: Int32
    let appName: String
    let homeX: Double
    let homeY: Double
    let homeWidth: Double
    let homeHeight: Double
    let putX: Double
    let putY: Double
    let putWidth: Double
    let putHeight: Double
    let movedAt: Date
}

enum PetMakeRoomPlanner {
    static let minimumSharedTargetWidth: Double = 420
    static let defaultPreferredChatWidth: Double = 420
    static let defaultMinChatWidth: Double = 280
    static let defaultGap: Double = 0

    /// Compute desired AX target window frame (horizontal slide / narrow in CG coordinates
    /// matching AppKit horizontal X/width identically). `changed` is false when the right side
    /// already fits the reserved drawer width cleanly.
    static func plan(
        targetFrame: PetRect,
        visibleScreen: PetRect,
        preferredChatWidth: Double = defaultPreferredChatWidth,
        minChatWidth: Double = defaultMinChatWidth,
        gap: Double = defaultGap
    ) -> (putFrame: PetRect, changed: Bool) {
        let maxShareableChat = max(minChatWidth, visibleScreen.size.width - minimumSharedTargetWidth - gap)
        let reservedRight = min(preferredChatWidth, maxShareableChat)
        let requiredRight = max(minChatWidth, reservedRight)
        let rightRoom = visibleScreen.maxX - targetFrame.maxX - gap
        guard rightRoom < requiredRight - 1 else {
            return (targetFrame, false)
        }
        let desiredTargetMaxX = visibleScreen.maxX - reservedRight - gap

        // Step 1: slide left as far as screen margin allows while keeping width.
        var newX = max(visibleScreen.minX, desiredTargetMaxX - targetFrame.size.width)
        var newWidth = targetFrame.size.width

        // Step 2: if window still extends past `desiredTargetMaxX`, narrow down to >= minimumSharedTargetWidth.
        if newX + newWidth > desiredTargetMaxX {
            let maxAllowedWidth = max(minimumSharedTargetWidth, desiredTargetMaxX - newX)
            newWidth = min(targetFrame.size.width, maxAllowedWidth)
            if newX + newWidth > desiredTargetMaxX {
                newX = max(visibleScreen.minX, desiredTargetMaxX - newWidth)
            }
        }

        let put = PetRect(
            origin: PetPoint(x: newX, y: targetFrame.origin.y),
            size: PetSize(width: newWidth, height: targetFrame.size.height)
        )
        let changed = abs(put.origin.x - targetFrame.origin.x) > 2
            || abs(put.size.width - targetFrame.size.width) > 2
        return (put, changed)
    }

    static func isStillWherePut(
        current: PetRect,
        record: MovedWindowRecord,
        tolerance: Double = 8
    ) -> Bool {
        abs(current.origin.x - record.putX) <= tolerance
            && abs(current.size.width - record.putWidth) <= tolerance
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

struct AttachFlushEdges: OptionSet, Equatable {
    let rawValue: Int
    static let left = AttachFlushEdges(rawValue: 1 << 0)
    static let right = AttachFlushEdges(rawValue: 1 << 1)
    static let top = AttachFlushEdges(rawValue: 1 << 2)
    static let bottom = AttachFlushEdges(rawValue: 1 << 3)
}

struct AttachBorderLayout: Equatable {
    var panelFrame: PetRect
    var windowRectInPanel: PetRect
    var inwardEdges: AttachFlushEdges
}

enum AttachBorderGeometry {
    static let outsetMargin: Double = 16
    static let flushThreshold: Double = 10

    static func layout(
        outlineRect: PetRect,
        screens: [PetRect],
        visibleScreens: [PetRect] = []
    ) -> AttachBorderLayout {
        guard !screens.isEmpty else {
            let panel = PetRect(
                origin: PetPoint(x: outlineRect.minX - outsetMargin,
                                 y: outlineRect.minY - outsetMargin),
                size: PetSize(width: outlineRect.size.width + outsetMargin * 2,
                              height: outlineRect.size.height + outsetMargin * 2))
            return AttachBorderLayout(
                panelFrame: panel,
                windowRectInPanel: PetRect(
                    origin: PetPoint(x: outsetMargin, y: outsetMargin),
                    size: outlineRect.size),
                inwardEdges: [])
        }
        let pairs: [(screen: PetRect, visible: PetRect)] = screens.enumerated().map { idx, s in
            let v = idx < visibleScreens.count ? visibleScreens[idx] : s
            return (s, v)
        }
        let overlapping = pairs.filter { pair in
            let inter = outlineRect.intersection(pair.screen)
            return inter.size.width > 24 && inter.size.height > 24
        }
        let activePairs: [(screen: PetRect, visible: PetRect)]
        if !overlapping.isEmpty {
            activePairs = overlapping
        } else if let best = PresentationGeometry.bestScreen(
            for: outlineRect, in: screens),
            let match = pairs.first(where: { $0.screen == best }) {
            activePairs = [match]
        } else {
            activePairs = [pairs[0]]
        }

        func hostPair(forPoint p: PetPoint) -> (screen: PetRect, visible: PetRect) {
            if let hit = activePairs.first(where: { $0.screen.contains(p) }) {
                return hit
            }
            return activePairs.min { a, b in
                let da = hypot(p.x - a.screen.midX, p.y - a.screen.midY)
                let db = hypot(p.x - b.screen.midX, p.y - b.screen.midY)
                return da < db
            } ?? activePairs[0]
        }

        let leftRoom = outlineRect.minX
            - hostPair(forPoint: PetPoint(
                x: min(outlineRect.minX + 1, outlineRect.midX),
                y: outlineRect.midY)).visible.minX
        let rightRoom = hostPair(forPoint: PetPoint(
                x: max(outlineRect.maxX - 1, outlineRect.midX),
                y: outlineRect.midY)).visible.maxX
            - outlineRect.maxX
        let bottomRoom = outlineRect.minY
            - hostPair(forPoint: PetPoint(
                x: outlineRect.midX,
                y: min(outlineRect.minY + 1, outlineRect.midY))).visible.minY
        let topRoom = hostPair(forPoint: PetPoint(
                x: outlineRect.midX,
                y: max(outlineRect.maxY - 1, outlineRect.midY))).visible.maxY
            - outlineRect.maxY

        var inward: AttachFlushEdges = []
        func sideOutset(_ room: Double, _ edge: AttachFlushEdges) -> Double {
            if room < flushThreshold {
                inward.insert(edge)
            }
            if room < outsetMargin {
                return max(0, min(outsetMargin, floor(room)))
            }
            return outsetMargin
        }
        let leftOut = sideOutset(leftRoom, .left)
        let rightOut = sideOutset(rightRoom, .right)
        let bottomOut = sideOutset(bottomRoom, .bottom)
        let topOut = sideOutset(topRoom, .top)

        let panel = PetRect(
            origin: PetPoint(x: outlineRect.minX - leftOut,
                             y: outlineRect.minY - bottomOut),
            size: PetSize(width: outlineRect.size.width + leftOut + rightOut,
                          height: outlineRect.size.height + bottomOut + topOut))
        let localRect = PetRect(
            origin: PetPoint(x: leftOut, y: bottomOut),
            size: outlineRect.size)
        return AttachBorderLayout(
            panelFrame: panel,
            windowRectInPanel: localRect,
            inwardEdges: inward)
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
