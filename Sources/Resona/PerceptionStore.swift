import Combine
import CoreGraphics
import Foundation

/// Perception store (blueprint §2.9): sole owner of the attach
/// binding — which window the pet is watching, on which edge, at
/// what along-edge ratio — plus drag-preview, notices, permission
/// state and pending (pre-session) OCR entries.
///
/// The pet controller owns panel geometry and asks this store for
/// snap/follow decisions; the composition root wires binding and
/// screen-text events into Session/Intelligence. This store never
/// touches AppState, capture, or the LLM. Default state is
/// unattached and nothing is watched until the user drags the pet
/// onto a window edge; the binding is not persisted across launches.
@MainActor
final class PerceptionStore: ObservableObject {
    enum DetachReason {
        case manual
        case draggedAway
        case windowClosed
        case windowHidden
    }

    /// What the pet should do on this tick while attached.
    enum FollowAction: Equatable {
        case none
        case follow(spriteOrigin: PetPoint)
        case detached
    }

    @Published private(set) var attached: AttachedWindowContext?
    @Published private(set) var attachedEdge: AttachEdge?
    /// Inside/outside perch for the attached edge (screen-edge
    /// windows perch inside the content; see AttachSide).
    @Published private(set) var attachedSide: AttachSide = .outside
    /// Live frame of the attached window (AppKit coords), for
    /// the monitoring border. Nil when unattached. Frozen while
    /// suspended on another Space — transition/minimized bounds
    /// must never drag the border or pet across screens.
    @Published private(set) var attachedWindowFrame: PetRect?
    /// The attached window is on another Space (user switched
    /// desktops): binding kept, pet/border/chip stay pinned to
    /// the target's Space (macOS hides them there), OCR paused,
    /// switching back resumes in place. Only close/minimize/
    /// hide detaches. See AttachedWindowPresence.
    @Published private(set) var attachedOffSpace = false
    /// A compositor transition (Space swipe, tiling/zoom
    /// animation, Mission Control) is transforming the
    /// target's reported bounds: the follow gate is holding
    /// the last stable frame and the controller freezes
    /// pet/border/chip/chat placement and stack ordering
    /// until it settles (AttachTransitionPolicy). Binding
    /// and OCR state are untouched — this is geometry only.
    private(set) var followHeld = false
    private var frameGate = AttachFrameGate()
    /// Drag-preview target label ("松手吸附到 …"), nil when the
    /// current drag position would not snap.
    @Published private(set) var previewLabel: String?
    /// Candidate edge + centre-to-edge distance while carried near
    /// one, so the strands can feel for it before release.
    @Published private(set) var previewEdge: AttachEdge?
    @Published private(set) var previewSide: AttachSide = .outside
    @Published private(set) var previewDistance: Double = 0
    /// Transient bubble notice (attached / detached / OCR result /
    /// permission degradation). Auto-clears; the persistent
    /// "watching" chip is rendered from `attached` itself.
    @Published private(set) var notice: String?
    @Published private(set) var isOCRRunning = false
    /// Continuous watching paused by the user (per attachment;
    /// detach/reset clears it). Paused = border muted, no OCR.
    @Published private(set) var watchingPaused = false
    /// "What I currently see" one-liner for the pet menu, and
    /// when it was captured. Nil until the first frame lands.
    @Published private(set) var latestScreenSummary: String?
    /// Latest OCR frame in full (for "问问它" context; the
    /// summary above is only a menu one-liner). Transient.
    @Published private(set) var latestScreenEntry: ScreenTextEntry?
    private var lastGrabText = ""
    @Published private(set) var latestScreenTextAt: Date?
    /// Watch progress for the menu status line: frames read and
    /// material entries minted under this attachment, and when
    /// a capture was last attempted. Reset on attach/detach.
    @Published private(set) var framesReadThisAttach = 0
    @Published private(set) var entriesThisAttach = 0
    @Published private(set) var lastCaptureAttemptAt: Date?
    @Published private(set) var consecutiveCaptureFailures = 0

    /// Explicit watch status (ScreenWatchStatus): the menu
    /// never promises "马上就来" without a since-when.
    var watchStatus: ScreenWatchStatus {
        ScreenWatchStatus.decide(
            attached: isAttached, paused: watchingPaused,
            authorized: screenCaptureAuthorized,
            continuousEnabled: continuousWatchingEnabled,
            attachedAt: attached?.attachedAt,
            summary: latestScreenSummary,
            summaryAt: latestScreenTextAt,
            entriesThisAttach: entriesThisAttach,
            framesRead: framesReadThisAttach,
            lastAttemptAt: lastCaptureAttemptAt,
            consecutiveFailures: consecutiveCaptureFailures)
    }
    @Published private(set) var screenCaptureAuthorized = false
    /// One character-grab event per materially changed OCR
    /// frame (manual look included): sequence + a short sample
    /// of the frame's real text for the pet's grab animation.
    /// Transient only — never persisted beyond the entry the
    /// frame already minted.
    @Published private(set) var charGrabSeq = 0
    @Published private(set) var charGrabSample = ""
    /// The system prompt is asked once ever, on attach (Tako's
    /// rule); afterwards the menu carries the guidance.
    private static let askedScreenCaptureKey =
        "askedScreenCaptureOnAttach"
    @Published private(set) var accessibilityTrusted = false

