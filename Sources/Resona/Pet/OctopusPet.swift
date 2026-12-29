import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Floating desktop pet ("Resona Assistant"), presentation slice
/// (blueprint §2.6/§5.3 slice 5). Owned by the composition root
/// (`AppState.pet`) and injected — no singleton. The pet only renders
/// store state and forwards commands; behaviour/physics/hit-test rules
/// live in Pet*Core / PresentationCore and are unit-tested there.
///
/// Character (Carlton's pick "C"): indigo gradient octopus with a glowing
/// cyan resonance headphone ring as the state indicator, drawn
/// procedurally in SwiftUI Canvas — no image sprites. It can crawl and
/// perch on its own (bounded, never while recording; "quiet" activity
/// level disables crawling), be picked up and thrown with bounce and
/// landing squash, patted on the head, and fed files by drag-and-drop.
/// Transparent areas of the panel let clicks pass through; only the body
/// (and an open bubble) is interactive. Right-click (or Control-click)
/// opens the native NSMenu; double-click starts recording, and
/// double-clicking during a recording asks for confirmation instead of
/// stopping outright (accidental-stop guard). Attached to a window, the
/// pet and its monitoring border drop to ordinary window level and are
/// ordered immediately above that window (AttachStackPolicy), so other
/// windows cover them exactly as they cover the target; free, the pet
/// floats above the menu bar and can hug the top of the screen.
/// Switching Space suspends the attachment in place (panels stay on
/// the target's desktop, OCR pauses, switch-back resumes); only
/// close/minimize/hide detaches.
/// High-frequency physics & animation state isolated from
/// `OctopusPetController` so 20-60 Hz motion ticks only redraw
/// `OctopusSpriteView` instead of re-evaluating container views.
@MainActor
final class PetMotionState: ObservableObject {
    @Published var gazeOffset: CGSize = .zero
    @Published var behaviour: PetBehaviour = .idle
    @Published var squash: Double = 1
    @Published var tentacleLagX: Double = 0
    @Published var faceSlosh: CGSize = .zero
    @Published var tentacleOffsets: [Double] =
        Array(repeating: 0, count: PetTentacleField.count)
    @Published var crawlPhase: Double = 0
    @Published var isPatting = false
    @Published var petVelocity: CGSize = .zero
    @Published var cursorOffset: CGSize = .zero
    @Published var strandLengths: [Double] = []
    @Published var strandDirection: CGSize = .zero
    @Published var pokeCount = 0
    @Published var patCount = 0
    @Published var impactCount = 0
    @Published var impactNormal: CGSize = .zero
    @Published var impactSpeed: Double = 0
    @Published var impactIsFloor = true
    @Published var dropCount = 0
}

