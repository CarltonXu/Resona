import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Auxiliary panel (bubble / chip; menu is native NSMenu)

    func makeAuxPanel(appState: AppState) {
        let size = NSSize(width: auxSize.width, height: auxSize.height)
        let panel = PetUnconstrainedPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.level = .floating
        panel.collectionBehavior = Self.collectionBehavior(
            joinsAllSpaces: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.minSize = size
        panel.maxSize = size
        let hosting = PetAuxHostingView(
            rootView: PetAuxContainerView(
                controller: self, settings: appState.settings,
                perception: appState.perception,
                voice: appState.voice)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.intelligence))
        // Same crash-avoidance contract as the pet panel: fixed
        // size, no SwiftUI size negotiation, autoresizing only.
        // Size changes happen only on chip/bubble transitions,
        // to another fixed size from PetAuxContentSize.
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        auxPanel = panel
    }

    func makeBorderPanel() {
        let panel = PetUnconstrainedPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        // Ordinary level, target's Space only: the border is
        // ordered immediately above the attached window, never
        // floated over everything (applyPanelLevels).
        panel.level = .normal
        panel.collectionBehavior = Self.collectionBehavior(
            joinsAllSpaces: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        let view = AttachBorderView(frame: panel.contentRect(
            forFrameRect: panel.frame))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        borderPanel = panel
        borderView = view
    }

    /// Decide what the aux panel shows, size it from the fixed
    /// layout table, and place it fully on-screen without
    /// covering the pet. Runs on the tick so it follows the pet
    /// (drag preview, attached follow, screen changes).
    func updateAuxPanel(appState: AppState, panel: NSPanel) {
        // Suspended: leave the chip/bubble exactly as it was on
        // the target's Space; switch-back re-places it.
        guard !appState.perception.attachedOffSpace,
              !appState.perception.followHeld,
              let auxPanel else { return }
        let perception = appState.perception
        let kind: PetAuxKind
        let contentSize: PetSize
        if perception.previewLabel != nil {
            kind = .chipPreview
            contentSize = PetAuxContentSize.chip
        } else if appState.voice.bubbleText != nil {
            // Voice feedback / listening waveform outranks
            // sprouts: it answers something the user just said.
            kind = .voiceBubble
            contentSize = appState.voice.isCommandListening
                ? PetAuxContentSize.voiceListening
                : PetAuxContentSize.bubble
        } else if perception.notice != nil {
            // Transient action notices (e.g. fill failures) show briefly over reply sprouts.
            kind = .chipNotice
            contentSize = PetAuxContentSize.chip
        } else if let suggestion
                    = appState.intelligence.replySuggestion,
                  Date().timeIntervalSince(suggestion.createdAt)
                    < ReplySproutPolicy.bubbleLifetime,
                  !replyBubbleSuppressed(appState: appState) {
            if lastReplyBubbleID != suggestion.id {
                lastReplyBubbleID = suggestion.id
                if replyBubbleExpanded { replyBubbleExpanded = false }
            }
            kind = .replyBubble
            contentSize = replyBubbleExpanded
                ? PetAuxContentSize.replyBubbleExpanded
                : PetAuxContentSize.replyBubble
        } else if let latest = appState.intelligence.liveSprouts.first,
                  dismissedSproutID != latest.id,
                  !latest.isReplySprout,
                  // The chat stream already shows this answer;
                  // no duplicate bubble beside it.
                  !appState.intelligence.petChatOpen {
            kind = .bubble
            contentSize = PetAuxContentSize.bubble
        } else if perception.isAttached && !chatOpen {
            kind = .chipWatching
            contentSize = PetAuxContentSize.chip
        } else {
            kind = .none
            contentSize = PetAuxContentSize.chip
        }
        let kindChanged = auxKind != kind
        if kindChanged { auxKind = kind }
        guard kind != .none else {
            if auxPanel.isVisible {
                auxPanel.orderOut(nil)
                if kindChanged { applyPanelLevels(appState: appState) }
            }
            return
        }
        let sprite = spriteScreenFrame(panel: panel)
        let screens = NSScreen.screens.map { $0.visibleFrame.petRect }
        let avoiding = (chatOpen && chatPanel?.isVisible == true)
            ? chatPanel?.frame.petRect : nil
        let placement = PetAuxGeometry.place(
            contentSize: contentSize, sprite: sprite,
            screens: screens, avoiding: avoiding)
        let size = CGSize(width: placement.frame.size.width,
                          height: placement.frame.size.height)
        if auxSize != size { auxSize = size }
        if auxScrollable != placement.scrollable {
            auxScrollable = placement.scrollable
        }
        let frame = NSRect(
            x: placement.frame.origin.x.rounded(),
            y: placement.frame.origin.y.rounded(),
            width: size.width.rounded(),
            height: size.height.rounded())
        let auxMoved = abs(auxPanel.frame.origin.x - frame.origin.x) > 0.5
            || abs(auxPanel.frame.origin.y - frame.origin.y) > 0.5
            || abs(auxPanel.frame.size.width - frame.size.width) > 0.5
            || abs(auxPanel.frame.size.height - frame.size.height) > 0.5
        if auxMoved {
            auxPanel.minSize = frame.size
            auxPanel.maxSize = frame.size
            auxPanel.setFrame(frame, display: false)
            auxPanel.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        }
        // Chips are read-only indicators except when watching
        // needs a missing permission action button.
        let clickThrough = kind == .chipPreview || kind == .chipNotice
            || (kind == .chipWatching
                && perception.screenCaptureAuthorized
                && perception.accessibilityTrusted)
        if auxPanel.ignoresMouseEvents != clickThrough {
            auxPanel.ignoresMouseEvents = clickThrough
        }
        let wasVisible = auxPanel.isVisible
        if kindChanged || !wasVisible {
            applyPanelLevels(appState: appState)
        }
        if !wasVisible || (kindChanged && perception.isAttached) {
            if auxIsStacked(kind: kind,
                            attached: perception.isAttached) {
                if !wasVisible {
                    auxPanel.orderFront(nil)
                }
                if let anchor = auxStackAnchorWindowNumber(appState: appState) {
                    auxPanel.order(.above, relativeTo: anchor)
                }
                stackCheckForced = true
            } else if !wasVisible {
                auxPanel.orderFrontRegardless()
            }
        }
    }

    /// Recording or quiet mode: the reply sprout is recorded
    /// but never bubbles (Carlton's restraint rule).
    private func replyBubbleSuppressed(appState: AppState) -> Bool {
        appState.session.isActive || appState.session.isFinalizing
            || PetActivityLevel.from(
                rawValue: appState.settings.petActivityLevel)
                == .quiet
    }

    func menuFlags(appState: AppState) -> PetMenuFlags {
        PetMenuFlags(
            isActive: appState.session.isActive,
            isPaused: appState.session.isPaused,
            isFinalizing: appState.session.isFinalizing,
            whisperAvailable: appState.setup.hasMicrophoneDevice
                && appState.intelligence.isConfigured,
            whisperListening: appState.session.isWhisperListening,
            isVideoWatching: appState.videoWatch.phase == .watching,
            isVideoAnalyzing: appState.videoWatch.phase == .analyzing,
            isBrowserTarget: appState.perception.attached.map {
                BrowserWatchTargetPolicy.isBrowserOrVideoHost(
                    appName: $0.appName, bundleID: $0.bundleID)
            } ?? false,
            hasMicrophone: appState.setup.hasMicrophoneDevice,
            canImport: appState.setup.engineReady
                && !appState.session.isImportingMedia,
            attached: appState.perception.isAttached,
            permissionNeeded: !appState.perception.screenCaptureAuthorized
                || !appState.perception.accessibilityTrusted,
            continuousWatching: appState.perception.continuousWatchingEnabled,
            watchingPaused: appState.perception.watchingPaused,
            ocrRunning: appState.perception.isOCRRunning,
            canViewScreenRecord: appState.hasScreenRecordToView,
            replySprout: appState.settings.replySproutEnabled,
            // Openable even while an answer is running — the
            // stream shows the thinking row; send disables.
            askPetAvailable: appState.intelligence.isConfigured,
            outfitChoice: PetOutfitChoice.from(
                rawValue: appState.settings.petOutfitChoice),
            activityLevel: PetActivityLevel.from(
                rawValue: appState.settings.petActivityLevel),
            wakeEnabled: appState.settings.petWakeEnabled,
            speechEnabled: appState.settings.petSpeechEnabled)
    }

    /// Flowing border on the attached window's four edges.
    /// Click-through, below the pet, gone on detach/hide.
    func updateBorderPanel(appState: AppState) {
        // Suspended: border waits on the target's Space with
        // its frozen frame; never order it in here.
        // Held by the frame gate (Mission Control /
        // transition): the border frame is already the stable
        // one; never move or order it in against a thumbnail.
        guard !appState.perception.attachedOffSpace,
              !appState.perception.followHeld,
              let borderPanel, let borderView else { return }
        guard appState.perception.isAttached,
              let windowFrame = appState.perception.attachedWindowFrame
        else {
            // Peel hold: ink runs back to the grip (0.32 s)
            // before the panel goes (Tako peel).
            if Date() >= borderPeelUntil,
               borderPanel.isVisible {
                borderPanel.orderOut(nil)
            }
            return
        }
        let perception = appState.perception
        borderView.setMode(
            perception.watchingPaused
                || !perception.screenCaptureAuthorized ? .paused
            : perception.isOCRRunning
                || appState.session.isRecording
                || appState.desktopAutomation.isRunning
                || appState.videoWatch.isActive ? .active
            : .watching)
        // 16 pt margin: ink band swell/drips live outside
        // the window edge (Tako Enchant margin). When welded
        // chat is open beside an attached window, union both
        // frames into one perimeter (Tako Enchant.outline).
        var outlineRect = NSRect(
            x: windowFrame.origin.x,
            y: windowFrame.origin.y,
            width: windowFrame.size.width,
            height: windowFrame.size.height
        )
        if chatOpen, let chatPanel, chatPanel.isVisible, chatUserOffset == nil {
            outlineRect = outlineRect.union(chatPanel.frame)
        }
        let screens = NSScreen.screens
        let borderLayout = AttachBorderGeometry.layout(
            outlineRect: outlineRect.petRect,
            screens: screens.map { $0.frame.petRect },
            visibleScreens: screens.map { $0.visibleFrame.petRect })
        let frame = NSRect(
            x: borderLayout.panelFrame.minX.rounded(),
            y: borderLayout.panelFrame.minY.rounded(),
            width: borderLayout.panelFrame.size.width.rounded(),
            height: borderLayout.panelFrame.size.height.rounded())
        let localWindowRect = CGRect(
            x: borderLayout.windowRectInPanel.minX,
            y: borderLayout.windowRectInPanel.minY,
            width: borderLayout.windowRectInPanel.size.width,
            height: borderLayout.windowRectInPanel.size.height)
        let nextScreenID = screenID(for: frame)
        let crossedScreen = lastBorderScreenNumber != nextScreenID
        let wasVisible = borderPanel.isVisible
        let borderMoved = abs(borderPanel.frame.origin.x - frame.origin.x) > 0.5
            || abs(borderPanel.frame.origin.y - frame.origin.y) > 0.5
            || abs(borderPanel.frame.size.width - frame.size.width) > 0.5
            || abs(borderPanel.frame.size.height - frame.size.height) > 0.5

        // Same-frame follow: exact frame, implicit layer animations
        // disabled (Tako Enchant.sync), so the border never trails
        // and flushes cleanly onto screen-edge / multi-monitor seams.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if borderMoved {
            borderPanel.setFrame(frame, display: true)
            borderView.frame = NSRect(origin: .zero, size: frame.size)
        }
        borderView.configureGeometry(
            windowRect: localWindowRect,
            inwardEdges: borderLayout.inwardEdges)
        CATransaction.commit()

        if !wasVisible {
            lastBorderScreenNumber = nextScreenID
            borderPanel.orderFront(nil)
            if let targetID = perception.attachedWindowIDValue {
                borderPanel.order(.above, relativeTo: Int(targetID))
            }
            borderView.refreshAnimation()
            stackCheckForced = true
        } else if crossedScreen {
            lastBorderScreenNumber = nextScreenID
            stackCheckForced = true
        }
    }
}