    /// Composition-root hooks (blueprint §2.8).
    var onBindingChanged: ((AttachedWindowContext?) -> Void)?
    /// Returns whether the entry was new (false = duplicate
    /// frame). Second argument: continuous-watching frame
    /// (manual look-once is false and never triggers the
    /// reply sprout).
    var onScreenText: ((ScreenTextEntry, Bool) -> Bool)?
    /// Smaller-than-material continuous change (e.g. one new
    /// chat message in a dense window): reply-sprout candidate
    /// only — no entry is minted, nothing is persisted here.
    var onReplyCandidateFrame: ((ScreenTextEntry) -> Void)?
    /// Pause / continuous-off / resume: reply sprout must stop
    /// and rebuild its baseline (privacy copy: pause stops now).
    var onWatchingInterrupted: (() -> Void)?

    private let settings: AppSettings
    private let service = WindowAttachService()
    private var attachedWindowID: UInt32?
    private var alongRatio: Double = 0.5
    private var lastPreviewAt: Date = .distantPast
    private var lastPreviewPlacement: AttachPlacement?
    private var lastPreviewCandidate: WindowCandidate?
    private var lastPollAt: Date = .distantPast
    private var lastTitleRefreshAt: Date = .distantPast
    /// Space-switch bookkeeping for AttachedWindowPresence:
    /// when the active Space last changed (noted by the pet
    /// controller, which owns the panels), when the target was
    /// last seen present, when suspension began, and since when
    /// the target has been ambiguously missing.
    private var lastSpaceChangeAt: Date?
    private var lastPresentAt: Date?
    private var offSpaceSince: Date?
    private var missingSince: Date?
    private var noticeTask: Task<Void, Never>?
    private var continuousTask: Task<Void, Never>?
    private var continuousGate = ContinuousWatchGate()
    private var lastContinuousCaptureAt: Date?
    private var lastContinuousText = ""
    /// Static-page economy: thumbnail signature of the last
    /// OCR'd frame + heartbeat backoff (FrameDiffPolicy /
    /// StaticHeartbeat in PerceptionCore).
    private var lastFrameSignature: [UInt8] = []
    private var staticHeartbeat = StaticHeartbeat()
    private var continuousFailures = 0
    private var continuousNoticeShown = false
    private var settingsCancellable: AnyCancellable?
    /// OCR taken while no session is live. The composition root
    /// persists each entry to the daily 所见 record at once, and
    /// also queues it here so attaching-then-recording still
    /// joins the imminent session's minutes (drained on begin).
    private(set) var pendingScreenTexts: [ScreenTextEntry] = []