@MainActor
final class OctopusPetController: NSObject, ObservableObject,
    NSWindowDelegate, NSMenuDelegate {
    let motion = PetMotionState()
    private var cachedOutfitKey: (String, Int, Int, Int, Int, Int)?
    private var cachedOutfitValue: PetOutfit?

    func resolvedOutfit(for settings: AppSettings) -> PetOutfit? {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let key = (
            settings.petOutfitChoice,
            settings.petBirthdayMonth,
            settings.petBirthdayDay,
            parts.year ?? 2026,
            parts.month ?? 1,
            parts.day ?? 1
        )
        if let cachedOutfitKey, cachedOutfitKey == key {
            return cachedOutfitValue
        }
        let picked = PetWardrobe.pick(
            choice: PetOutfitChoice.from(rawValue: key.0),
            year: key.3,
            month: key.4,
            day: key.5,
            birthdayMonth: key.1,
            birthdayDay: key.2
        )
        cachedOutfitKey = key
        cachedOutfitValue = picked
        return picked
    }
    var panel: NSPanel?
    /// Menu/confirm/bubble/chip panel, placed by PetAuxGeometry
    /// so it is fully on-screen and never covers the pet.
    var auxPanel: NSPanel?
    /// Flowing monitoring border around the attached window.
    var borderPanel: NSPanel?
    /// "问问它" chat panel beside the pet (or seated desktop mode).
    var chatPanel: NSPanel?
    let makeRoom = WindowMakeRoomService()
    @Published var chatOpen = false
    /// When chat is open (both attached and desktop), the octopus glides into
    /// the top-left corner seat of the chat header bar and scales smoothly to fit.
    @Published var petChatSeated = false
    @Published var chatCardRevealed = false
    var reopenChatAfterDropOnWindow = false
    var chatSeatVelocity: PetPoint = .zero
    var attachedChatWidth: Double = PetDesktopChatStorage.loadAttachedWidth()
    var desktopChatOrigin: PetPoint? = PetDesktopChatStorage.loadDesktopOrigin()
    var desktopChatSize: PetSize = PetDesktopChatStorage.loadDesktopSize()
    var lastCeremonyWindowID: UInt32?
    var lastMakeRoomAt: Date = .distantPast
    var pendingMakeRoomWork: DispatchWorkItem?
    var needsMakeRoomResettle = false
    var lastAttachedFrameChangedAt: Date = .distantPast
    var restoredLeftoverMakeRoom = false
    /// Bumped to (re)focus the chat input without activating
    /// the app (nonactivating panel takes key status only).
    @Published var chatFocusSeq = 0
    /// User-dragged offset of the attached chat panel relative to its auto placement.
    @Published var chatUserOffset: CGSize?
    var isProgrammaticChatMove = false
    var borderView: AttachBorderView?
    weak var appState: AppState?
    var cancellables: Set<AnyCancellable> = []
    var screenObserver: NSObjectProtocol?
    var spaceObserver: NSObjectProtocol?
    var appActivationObserver: NSObjectProtocol?
    var globalMouseMonitor: Any?
    /// Display-link stack keeper, alive only while a press (or
    /// its tail) may be reordering the attached stack — see
    /// ensureStackDisplayLink. Tako drives keepStacked from
    /// its CADisplayLink frame callback, synchronously, so
    /// the re-order lands in the same frame the click-raised
    /// target would first composite above the pet.
    var stackDisplayLink: CADisplayLink?
    /// Last active-Space change, for AttachSpacePolicy settle
    /// timing (re-pin). The store keeps its own copy for the
    /// suspend/resume decision.
    var lastSpaceChangeAt: Date?
    /// One panel re-pin attempt per Space switch
    /// (AttachSpacePolicy.shouldRepinPanels).
    var repinAttempted = false

    @Published var isHovered = false
    @Published var isDragging = false
    @Published var isLongPressArming = false
    /// Native menu (right-click / confirm-stop) is tracking.
    @Published var isMenuOpen = false
    @Published var isDropTargeted = false
    @Published var dismissedSproutID: UUID?
    /// Double-click during recording opens this confirmation menu.
    /// Set only via requestConfirmStop(); auto-clears when the session
    /// ends and after ConfirmStopPolicy.timeout (PR #7 review: a stale
    /// menu must not stop the next recording).
    @Published var confirmStop = false
    var confirmStopTask: Task<Void, Never>?
    @Published var peekActive = false
    /// What the auxiliary panel currently shows (tick-driven).
    @Published var auxKind: PetAuxKind = .none
    @Published var auxSize: CGSize = CGSize(
        width: PetAuxContentSize.chip.width,
        height: PetAuxContentSize.chip.height)
    @Published var auxScrollable = false
    @Published var replyBubbleExpanded = false
    var lastReplyBubbleID: UUID?

    var machine = PetBehaviourMachine()
    var physics = PetPhysicsState(position: .zero, velocity: .zero)
    var lagSpring = TentacleSpring()
    var dragSpring: PetDragSpring?
    var dragTargetOrigin: NSPoint?
    var slosh = PetFaceSlosh()
    var tentacleField = PetTentacleField()
    var lastPanelVelocity: PetPoint = .zero
    var lastPanelOrigin: NSPoint?
    var latchFrom: NSPoint?
    var latchTo: NSPoint?
    var latchStart: Date?
    var crawlStartX: Double = 0
    var patDetector = HeadPatDetector()
    var patUntil: Date = .distantPast
    var crawlTargetX: Double?
    var tickTimer: Timer?
    var tickInterval: Double = 0
    var lastTick: Date = Date()
    var dragVelocity: PetPoint = .zero
    /// Magnetic pull toward the candidate snap spot while carried.
    var dragSpringTarget: NSPoint?
    /// Anchor point on the held window's edge (screen coords),
    /// recorded when an attached pet is grabbed, for strand stretch.
    var strandAnchor: NSPoint?
    var strandDetached = false
    /// Window top the free pet stands on, if any.
    var standingPlatform: PetPlatform?
    var platformCache: [PetPlatform] = []
    var lastPlatformQuery: Date = .distantPast
    var lastStandingPoll: Date = .distantPast
    /// Splat hold after a hard wall/ceiling hit.
    var splatUntil: Date?
    var splatNormal: PetPoint = .zero
    /// Panel-origin y offset of the feet (sprite origin + stance).
    static let feetOffset: Double = PetPanelGeometry.feetOffset
    var hoverLatch = PetHoverLatch()
    /// Attach follow/stack cadence state (AttachFollowPolicy):
    /// display-rate while a button is down or the target just
    /// moved, relaxed otherwise.
    var wasPressed = false
    var stackBusyUntil: Date = .distantPast
    var attachBusyUntil: Date = .distantPast
    var lastStackCheckAt: Date = .distantPast
    var stackCheckForced = true
    var lastAttachedWindowFrame: PetRect?
    var lastCommandedAttachOrigin: NSPoint?
    var cachedAttachedLevelKind: AttachPanelLevel = .attachedNormal
    var lastLevelCheckAt: Date = .distantPast
    var lastOrderedFrontSignature: String = ""
    var attachObserved = false
    /// Dragging the attached window: strand strain/lag and
    /// the shake/fling detach (AttachDragStrain, Tako).
    var dragStrain = AttachDragStrain()
    var strainFrame: PetRect?
    var strainAt: Date?
    /// Peel animation hold: border stays up 0.34 s after
    /// detach while the ink runs back to the grip (Tako).
    var borderPeelUntil: Date = .distantPast
    var isCrossScreenLatching = false
    var lastBorderScreenNumber: NSNumber?
    var lastSummonAt: TimeInterval = 0
    var followScreenWork: DispatchWorkItem?
    /// The sprite mouse catcher, for menu placement.
    weak var catcherView: NSView?

    static let originKey = "octopusPetOriginV3"
    // Fixed tight panel (PetPanelGeometry): sprite centred, no
    // menu slab above it. Menu/bubble live in the aux panel.
    static let panelWidth: CGFloat = CGFloat(PetPanelGeometry.panelSize.width)
    static let panelHeight: CGFloat = CGFloat(PetPanelGeometry.panelSize.height)
    static let spriteWidth: CGFloat = CGFloat(PetPanelGeometry.spriteSize.width)
    static let spriteHeight: CGFloat = CGFloat(PetPanelGeometry.spriteSize.height)
    static let spriteBottomPadding: CGFloat = CGFloat(PetPanelGeometry.spriteOrigin.y)

    var visibilityObserved = false
}

