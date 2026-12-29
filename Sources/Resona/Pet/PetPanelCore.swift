// PetPanelCore.swift — frame-rate, panel/aux/menu geometry and model, pet chat policy.
// Split from PresentationCore.swift by responsibility (pure move);
// Foundation-only so Tests/CoreTests can cover it without AppKit.

import Foundation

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
                      screens: [PetRect],
                      avoiding: PetRect? = nil) -> PetAuxPlacement {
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
            let avoidOverlap = avoiding.map { clamped.intersectionArea(with: $0) } ?? 0
            let score = overlap * 10 + avoidOverlap * 12 + displacement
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
    case watchVideo           // start/stop browser Video Watch & analysis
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
    case switchWindow         // submenu: snap/switch to any open window
    case recallPet            // detach & bring pet into view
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
    var isVideoWatching = false
    var isVideoAnalyzing = false
    var isBrowserTarget = false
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
            if flags.isBrowserTarget || flags.isVideoWatching || flags.isVideoAnalyzing {
                out.append(.item(.watchVideo,
                                 enabled: !flags.isVideoAnalyzing
                                     && (flags.isVideoWatching || (!flags.isActive && !flags.isFinalizing)),
                                 checked: flags.isVideoWatching))
            }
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
            out.append(.submenu(.switchWindow, []))
        } else {
            out.append(.item(.attachHint, enabled: false))
            out.append(.submenu(.switchWindow, []))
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
        out.append(.item(.recallPet))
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
    static let replyBubbleExpanded = PetSize(
        width: PetAuxGeometry.width, height: 290 + 16)
    /// Voice command bubble when speaking vs expanded Tako-style
    /// listening wave + multi-line live transcript card.
    static let voiceListening = PetSize(
        width: 280 + PetAuxGeometry.shadowMargin * 2,
        height: 146 + PetAuxGeometry.shadowMargin * 2)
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

struct PetChatStep: Identifiable, Equatable, Codable {
    enum Kind: String, Equatable, Codable {
        case observe
        case plan
        case action
        case tool
        case confirm
        case handoff
        case video
    }

    enum Status: String, Equatable, Codable {
        case running
        case done
        case failed
        case cancelled
    }

    var id: UUID = UUID()
    var kind: Kind
    var title: String
    var detail: String? = nil
    var status: Status = .running
    var startedAt: Date = Date()
    var finishedAt: Date? = nil
}

struct PetChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Equatable, Codable { case user, assistant, error }
    var id: UUID = UUID()
    var role: Role
    var text: String
    var steps: [PetChatStep] = []
    var durationMs: Int? = nil
    var createdAt: Date = Date()

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        steps: [PetChatStep] = [],
        durationMs: Int? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.steps = steps
        self.durationMs = durationMs
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        steps = try c.decodeIfPresent([PetChatStep].self, forKey: .steps) ?? []
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

// MARK: - Tako-parity desktop & attached side chat geometry (PanelPlace / Windows.placeSide)

enum PetDesktopChatPlacement {
    static let defaultSize = PetSize(width: 480, height: 560)
    static let minSize = PetSize(width: 300, height: 340)
    static let maxSize = PetSize(width: 720, height: 920)
    static let attachedMinWidth: Double = 280
    static let attachedPreferredWidth: Double = 420
    static let attachedGap: Double = 0
    static let headerBarHeight: Double = 52
    static let headerLeadingReserve: Double = 58
    static let seatScale: Double = 0.46
    static let seatOffsetFromLeft: Double = 29
    static let seatOffsetFromTop: Double = 26
    /// Center of the scaled (0.46x) visual octopus body inside the 240x168 panel.
    static let panelCenterOffset = PetPoint(x: 120, y: 81)
    static let screenMargin: Double = 16
    static let verticalMargin: Double = 24

    /// Pet panel origin that seats the octopus inside the top-left corner of the chat
    /// panel's header bar (`(minX + 29, maxY - 26)`, Tako `PanelPlace.seat` / `GooPhysics`).
    static func seatOrigin(forChatFrame frame: PetRect) -> PetPoint {
        PetPoint(
            x: frame.minX + seatOffsetFromLeft - panelCenterOffset.x,
            y: frame.maxY - seatOffsetFromTop - panelCenterOffset.y
        )
    }

    /// Remembered desktop chat frame (AppKit y-up), else placed so the top-left seat
    /// lands right under the octopus's current position (`Tako PanelPlace.desktop`),
    /// always whole on the visible screen.
    static func desktopFrame(
        nearPetPanelOrigin petOrigin: PetPoint,
        size: PetSize = defaultSize,
        rememberedOrigin: PetPoint? = nil,
        screens: [PetRect]
    ) -> PetRect {
        let petCenterX = petOrigin.x + panelCenterOffset.x
        let petCenterY = petOrigin.y + panelCenterOffset.y
        let desiredOrigin = rememberedOrigin ?? PetPoint(
            x: petCenterX - seatOffsetFromLeft,
            y: petCenterY + seatOffsetFromTop - size.height
        )
        let raw = PetRect(origin: desiredOrigin, size: size)
        guard let screen = PresentationGeometry.bestScreen(for: raw, in: screens) else {
            return raw
        }
        let maxW = max(minSize.width, screen.size.width - screenMargin * 2)
        let maxH = max(minSize.height, screen.size.height - verticalMargin * 2)
        let clampedSize = PetSize(
            width: min(max(size.width, minSize.width), maxW),
            height: min(max(size.height, minSize.height), maxH)
        )
        let x = min(max(desiredOrigin.x, screen.minX + screenMargin),
                    max(screen.minX + screenMargin, screen.maxX - screenMargin - clampedSize.width))
        let y = min(max(desiredOrigin.y, screen.minY + verticalMargin),
                    max(screen.minY + verticalMargin, screen.maxY - verticalMargin - clampedSize.height))
        return PetRect(origin: PetPoint(x: x, y: y), size: clampedSize)
    }

    /// Attached right-side chat frame welded flush to `windowFrame.maxX` (`gap = 0`), matching
    /// `windowFrame.minY` and `windowFrame.height` (`Tako Windows.placeSide`). Keeps top edge
    /// locked to `windowFrame.maxY` even if a window is shorter than 200pt.
    static func sideAttachedFrame(
        windowFrame: PetRect,
        visibleScreen: PetRect,
        preferredWidth: Double = attachedPreferredWidth
    ) -> PetRect {
        let room = visibleScreen.maxX - windowFrame.maxX - attachedGap
        let x = room >= attachedMinWidth
            ? windowFrame.maxX + attachedGap
            : max(visibleScreen.minX, visibleScreen.maxX - attachedMinWidth)
        let maxAvailW = max(attachedMinWidth, visibleScreen.maxX - x)
        let width = min(preferredWidth, maxAvailW)
        let topY = windowFrame.maxY
        let height = max(200.0, windowFrame.size.height)
        let botY = topY - height
        return PetRect(origin: PetPoint(x: x, y: botY), size: PetSize(width: width, height: height))
    }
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