    init(settings: AppSettings) {
        self.settings = settings
        updatePermissionState()
        // Settings toggle while attached starts/stops the loop.
        settingsCancellable = settings.$continuousWatchingEnabled
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.continuousSettingChanged()
                }
            }
    }

    var continuousWatchingEnabled: Bool {
        settings.continuousWatchingEnabled
    }

    /// Session-local id of the attached window, for the pet
    /// controller's stack keeper (ordering border/pet directly
    /// above it). Never persisted.
    var attachedWindowIDValue: UInt32? { attachedWindowID }

    /// Layer-0 z-order above the attached window, front-to-back
    /// with the target last — the stack keeper's input.
    var attachedAlongRatio: Double { alongRatio }
    func captureAttachedImage() async -> CGImage? {
        // Live permission read: the published flag can be
        // stale after a grant/revoke in System Settings
        // (ad-hoc rebuilds invalidate TCC), which silently
        // killed the attach jelly.
        updatePermissionState()
        guard screenCaptureAuthorized, let id = attachedWindowID
        else { return nil }
        return await service.captureWindowImage(windowID: id)
    }

    func attachedZOrder() -> [Int]? {
        guard let windowID = attachedWindowID else { return nil }
        return service.zOrderAbove(windowID: windowID)
            + [Int(windowID)]
    }

    private var l: L10n { settings.l10n }
    var isAttached: Bool { attached != nil }

    /// Leaf permission read: updates published state only.
    /// Must never start watching or call anything that can
    /// call back into the store — see refreshPermissions().
    private func updatePermissionState() {
        let authorized = service.screenCaptureAuthorized
        if screenCaptureAuthorized != authorized {
            screenCaptureAuthorized = authorized
        }
        let trusted = service.accessibilityTrusted
        if accessibilityTrusted != trusted {
            accessibilityTrusted = trusted
        }
    }

    func refreshPermissions() {
        updatePermissionState()
        // Permission granted in System Settings while attached:
        // continuous watching picks up on the next refresh
        // (menu open) instead of waiting for a re-attach.
        // One-way call only: the starter reads permission state
        // via updatePermissionState(), never via this method.
        // (The previous mutual call recursed until the stack
        // overflowed on attach — SIGSEGV, 2026-12-24.)
        if screenCaptureAuthorized {
            startContinuousWatchingIfNeeded()
        }
    }

    // MARK: Drag preview + attach/detach

    /// Snap decision for the sprite's current frame during a drag.
    /// Throttled: window enumeration per mouse-move is wasteful.
    func previewSnap(spriteFrame: PetRect, ownPID: Int32,
                     screens: [PetRect] = [],
                     force: Bool = false)
        -> (placement: AttachPlacement, candidate: WindowCandidate)? {
        let now = Date()
        if !force, now.timeIntervalSince(lastPreviewAt) < 0.08,
           let placement = lastPreviewPlacement,
           let candidate = lastPreviewCandidate {
            return (placement, candidate)
        }
        lastPreviewAt = now
        let candidates = service.candidates()
        guard let placement = AttachGeometry.bestSnap(
            spriteFrame: spriteFrame, candidates: candidates, ownPID: ownPID,
            screens: screens),
              let candidate = candidates.first(where: {
                  $0.windowID == placement.windowID
              }) else {
            lastPreviewPlacement = nil
            lastPreviewCandidate = nil
            if previewLabel != nil { previewLabel = nil }
            if previewEdge != nil { previewEdge = nil }
            return nil
        }
        lastPreviewPlacement = placement
        lastPreviewCandidate = candidate
        let label = l.tf("attach.preview", candidate.context.sourceLabel)
        if previewLabel != label { previewLabel = label }
        if previewEdge != placement.edge { previewEdge = placement.edge }
        if previewSide != placement.side { previewSide = placement.side }
        // Published: only republish on a visible change, or every
        // drag mouse-move invalidates the pet's SwiftUI tree.
        if abs(previewDistance - placement.distance) > 0.5 {
            previewDistance = placement.distance
        }
        return (placement, candidate)
    }

    func clearPreview() {
        previewLabel = nil
        previewEdge = nil
        lastPreviewPlacement = nil
        lastPreviewCandidate = nil
    }

    /// Window tops the free pet can land and stand on. Enumerated
    /// only while the pet is thrown / standing (never a background
    /// scan), front-to-back, attachable windows only.
    func windowPlatforms(ownPID: Int32) -> [PetPlatform] {
        service.candidates()
            .filter { AttachGeometry.isAttachable($0, ownPID: ownPID) }
            .map { PetPlatform(windowID: $0.windowID, frame: $0.frame) }
    }

    /// Current frame of one window (standing-platform follow).
    func windowFrame(windowID: UInt32) -> PetRect? {
        let (candidate, signals) = service.snapshot(windowID: windowID)
        guard AttachedWindowPresence.classify(signals: signals)
                == .present else { return nil }
        return candidate?.frame
    }

    /// The user switched Space (noted by the pet controller from
    /// NSWorkspace.activeSpaceDidChangeNotification). Only the
    /// timestamp is recorded here; the next follow poll decides
    /// suspend/resume/detach from it. Panels are never ordered
    /// or moved in response to the switch itself — macOS hides
    /// and restores them with their Space.
    func noteActiveSpaceChanged() {
        lastSpaceChangeAt = Date()
        // Recovery must not wait out the idle poll throttle:
        // the first tick after a switch re-reads the target
        // (and the frame gate accepts a returned-to-stable
        // frame that same poll).
        lastPollAt = .distantPast
    }

    /// An app was activated (window switch, Mission Control
    /// exit onto a window, Cmd-Tab): same un-throttling as a
    /// Space change, so pet/border/stack re-assert in the
    /// same beat as the window coming forward instead of up
    /// to an idle-poll later — the "detached just before and
    /// after switching" lag.
    func noteAppActivated() {
        lastPollAt = .distantPast
    }

    /// Bind to the previewed window. Title enrichment: CGWindowList
    /// title, else Accessibility title, else app name alone with a
    /// visible degradation notice (never a silent guess).
    func attach(placement: AttachPlacement, candidate: WindowCandidate) {
        var context = candidate.context
        if context.windowTitle.isEmpty,
           let axTitle = service.accessibilityTitle(for: candidate) {
            context = context.withTitle(axTitle)
        }
        attached = context
        attachedEdge = placement.edge
        attachedSide = placement.side
        attachedWindowFrame = candidate.frame
        attachedWindowID = candidate.windowID
        attachedOffSpace = false
        offSpaceSince = nil
        missingSince = nil
        frameGate.reset()
        followHeld = false
        lastPresentAt = Date()
        alongRatio = placement.alongRatio
        clearPreview()
        // Leaf read only: the explicit starter at the end of
        // attach() owns loop creation, after pause/notice
        // state is reset below.
        updatePermissionState()
        // Attaching is the explicit "watch this window" act:
        // if Screen Recording is missing and we have never
        // asked, ask now — once ever. A refusal is not
        // re-prompted on later attaches; the menu/bubble show
        // the un-authorized state with Settings + restart
        // guidance instead. Already authorized: zero prompts.
        if ScreenCapturePromptPolicy.shouldPromptOnAttach(
            authorized: screenCaptureAuthorized,
            askedBefore: UserDefaults.standard.bool(
                forKey: Self.askedScreenCaptureKey)) {
            UserDefaults.standard.set(
                true, forKey: Self.askedScreenCaptureKey)
            _ = service.requestScreenCapture()
            updatePermissionState()
        }
        watchingPaused = false
        latestScreenSummary = nil
        latestScreenEntry = nil
        lastGrabText = ""
        latestScreenTextAt = nil
        framesReadThisAttach = 0
        entriesThisAttach = 0
        lastCaptureAttemptAt = nil
        consecutiveCaptureFailures = 0
        lastContinuousText = ""
        lastFrameSignature = []
        staticHeartbeat.reset()
        lastContinuousCaptureAt = nil
        continuousFailures = 0
        continuousNoticeShown = false
        if context.windowTitle.isEmpty {
            showNotice(l.t("attach.titleUnavailable"))
        } else if !screenCaptureAuthorized {
            // Ungranted (prompt refused or asked before): say
            // so and degrade to listen-only. The menu shows
            // the Settings + restart guidance.
            showNotice(l.t("attach.permissionNeeded"), duration: 10)
        } else {
            showNotice(l.tf("attach.attached", context.sourceLabel))
        }
        onBindingChanged?(context)
        startContinuousWatchingIfNeeded()
    }

    func detach(reason: DetachReason) {
        guard attached != nil else { return }
        stopContinuousWatching()
        watchingPaused = false
        latestScreenSummary = nil
        latestScreenEntry = nil
        lastGrabText = ""
        latestScreenTextAt = nil
        framesReadThisAttach = 0
        entriesThisAttach = 0
        lastCaptureAttemptAt = nil
        consecutiveCaptureFailures = 0
        lastContinuousText = ""
        lastFrameSignature = []
        staticHeartbeat.reset()
        attached = nil
        attachedEdge = nil
        attachedSide = .outside
        attachedWindowFrame = nil
        attachedWindowID = nil
        attachedOffSpace = false
        offSpaceSince = nil
        missingSince = nil
        frameGate.reset()
        followHeld = false
        lastPresentAt = nil
        clearPreview()
        switch reason {
        case .manual, .draggedAway:
            showNotice(l.t("attach.detached"))
        case .windowClosed:
            showNotice(l.t("attach.windowClosed"))
        case .windowHidden:
            showNotice(l.t("attach.windowHidden"))
        }
        onBindingChanged?(nil)
    }

    // MARK: Follow poll (driven by the pet tick while attached)

    /// `busy` (a mouse button is down, or the window moved a
    /// moment ago) polls every call — the controller ticks at
    /// display rate then, so border and pet move in the same
    /// frame as the dragged window. Idle polls throttle to
    /// AttachFollowPolicy.pollInterval. The old flat 66 ms
    /// throttle was the visible border lag during window drags.
    ///
    /// Space switches suspend instead of detaching
    /// (AttachedWindowPresence): while the target is on another
    /// Space this returns .none and the frame stays frozen, so
    /// nothing drags the pet/border onto the desktop the user
    /// switched to. `panelOnActiveSpace` is the pet panel's own
    /// Space reading from the controller — it tells "still away"
    /// apart from "back on the pet's Space but the target was
    /// minimized/hidden while away" (detach).
    func pollFollow(spriteSize: PetSize, screens: [PetRect],
                    busy: Bool = false,
                    mousePressed: Bool = false,
                    panelOnActiveSpace: Bool = true) -> FollowAction {
        guard let windowID = attachedWindowID, let edge = attachedEdge
        else { return .none }
        let now = Date()
        guard now.timeIntervalSince(lastPollAt)
                >= AttachFollowPolicy.pollInterval(busy: busy)
        else { return .none }
        lastPollAt = now
        let (candidate, signals) = service.snapshot(
            windowID: windowID, title: attached?.windowTitle,
            appName: attached?.appName, frame: attachedWindowFrame)
        let spaceSwitchSincePresent: Bool = {
            guard let change = lastSpaceChangeAt,
                  let present = lastPresentAt else { return false }
            return change >= present.addingTimeInterval(-0.05)
        }()
        let presence = AttachedWindowPresence.classify(
            signals: signals,
            spaceSwitchSincePresent: spaceSwitchSincePresent,
            wasOffSpace: attachedOffSpace)
        switch presence {
        case .gone:
            detach(reason: .windowClosed)
            return .detached
        case .hiddenOrMinimized:
            detach(reason: .windowHidden)
            return .detached
        case .missing:
            if attachedOffSpace {
                if shouldDetachReturned(
                    panelOnActiveSpace: panelOnActiveSpace,
                    minimizedKnownNotMinimized:
                        signals.minimized == false, now: now) {
                    detach(reason: .windowHidden)
                    return .detached
                }
                return .none
            }
            // Ambiguous disappearance: give a Space transition
            // (or a bounce-back swipe, or an un-minimize) the
            // grace window to resolve before detaching.
            if missingSince == nil { missingSince = now }
            if let since = missingSince,
               now.timeIntervalSince(since)
                   >= AttachSpacePolicy.missingGrace {
                detach(reason: .windowHidden)
                return .detached
            }
            return .none
        case .offSpace:
            if !attachedOffSpace {
                enterOffSpace(now: now)
            } else if shouldDetachReturned(
                panelOnActiveSpace: panelOnActiveSpace,
                minimizedKnownNotMinimized:
                    signals.minimized == false, now: now) {
                detach(reason: .windowHidden)
                return .detached
            }
            return .none
        case .present:
            guard let candidate else { return .none }
            missingSince = nil
            lastPresentAt = now
            // Compositor-transition gate: a transformed sample
            // (Mission Control thumbnail, desktop-swipe offset,
            // tiling/zoom intermediate) must not move the pet
            // or border — they already ride the same Space as
            // the window, so following the transformed bounds
            // would apply the transform twice. Hold the stable
            // frame; the gate accepts the landing frame once
            // it settles, or the stable frame the poll it
            // returns. The gate also runs on the switch-back
            // poll (still flagged off-Space): a mid-swipe
            // sample must not end the suspension at a
            // transformed position.
            if let stable = attachedWindowFrame,
               !frameGate.decide(
                   stable: stable, sample: candidate.frame,
                   mousePressed: mousePressed, screens: screens,
                   now: now.timeIntervalSinceReferenceDate) {
                followHeld = true
                return .none
            }
            followHeld = false
            if attachedOffSpace { exitOffSpace() }
            refreshTitleIfNeeded(candidate: candidate, now: now)
            if attachedWindowFrame != candidate.frame {
                attachedWindowFrame = candidate.frame
            }
            // The window may cross a screen edge while attached:
            // re-decide inside/outside with hysteresis.
            let side = AttachGeometry.placementSide(
                edge: edge, ratio: alongRatio, spriteSize: spriteSize,
                window: candidate.frame, screens: screens,
                previous: attachedSide)
            if side != attachedSide { attachedSide = side }
            let origin = AttachGeometry.followOrigin(
                edge: edge, side: side, ratio: alongRatio,
                spriteSize: spriteSize,
                window: candidate.frame, screens: screens)
            return .follow(spriteOrigin: origin)
        }
    }

    /// Enter Space suspension: binding and frame frozen, OCR
    /// gated off by attachedOffSpace, reply-sprout baseline
    /// dropped (changes while away are history, not a trigger).
    /// No notice — the chip is on the target's Space with the
    /// pet; there is nobody on this desktop to tell.
    private func enterOffSpace(now: Date) {
        frameGate.reset()
        followHeld = false
        attachedOffSpace = true
        offSpaceSince = now
        missingSince = nil
        lastContinuousText = ""
        lastFrameSignature = []
        staticHeartbeat.reset()
        onWatchingInterrupted?()
    }

    /// Back on the target's Space: resume watching with a fresh
    /// baseline and restart the continuous loop if a capture
    /// racing the switch stopped it as windowNotFound.
    private func exitOffSpace() {
        frameGate.reset()
        followHeld = false
        attachedOffSpace = false
        offSpaceSince = nil
        lastContinuousText = ""
        lastFrameSignature = []
        staticHeartbeat.reset()
        lastContinuousCaptureAt = nil
        onWatchingInterrupted?()
        startContinuousWatchingIfNeeded()
    }

    private func shouldDetachReturned(
        panelOnActiveSpace: Bool,
        minimizedKnownNotMinimized: Bool, now: Date) -> Bool {
        AttachSpacePolicy.shouldDetachReturnedTarget(
            wasOffSpace: attachedOffSpace,
            panelOnActiveSpace: panelOnActiveSpace,
            minimizedKnownNotMinimized: minimizedKnownNotMinimized,
            spaceChangedAfterSuspension: {
                guard let change = lastSpaceChangeAt,
                      let since = offSpaceSince else { return false }
                return change > since
            }(),
            secondsSinceSpaceChange: lastSpaceChangeAt.map {
                now.timeIntervalSince($0)
            })
    }

    /// Meeting windows rename themselves (joining, screen share);
    /// keep the bound context current at 1 Hz, not per poll.
    private func refreshTitleIfNeeded(candidate: WindowCandidate, now: Date) {
        guard now.timeIntervalSince(lastTitleRefreshAt) >= 1,
              let current = attached else { return }
        lastTitleRefreshAt = now
        var title = candidate.title
        if title.isEmpty {
            title = service.accessibilityTitle(for: candidate) ?? ""
        }
        guard !title.isEmpty else { return }
        let updated = current.withTitle(title)
        if updated.windowTitle != current.windowTitle {
            attached = updated
            onBindingChanged?(updated)
        }
    }

    // MARK: Manual one-frame OCR

    /// "看一眼画面文字": capture the attached window once, OCR
    /// locally, hand the cleaned entry to the composition root.
    /// Permission denial degrades to listen-only with a visible
    /// notice — recording is never blocked by the eye.
    func captureScreenText() {
        guard let context = attached, let windowID = attachedWindowID,
              !isOCRRunning else { return }
        // Suspended on another Space: say so instead of failing
        // the capture as if the window had vanished.
        guard !attachedOffSpace else {
            showNotice(l.t("attach.offSpacePaused"))
            return
        }
        updatePermissionState()
        if !screenCaptureAuthorized {
            // Explicit user trigger: always allowed to ask,
            // and it counts as the once-ever ask.
            UserDefaults.standard.set(
                true, forKey: Self.askedScreenCaptureKey)
            let granted = service.requestScreenCapture()
            updatePermissionState()
            guard granted && screenCaptureAuthorized else {
                showNotice(l.t("attach.permissionNeeded"), duration: 10)
                return
            }
            // Fresh grant: continuous watching may now start.
            startContinuousWatchingIfNeeded()
        }
        isOCRRunning = true
        lastCaptureAttemptAt = Date()
        showNotice(l.t("attach.ocrRunning"), duration: 30)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isOCRRunning = false }
            do {
                let lines = try await self.service
                    .captureScreenTextLines(windowID: windowID)
                // Binding moved (or Space switched away) while
                // OCR ran: drop the frame.
                guard self.isAttached,
                      self.attachedWindowID == windowID,
                      !self.watchingPaused,
                      !self.attachedOffSpace else { return }
                self.framesReadThisAttach += 1
                self.consecutiveCaptureFailures = 0
                let text = OCRTextCleaner.clean(lines: lines)
                guard !text.isEmpty else {
                    self.showNotice(self.l.t("attach.ocrEmpty"))
                    return
                }
                self.noteSummary(of: text)
                let entry = ScreenTextEntry(
                    capturedAt: Date(), appName: context.appName,
                    windowTitle: context.windowTitle, text: text)
                self.latestScreenEntry = entry
                let isNew = self.onScreenText?(entry, false)
                    ?? self.queuePendingScreenText(entry)
                if isNew {
                    self.entriesThisAttach += 1
                    self.emitCharGrab(text: text)
                }
                self.showNotice(isNew
                    ? self.l.tf("attach.ocrDone", text.count)
                    : self.l.t("attach.ocrDuplicate"))
            } catch PerceptionServiceError.screenCaptureDenied {
                self.updatePermissionState()
                self.showNotice(self.l.t("attach.permissionNeeded"),
                                duration: 10)
            } catch {
                self.consecutiveCaptureFailures += 1
                self.showNotice(self.l.t("attach.ocrFailed"))
            }
        }
    }

    /// Latest-summary bookkeeping: the timestamp moves only
    /// when the summary actually changes, so the menu's
    /// "updated HH:mm" is the last *new* content time, not
    /// the last poll of an unchanged screen.
    private func noteSummary(of text: String) {
        let summary = ContinuousWatchPolicy.summary(of: text)
        guard summary != latestScreenSummary else { return }
        latestScreenSummary = summary
        latestScreenTextAt = Date()
    }

    /// Queue OCR taken outside a live session for the next one.
    @discardableResult
    func queuePendingScreenText(_ entry: ScreenTextEntry) -> Bool {
        let merged = OCRTextCleaner.merging(entry, into: pendingScreenTexts)
        pendingScreenTexts = OCRTextCleaner.capped(merged.entries)
        return merged.changed
    }

    /// Composition root drains pending OCR into a new session.
    func takePendingScreenTexts() -> [ScreenTextEntry] {
        defer { pendingScreenTexts = [] }
        return pendingScreenTexts
    }

    func openScreenCaptureSettings() {
        service.openScreenCaptureSettings()
    }

    // MARK: Continuous watching (sustained perception)
    //
    // While attached + enabled + authorized + not paused, OCR
    // the attached window every ContinuousWatchPolicy.interval.
    // Only material changes mint entries (change detection in
    // PerceptionCore); the summary chip updates on every frame
    // that has text. Permission loss / repeated failure degrade
    // to listen-only with one visible notice — recording and
    // the attach binding are never blocked by the eye.

    func pauseWatching() {
        guard isAttached, !watchingPaused else { return }
        watchingPaused = true
        latestScreenEntry = nil
        lastGrabText = ""
        onWatchingInterrupted?()
        showNotice(l.t("attach.watchingPaused"))
    }

    func resumeWatching() {
        guard isAttached, watchingPaused else { return }
        watchingPaused = false
        // Baseline rebuild: changes accumulated while paused
        // are history; the first frame back is not a trigger.
        lastContinuousText = ""
        lastFrameSignature = []
        staticHeartbeat.reset()
        onWatchingInterrupted?()
        lastContinuousCaptureAt = nil
        showNotice(l.t("attach.watchingResumed"))
        stopContinuousWatching()
        startContinuousWatchingIfNeeded()
    }

    func setContinuousWatchingEnabled(_ enabled: Bool) {
        settings.continuousWatchingEnabled = enabled
        continuousSettingChanged()
        if enabled, isAttached, !screenCaptureAuthorized {
            // Explicit user trigger from the menu: always
            // allowed to ask, counts as the once-ever ask.
            UserDefaults.standard.set(
                true, forKey: Self.askedScreenCaptureKey)
            let granted = service.requestScreenCapture()
            updatePermissionState()
            if granted && screenCaptureAuthorized {
                startContinuousWatchingIfNeeded()
            } else {
                showNotice(l.t("attach.permissionNeeded"), duration: 10)
            }
        }
    }

    private func continuousSettingChanged() {
        if settings.continuousWatchingEnabled {
            lastContinuousText = ""
            lastFrameSignature = []
            staticHeartbeat.reset()
            onWatchingInterrupted?()
            startContinuousWatchingIfNeeded()
        } else {
            stopContinuousWatching()
            onWatchingInterrupted?()
        }
    }

    private func startContinuousWatchingIfNeeded() {
        guard ContinuousWatchPolicy.shouldStart(
            attached: isAttached,
            enabled: settings.continuousWatchingEnabled,
            alreadyRunning: continuousTask != nil)
        else { return }
        // Leaf read only — calling refreshPermissions() here
        // recursed (refresh -> start -> refresh -> ...) until
        // the stack overflowed on attach. Do not reintroduce.
        updatePermissionState()
        guard screenCaptureAuthorized else { return }
        let generation = continuousGate.begin()
        continuousTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                for: .seconds(ContinuousWatchPolicy.initialDelay))
            while !Task.isCancelled {
                guard let self, self.isAttached,
                      self.continuousGate.isCurrent(generation)
                else { break }
                await self.continuousCaptureOnce()
                try? await Task.sleep(
                    for: .seconds(ContinuousWatchPolicy.interval))
            }
            // Clear the handle only if no newer loop owns it.
            if let self, self.continuousGate.isCurrent(generation) {
                self.continuousTask = nil
            }
        }
    }

    private func stopContinuousWatching() {
        continuousGate.invalidate()
        continuousTask?.cancel()
        continuousTask = nil
    }

    private func continuousCaptureOnce() async {
        // A manual look-once owns the capture path this cycle;
        // skip rather than run two SCK/Vision jobs at once.
        guard !isOCRRunning,
              let context = attached, let windowID = attachedWindowID,
              ContinuousWatchPolicy.shouldCapture(
                now: Date(), lastCaptureAt: lastContinuousCaptureAt,
                attached: isAttached, paused: watchingPaused,
                enabled: settings.continuousWatchingEnabled,
                authorized: screenCaptureAuthorized,
                offSpace: attachedOffSpace)
        else { return }
        lastContinuousCaptureAt = Date()
        lastCaptureAttemptAt = Date()
        do {
            // Frame differencing first: capture is cheap,
            // Vision is not. An unchanged thumbnail skips OCR
            // until the static heartbeat confirming pass is
            // due (10→20→40→60 s), so a static page no
            // longer costs an OCR + store cycle every 10 s.
            let frame = try await service.captureWindowFrame(
                windowID: windowID, maxWidth: 1600)
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            let signature = WindowAttachService
                .frameSignature(of: frame)
            let frameChanged = FrameDiffPolicy.isChanged(
                previous: lastFrameSignature, next: signature)
            if !frameChanged,
               !staticHeartbeat.heartbeatDue(now: Date()) {
                // Same page: refresh freshness only, so
                // 问问它 context stays live without re-OCR.
                if let entry = latestScreenEntry {
                    latestScreenEntry = ScreenTextEntry(
                        capturedAt: Date(),
                        appName: entry.appName,
                        windowTitle: entry.windowTitle,
                        text: entry.text)
                }
                return
            }
            if frameChanged { staticHeartbeat.noteChange() }
            let lines = try await service
                .recognizeScreenText(in: frame)
            lastFrameSignature = signature
            staticHeartbeat.noteOCR(at: Date())
            continuousFailures = 0
            consecutiveCaptureFailures = 0
            framesReadThisAttach += 1
            // The binding may have moved (or the Space switched
            // away) while OCR ran; a frame from a
            // detached/rebound/suspended window is dropped,
            // never attributed to the new binding.
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            let text = OCRTextCleaner.clean(lines: lines)
            guard !text.isEmpty else { return }
            noteSummary(of: text)
            latestScreenEntry = ScreenTextEntry(
                capturedAt: Date(), appName: context.appName,
                windowTitle: attached?.windowTitle
                    ?? context.windowTitle,
                text: text)
            // Any visible change plucks characters home, not
            // only material entries — the grab is how the user
            // sees it reading (Carlton: effect was imperceptible).
            if OCRTextCleaner.comparisonKey(text)
                != OCRTextCleaner.comparisonKey(lastGrabText) {
                emitCharGrab(text: text)
            }
            lastGrabText = text
            guard ContinuousWatchPolicy.isMaterialChange(
                previous: lastContinuousText, next: text)
            else {
                // Below the entry threshold, but new lines in a
                // chat window are exactly the reply-sprout
                // trigger: forward as candidate only.
                if Self.hasAddedLines(
                    previous: lastContinuousText, next: text) {
                    lastContinuousText = text
                    onReplyCandidateFrame?(ScreenTextEntry(
                        capturedAt: Date(),
                        appName: context.appName,
                        windowTitle: attached?.windowTitle
                            ?? context.windowTitle,
                        text: text))
                }
                return
            }
            // Near-identical text (heartbeat confirming a
            // static page, clock tick): refresh the
            // timestamp only — identical content is never
            // stored twice.
            if OCRSimilarity.isNearDuplicate(
                previous: lastContinuousText, next: text) {
                lastContinuousText = text
                return
            }
            lastContinuousText = text
            let entry = ScreenTextEntry(
                capturedAt: Date(), appName: context.appName,
                windowTitle: attached?.windowTitle
                    ?? context.windowTitle,
                text: text)
            let isNew = onScreenText?(entry, true)
                ?? queuePendingScreenText(entry)
            if isNew { entriesThisAttach += 1 }
        } catch PerceptionServiceError.screenCaptureDenied {
            // Stop first, then leaf-read state: a refresh here
            // must not restart the loop we just degraded.
            stopContinuousWatching()
            updatePermissionState()
            if !continuousNoticeShown {
                continuousNoticeShown = true
                showNotice(l.t("attach.permissionNeeded"), duration: 10)
            }
        } catch PerceptionServiceError.windowNotFound {
            // Follow poll owns detach/suspend; just stop
            // capturing. Switch-back restarts the loop
            // (exitOffSpace); a real close detaches there too.
            stopContinuousWatching()
        } catch {
            continuousFailures += 1
            consecutiveCaptureFailures = continuousFailures
            if continuousFailures
                >= ContinuousWatchPolicy.maxConsecutiveFailures {
                stopContinuousWatching()
                if !continuousNoticeShown {
                    continuousNoticeShown = true
                    showNotice(l.t("attach.ocrFailed"), duration: 10)
                }
            }
        }
    }

    private static func hasAddedLines(previous: String,
                                      next: String) -> Bool {
        guard !previous.isEmpty else { return false }
        let prev = Set(previous.split(separator: "\n").map {
            OCRTextCleaner.comparisonKey(String($0))
        })
        return next.split(separator: "\n").contains {
            let key = OCRTextCleaner.comparisonKey(String($0))
            return !key.isEmpty && !prev.contains(key)
        }
    }

    /// Notify the pet to pluck a few of this frame's real
    /// characters home. Called only on material change / new
    /// manual text, so at most once per OCR frame.
    private func emitCharGrab(text: String) {
        charGrabSample = String(text.prefix(48))
        charGrabSeq += 1
    }

    // MARK: Notice

    private func showNotice(_ text: String, duration: Double = 6) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