enum PetDesktopChatStorage {
    private static let desktopOriginKey = "petDesktopChatOriginV1"
    private static let desktopSizeKey = "petDesktopChatSizeV1"
    private static let attachedWidthKey = "petAttachedChatWidthV1"

    static func loadDesktopOrigin() -> PetPoint? {
        guard let raw = UserDefaults.standard.string(forKey: desktopOriginKey) else { return nil }
        let parts = raw.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return nil }
        return PetPoint(x: parts[0], y: parts[1])
    }

    static func saveDesktopOrigin(_ origin: PetPoint) {
        UserDefaults.standard.set("\(origin.x),\(origin.y)", forKey: desktopOriginKey)
    }

    static func loadDesktopSize() -> PetSize {
        guard let raw = UserDefaults.standard.string(forKey: desktopSizeKey) else {
            return PetDesktopChatPlacement.defaultSize
        }
        let parts = raw.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return PetDesktopChatPlacement.defaultSize }
        return PetSize(
            width: min(PetDesktopChatPlacement.maxSize.width,
                       max(PetDesktopChatPlacement.minSize.width, parts[0])),
            height: min(PetDesktopChatPlacement.maxSize.height,
                        max(PetDesktopChatPlacement.minSize.height, parts[1]))
        )
    }

    static func saveDesktopSize(_ size: PetSize) {
        UserDefaults.standard.set("\(size.width),\(size.height)", forKey: desktopSizeKey)
    }

    static func loadAttachedWidth() -> Double {
        let saved = UserDefaults.standard.double(forKey: attachedWidthKey)
        guard saved >= PetDesktopChatPlacement.attachedMinWidth else {
            return PetDesktopChatPlacement.attachedPreferredWidth
        }
        return min(PetDesktopChatPlacement.maxSize.width, saved)
    }

    static func saveAttachedWidth(_ width: Double) {
        UserDefaults.standard.set(width, forKey: attachedWidthKey)
    }
}
