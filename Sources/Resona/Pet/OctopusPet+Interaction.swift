import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Interaction entry points (from the mouse catcher / menu)

    /// A click on the body is a poke, answered at once.
    /// Voice first: a click interrupts spoken replies and
    /// cancels an open command window (the spec's click
    /// interrupt/cancel), otherwise it pokes as before.
    func pressPet() {
        if let voice = appState?.voice {
            if voice.isCommandListening {
                voice.cancelVoiceInput()
                return
            }
            if voice.isSpeaking {
                voice.interruptSpeech()
                return
            }
        }
        motion.pokeCount += 1
    }

    /// Long-press (0.45 s hold, no drag): click-voice. Single
    /// click poke, double-click record and drag are unchanged;
    /// the catcher suppresses the release click after a hold.
    func longPressPet() {
        isLongPressArming = false
        appState?.voice.beginVoiceInput()
    }

    func setLongPressArming(_ arming: Bool) {
        if isLongPressArming != arming {
            isLongPressArming = arming
        }
    }

    /// Wake phrase spotted: visible reaction (poke squash).
    func reactToWake() {
        motion.pokeCount += 1
    }

    /// Open the 问问它 chat from voice (question route /
    /// "问问你" command); no-op when already open.
    func openChatFromVoice() {
        guard let appState, !chatOpen else { return }
        openChat(appState: appState)
    }

    func beginDrag() {
        isDragging = true
        isMenuOpen = false
        clearConfirmStop()
        peekActive = false
        reopenChatAfterDropOnWindow = false
        if petChatSeated {
            // Keep the chat window open while dragging; attached chat stays until
            // actual detach, and desktop chat stays reachable via Dock Pet.
            petChatSeated = false
        }
        latchFrom = nil; latchTo = nil; latchStart = nil
        lastCommandedAttachOrigin = nil
        isCrossScreenLatching = false
        splatUntil = nil
        standingPlatform = nil
        strandDetached = false
        motion.strandLengths = []
        if let panel {
            dragSpring = PetDragSpring(
                position: PetPoint(x: panel.frame.origin.x,
                                   y: panel.frame.origin.y))
            dragTargetOrigin = panel.frame.origin
            dragSpringTarget = panel.frame.origin
            // Grabbed while attached: remember where the strands
            // anchor on the glass so they can stretch and snap.
            if let appState, appState.perception.isAttached,
               let edge = appState.perception.attachedEdge {
                let sprite = spriteScreenFrame(panel: panel)
                let anchor = AttachGeometry.anchorOffset(
                    edge: edge,
                    side: appState.perception.attachedSide,
                    spriteSize: sprite.size)
                switch edge {
                case .left, .right:
                    strandAnchor = NSPoint(
                        x: sprite.origin.x + anchor,
                        y: sprite.midY)
                case .top, .bottom:
                    strandAnchor = NSPoint(
                        x: sprite.midX,
                        y: sprite.origin.y + anchor)
                }
            } else {
                strandAnchor = nil
            }
        }
        machine.beginDrag()
        motion.behaviour = machine.state
        dragVelocity = .zero
        ensureTickRate()
    }

    /// Catcher reports both target origin and velocity atomically so the
    /// drag spring and attach preview never observe stale/out-of-order updates.
    func dragUpdated(origin: NSPoint, velocity: PetPoint) {
        dragTargetOrigin = origin
        dragMoved(velocity: velocity)
    }

    /// Catcher reports where the cursor wants the panel; the drag
    /// spring carries it there (lag + settle) in tick().
    func dragTarget(origin: NSPoint) {
        dragTargetOrigin = origin
    }

    func dragMoved(velocity: PetPoint) {
        dragVelocity = velocity
        motion.petVelocity = CGSize(width: velocity.x, height: velocity.y)
        // Attach preview (blueprint §2.9): while carrying the pet,
        // show which window edge it would snap to on release. Judged
        // at the cursor's target origin, not the spring-lagged panel:
        // the chip must promise where release will actually attach.
        // Near an edge the body also leans into its place there, so
        // letting go feels like it was pulled in (Tako's magnet).
        if let appState, let panel {
            if let snap = appState.perception.previewSnap(
                spriteFrame: spriteScreenFrame(panel: panel,
                                               origin: dragTargetOrigin),
                ownPID: ProcessInfo.processInfo.processIdentifier,
                screens: petScreens()),
               let intended = dragTargetOrigin {
                let spot = panelOrigin(
                    forSpriteOrigin: snap.placement.spriteOrigin)
                let pull = AttachGeometry.magnetPull(
                    distance: snap.placement.distance)
                dragSpringTarget = NSPoint(
                    x: intended.x + (spot.x - intended.x) * pull,
                    y: intended.y + (spot.y - intended.y) * pull)
            } else {
                dragSpringTarget = dragTargetOrigin
            }
        }
        updateStrandStretch()
    }

    /// While an attached pet is pulled away, strand lengths grow;
    /// the goo view thins and snaps them one by one, and once
    /// every strand is past its limit the binding lets go.
    private func updateStrandStretch() {
        guard let anchor = strandAnchor, let panel,
              let intended = dragTargetOrigin else { return }
        let sprite = spriteScreenFrame(panel: panel, origin: intended)
        let body = PetPoint(x: sprite.midX, y: sprite.origin.y + 64)
        let toAnchor = PetPoint(x: anchor.x - body.x, y: anchor.y - body.y)
        let direction = toAnchor.unit
        motion.strandDirection = CGSize(width: direction.x, height: direction.y)
        let along = direction.normal
        motion.strandLengths = [-0.42, 0, 0.42].map { offset in
            let point = PetPoint(x: anchor.x + along.x * offset * 30,
                                 y: anchor.y + along.y * offset * 30)
            return hypot(point.x - body.x, point.y - body.y)
        }
        if !strandDetached,
           zip(motion.strandLengths, GooStrands.snapLimits)
               .allSatisfy({ $0 > $1 + 36 }) {
            // Sliding along the current edge keeps the pet glued to that edge
            // instead of snapping strands and triggering detach/reattach flicker.
            if let appState,
               let edge = appState.perception.attachedEdge,
               let winFrame = appState.perception.attachedWindowFrame,
               AttachGeometry.distanceFromCentre(
                   of: sprite, to: edge, of: winFrame) <= AttachGeometry.snapThreshold {
                let anchorOff = AttachGeometry.anchorOffset(
                    edge: edge, side: appState.perception.attachedSide, spriteSize: sprite.size)
                switch edge {
                case .left, .right:
                    strandAnchor = NSPoint(x: sprite.origin.x + anchorOff, y: sprite.midY)
                case .top, .bottom:
                    strandAnchor = NSPoint(x: sprite.midX, y: sprite.origin.y + anchorOff)
                }
                return
            }
            strandDetached = true
            strandAnchor = nil
            appState?.perception.detach(reason: .draggedAway)
        }
    }

    /// Sprite frame in screen coordinates (attach geometry works
    /// on the sprite, not the taller menu panel).
    func spriteScreenFrame(panel: NSPanel,
                                   origin: NSPoint? = nil) -> PetRect {
        let frame = spriteFrame()
        let panelOrigin = origin ?? panel.frame.origin
        return PetRect(
            origin: PetPoint(x: panelOrigin.x + frame.origin.x,
                             y: panelOrigin.y + frame.origin.y),
            size: PetSize(width: Double(Self.spriteWidth),
                          height: Double(Self.spriteHeight)))
    }

    func panelOrigin(forSpriteOrigin origin: PetPoint) -> NSPoint {
        NSPoint(x: origin.x - Double((Self.panelWidth - Self.spriteWidth) / 2),
                y: origin.y - Double(Self.spriteBottomPadding))
    }

    /// Release after a drag: a fast flick throws the pet (gravity, bounce,
    /// landing squash); a gentle placement stays where it was put.
    func endDrag() {
        isDragging = false
        guard let panel else {
            dragSpring = nil
            dragTargetOrigin = nil
            return
        }
        // Where the cursor meant to put the pet. The panel trails it
        // on the drag spring (up to ~0.1s of travel), so snap/place
        // decisions use the target; only a throw starts from the
        // panel's actual position, where the body visibly is.
        let intendedOrigin = dragTargetOrigin ?? panel.frame.origin
        let speed = hypot(dragVelocity.x, dragVelocity.y)
        physics.position = PetPoint(x: panel.frame.origin.x,
                                    y: panel.frame.origin.y)
        if speed > 520 {
            // Thrown away from the window = detach (explicit).
            reopenChatAfterDropOnWindow = false
            appState?.perception.detach(reason: .draggedAway)
            appState?.perception.clearPreview()
            let capped = PetPoint(
                x: min(max(dragVelocity.x, -1600), 1600),
                y: min(max(dragVelocity.y, -1200), 1500))
            physics.throwWith(velocity: capped)
            machine.beginThrow()
        } else if let appState,
                  !strandDetached,
                  let slidePlacement = appState.perception.repositionAlongCurrentEdge(
                      spriteFrame: spriteScreenFrame(panel: panel, origin: intendedOrigin),
                      screens: petScreens()) {
            // Smoothly slid along the same attached edge: update ratio in place.
            peekActive = false
            let rawOrigin = panelOrigin(forSpriteOrigin: slidePlacement.spriteOrigin)
            let origin = NSPoint(x: rawOrigin.x.rounded(), y: rawOrigin.y.rounded())
            latchFrom = panel.frame.origin
            latchTo = origin
            latchStart = Date()
            physics.position = PetPoint(x: origin.x, y: origin.y)
            physics.velocity = .zero
            physics.isResting = true
            machine.landed()
            saveCurrentOrigin()
            if chatOpen {
                recallPetToChatSeat()
            } else {
                scheduleReopenChatAfterDropIfNeeded(appState: appState)
            }
        } else if let appState,
                  let snap = appState.perception.previewSnap(
                      spriteFrame: spriteScreenFrame(panel: panel,
                                                     origin: intendedOrigin),
                      ownPID: ProcessInfo.processInfo.processIdentifier,
                      screens: petScreens(),
                      force: true) {
            // Released near a window edge: snap + bind context.
            // The binding (not the geometry) is the point — see
            // blueprint §2.9. Follow mode takes over from here.
            peekActive = false
            let rawOrigin = panelOrigin(forSpriteOrigin: snap.placement.spriteOrigin)
            let origin = NSPoint(x: rawOrigin.x.rounded(), y: rawOrigin.y.rounded())
            // Latch: slide from the release point into the edge with
            // an overshoot ease — it grabs on, not teleports.
            latchFrom = panel.frame.origin
            latchTo = origin
            latchStart = Date()
            physics.position = PetPoint(x: origin.x, y: origin.y)
            physics.velocity = .zero
            physics.isResting = true
            machine.landed()
            appState.perception.attach(placement: snap.placement,
                                       candidate: snap.candidate)
            saveCurrentOrigin()
            if chatOpen {
                handleAttachChangedWhileChatOpen(appState: appState)
            } else {
                scheduleReopenChatAfterDropIfNeeded(appState: appState)
            }
        } else {
            // Gentle placement away from any edge: free state
            // (detaching first if it was bound), clamped so
            // dragging off-screen never loses the pet.
            reopenChatAfterDropOnWindow = false
            appState?.perception.detach(reason: .draggedAway)
            appState?.perception.clearPreview()
            var clamped = clampedOrigin(intendedOrigin)
            // Set down on a window top: it stands there.
            if let appState {
                let feetX = Double(clamped.x) + Double(Self.panelWidth) / 2
                let feetY = Double(clamped.y) + Self.feetOffset
                let platforms = appState.perception.windowPlatforms(
                    ownPID: ProcessInfo.processInfo.processIdentifier)
                if let platform = platforms.first(where: {
                    feetX > $0.frame.minX + 4 && feetX < $0.frame.maxX - 4
                        && abs(feetY - $0.frame.maxY) < 26
                }) {
                    standingPlatform = platform
                    clamped.y = CGFloat(platform.frame.maxY - Self.feetOffset)
                }
            }
            if clamped != panel.frame.origin {
                // Settle onto the spot the cursor chose instead of
                // freezing wherever the spring had trailed to.
                latchFrom = panel.frame.origin
                latchTo = clamped
                latchStart = Date()
            }
            physics.position = PetPoint(x: clamped.x, y: clamped.y)
            physics.velocity = .zero
            physics.isResting = true
            machine.landed()
            saveCurrentOrigin()
        }
        dragSpring = nil
        dragTargetOrigin = nil
        dragSpringTarget = nil
        strandAnchor = nil
        motion.strandLengths = []
        motion.behaviour = machine.state
        ensureTickRate()
    }

    func requestConfirmStop() {
        confirmStop = true
        confirmStopTask?.cancel()
        confirmStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ConfirmStopPolicy.timeout))
            guard !Task.isCancelled else { return }
            self?.clearConfirmStop()
        }
    }

    func clearConfirmStop() {
        confirmStopTask?.cancel()
        confirmStopTask = nil
        if confirmStop { confirmStop = false }
    }

    func reactToDrop() {
        motion.dropCount += 1
        machine.react()
        motion.behaviour = machine.state
        ensureTickRate()
    }

    private func scheduleReopenChatAfterDropIfNeeded(appState: AppState) {
        guard reopenChatAfterDropOnWindow else { return }
        reopenChatAfterDropOnWindow = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak appState] in
            guard let self, let appState,
                  appState.perception.isAttached,
                  !self.chatOpen else { return }
            self.openChat(appState: appState)
        }
    }
}
