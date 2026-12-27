import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Native right-click menu (PetNativeMenu model)
    //
    // Grouped NSMenu: session first, attached-window group,
    // wardrobe/activity checked submenus, long explanations in
    // the details submenu / tooltips. AppKit places it fully
    // on-screen at any edge, appearance follows the system,
    // and the memo shortcut shows natively (⌥Space).

    func makePetMenu() -> NSMenu? {
        guard let appState else { return nil }
        appState.perception.refreshPermissions()
        let menu = NSMenu()
        menu.delegate = self
        for entry in PetNativeMenu.entries(
            flags: menuFlags(appState: appState)) {
            menu.addItem(menuItem(for: entry, appState: appState))
        }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        // Dismissing the confirm menu = keep recording.
        if confirmStop { clearConfirmStop() }
    }

    private func menuItem(for entry: PetMenuEntry,
                          appState: AppState) -> NSMenuItem {
        switch entry.kind {
        case .separator:
            return .separator()
        case .submenu(let children):
            let item = NSMenuItem(
                title: menuTitle(for: entry.id!, appState: appState),
                action: nil, keyEquivalent: "")
            item.image = menuIcon(for: entry.id!, appState: appState)
            let submenu = NSMenu()
            if entry.id == .switchWindow {
                populateQuickAttachSubmenu(submenu, appState: appState, focusTarget: true)
            } else {
                for child in children {
                    submenu.addItem(menuItem(for: child,
                                             appState: appState))
                }
            }
            item.submenu = submenu
            return item
        case .item:
            let id = entry.id!
            let item = NSMenuItem(
                title: menuTitle(for: id, appState: appState),
                action: entry.enabled
                    ? #selector(petMenuAction(_:)) : nil,
                keyEquivalent: id == .startMemo ? " " : "")
            if id == .startMemo {
                item.keyEquivalentModifierMask = [.option]
            }
            item.target = self
            item.representedObject = id.rawValue
            item.isEnabled = entry.enabled
            item.state = entry.checked ? .on : .off
            item.image = menuIcon(for: id, appState: appState)
            item.toolTip = menuToolTip(for: id, appState: appState)
            return item
        }
    }

    private func menuTitle(for id: PetMenuItemID,
                           appState: AppState) -> String {
        let l = appState.settings.l10n
        let perception = appState.perception
        switch id {
        case .sessionStatus:
            let state = appState.session.isPaused
                ? l.t("session.paused") : l.t("session.recording")
            return "\(state) · \(appState.session.elapsedLabel)"
        case .pauseResumeSession:
            return appState.session.isPaused
                ? l.t("session.resume") : l.t("session.pause")
        case .stopSession:
            return l.t("pet.confirmStopYes")
        case .whisper:
            return appState.session.isWhisperListening
                ? l.t("copilot.listening") : l.t("copilot.whisper")
        case .startMeeting:
            return l.t("session.startMeeting")
        case .startMemo:
            return l.t("pet.menuStartMemo")
        case .importMedia:
            return l.t("import.button")
        case .watchingHeader:
            return watchStatusTitle(appState: appState)
        case .askPet:
            return l.tf("askPet.menu", appState.voice.petName)
        case .watchVideo:
            switch appState.videoWatch.phase {
            case .watching: return l.t("videoWatch.menuStop")
            case .analyzing: return l.t("videoWatch.menuAnalyzing")
            default: return l.t("videoWatch.menuStart")
            }
        case .viewScreenRecord:
            return l.t("attach.viewRecord")
        case .perceptionDetails:
            return l.t("attach.details")
        case .detailSummary:
            if let summary = perception.latestScreenSummary,
               let at = perception.latestScreenTextAt {
                let sourceTag: String
                switch perception.lastCaptureSource {
                case .ax: sourceTag = "[\(l.t("attach.sourceAX"))] "
                case .ocr: sourceTag = "[\(l.t("attach.sourceOCR"))] "
                case .none: sourceTag = ""
                }
                return sourceTag + l.tf("attach.summaryAt",
                            Self.timeLabel(at),
                            Self.truncated(summary, limit: 68))
            }
            return l.t("attach.screenSummaryEmpty")
        case .detailPrivacy:
            return l.tf("attach.privacyContinuous",
                        appState.settings.screenTextToLLMEnabled
                            ? l.t("attach.llmOn")
                            : l.t("attach.llmOff"))
        case .detailPermissionHint:
            if !perception.screenCaptureAuthorized {
                return l.t("attach.permissionHint")
            }
            return l.t("attach.permissionAccessibilityHint")
        case .detailReplyHint:
            if !appState.settings.screenTextToLLMEnabled {
                return l.t("reply.gateOffHint")
            }
            if appState.settings.replySproutEnabled && !appState.intelligence.isConfigured {
                return l.t("reply.aiOffHint")
            }
            return appState.settings.replySproutEnabled
                ? l.t("reply.onHint") : l.t("reply.offHint")
        case .replySproutToggle:
            return l.t("reply.toggle")
        case .pauseResumeWatching:
            return perception.watchingPaused
                ? l.t("attach.resumeWatching")
                : l.t("attach.pauseWatching")
        case .lookOnce:
            return perception.isOCRRunning
                ? l.t("attach.ocrRunning") : l.t("attach.ocr")
        case .continuousToggle:
            return l.t("attach.continuous")
        case .openPermissionSettings:
            if !perception.screenCaptureAuthorized {
                return l.t("attach.permissionOpen")
            }
            return l.t("attach.permissionAccessibilityOpen")
        case .restartApp:
            return l.t("attach.permissionRestart")
        case .detach:
            return l.t("attach.detachShort")
        case .attachHint:
            return l.tf("attach.hintWithShortcut",
                        appState.settings.petSummonHotKeyTokens.joined())
        case .switchWindow:
            return l.t("pet.switchWindowMenu")
        case .recallPet:
            return l.t("pet.recallMenu")
        case .outfit:
            return l.t("pet.outfit")
        case .outfitOccasions:
            return l.t("pet.outfitOccasions")
        case .outfitCorgi:
            return l.t("pet.outfitCorgi")
        case .outfitWhale:
            return l.t("pet.outfitWhale")
        case .outfitNone:
            return l.t("pet.outfitNone")
        case .activity:
            return l.t("pet.activity")
        case .activityQuiet:
            return l.t("pet.activityQuietShort")
        case .activityLively:
            return l.t("pet.activityLivelyShort")
        case .voiceTalk:
            return l.tf("voice.menuTalk", appState.voice.petName)
        case .wakeToggle:
            let name = appState.voice.petName
            return l.tf("voice.menuWake", name, name)
        case .speechToggle:
            return l.t("voice.menuSpeech")
        case .openMain:
            return l.t("pet.openMain")
        }
    }

    /// Real progress, never a bare "马上就来": what state the
    /// eye is in, since when / last updated when, how much it
    /// has recorded under this attachment.
    private func watchStatusTitle(appState: AppState) -> String {
        let l = appState.settings.l10n
        let label = Self.truncated(
            appState.perception.attached?.sourceLabel ?? "",
            limit: 34)
        switch appState.perception.watchStatus {
        case .notAttached:
            return label
        case .paused:
            return l.tf("attach.statusPaused", label)
        case .unauthorized:
            return l.tf("attach.statusUnauthorized", label)
        case .waitingFirstFrame(let since):
            return l.tf("attach.statusWaiting", label,
                        Self.timeLabel(since))
        case .noTextYet(let frames, let lastAttempt):
            return l.tf("attach.statusNoText", label, frames,
                        Self.timeLabel(lastAttempt))
        case .seen(_, let updatedAt, let entries):
            if entries > 0 {
                return l.tf("attach.statusSeenEntries", label,
                            Self.timeLabel(updatedAt), entries)
            }
            return l.tf("attach.statusSeen", label,
                        Self.timeLabel(updatedAt))
        case .failed(let lastAttempt):
            return l.tf("attach.statusFailed", label,
                        Self.timeLabel(lastAttempt))
        }
    }

    private static let statusTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static func timeLabel(_ date: Date) -> String {
        statusTimeFormatter.string(from: date)
    }

    private static func truncated(_ text: String,
                                  limit: Int) -> String {
        text.count <= limit
            ? text : String(text.prefix(limit)) + "…"
    }

    private func menuIcon(for id: PetMenuItemID,
                          appState: AppState) -> NSImage? {
        let symbol: String?
        switch id {
        case .sessionStatus: symbol = "record.circle"
        case .pauseResumeSession:
            symbol = appState.session.isPaused
                ? "play.fill" : "pause.fill"
        case .stopSession: symbol = "stop.fill"
        case .whisper: symbol = "sparkles"
        case .startMeeting: symbol = "mic.fill"
        case .startMemo: symbol = "waveform.badge.mic"
        case .importMedia: symbol = "square.and.arrow.down"
        case .watchingHeader: symbol = "eye.fill"
        case .askPet: symbol = "bubble.left.and.text.bubble.right"
        case .watchVideo:
            symbol = appState.videoWatch.phase == .watching
                ? "stop.circle.fill" : "play.rectangle.fill"
        case .viewScreenRecord: symbol = "doc.text.magnifyingglass"
        case .perceptionDetails: symbol = "info.circle"
        case .detailSummary, .detailPrivacy,
             .detailPermissionHint, .detailReplyHint, .attachHint:
            symbol = nil
        case .pauseResumeWatching:
            symbol = appState.perception.watchingPaused
                ? "eye.fill" : "eye.slash.fill"
        case .lookOnce: symbol = "text.viewfinder"
        case .continuousToggle: symbol = "eye.fill"
        case .replySproutToggle: symbol = "text.bubble"
        case .openPermissionSettings: symbol = "lock.shield"
        case .restartApp: symbol = "arrow.clockwise"
        case .detach: symbol = "pin.slash"
        case .switchWindow: symbol = "macwindow.on.rectangle"
        case .recallPet: symbol = "location.viewfinder"
        case .outfit: symbol = "tshirt"
        case .outfitOccasions: symbol = "calendar"
        case .outfitCorgi: symbol = "dog.fill"
        case .outfitWhale: symbol = "fish.fill"
        case .outfitNone: symbol = "circle.slash"
        case .activity: symbol = "figure.walk"
        case .activityQuiet: symbol = "moon.zzz"
        case .activityLively: symbol = "hare.fill"
        case .voiceTalk: symbol = "mic.fill"
        case .wakeToggle: symbol = "ear.fill"
        case .speechToggle: symbol = "speaker.wave.2.fill"
        case .openMain: symbol = "macwindow"
        }
        guard let symbol else { return nil }
        return NSImage(systemSymbolName: symbol,
                       accessibilityDescription: nil)
    }

    private func menuToolTip(for id: PetMenuItemID,
                             appState: AppState) -> String? {
        let l = appState.settings.l10n
        switch id {
        case .watchingHeader, .viewScreenRecord:
            return l.t("attach.recordWhere")
        case .detach:
            return l.t("attach.detach")
        case .attachHint:
            return l.t("attach.hint")
        case .outfitOccasions:
            return l.t("pet.outfitHint")
        case .activityQuiet:
            return l.t("pet.activityQuiet")
        case .activityLively:
            return l.t("pet.activityLively")
        case .continuousToggle:
            return l.t("settings.screenTextPrivacy")
        case .wakeToggle:
            return l.t("voice.privacy")
        case .replySproutToggle:
            return l.t("reply.toggleHint")
        default:
            return nil
        }
    }

    @objc private func petMenuAction(_ sender: NSMenuItem) {
        guard let appState,
              let raw = sender.representedObject as? String,
              let id = PetMenuItemID(rawValue: raw) else { return }
        let session = appState.session
        let perception = appState.perception
        switch id {
        case .pauseResumeSession:
            session.togglePause()
        case .stopSession:
            session.stop()
        case .whisper:
            session.toggleWhisperCopilot()
        case .startMeeting:
            session.toggle()
        case .startMemo:
            session.toggleMemo()
        case .importMedia:
            openMainWindow()
            session.chooseAndImportMedia()
        case .askPet:
            toggleChat(appState: appState)
        case .watchVideo:
            appState.videoWatch.toggleVideoWatch()
            if !chatOpen {
                openChat(appState: appState)
            }
        case .viewScreenRecord:
            // Window first, selection after: the user sees the
            // main window immediately, content swaps in place.
            openMainWindow()
            appState.openScreenRecord()
        case .pauseResumeWatching:
            if perception.watchingPaused {
                perception.resumeWatching()
            } else {
                perception.pauseWatching()
            }
        case .lookOnce:
            perception.captureScreenText()
        case .continuousToggle:
            perception.setContinuousWatchingEnabled(
                !perception.continuousWatchingEnabled)
        case .replySproutToggle:
            appState.settings.replySproutEnabled.toggle()
            appState.intelligence.replySproutSettingChanged()
        case .openPermissionSettings:
            perception.requestMissingPermission()
        case .restartApp:
            restartApp()
        case .detach:
            perception.detach(reason: .manual)
        case .recallPet:
            recallPetToUser(appState: appState, nearMainWindow: true)
        case .outfitOccasions:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.occasions.rawValue
        case .outfitCorgi:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.corgi.rawValue
        case .outfitWhale:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.whale.rawValue
        case .outfitNone:
            appState.settings.petOutfitChoice =
                PetOutfitChoice.none.rawValue
        case .activityQuiet:
            appState.settings.petActivityLevel =
                PetActivityLevel.quiet.rawValue
        case .activityLively:
            appState.settings.petActivityLevel =
                PetActivityLevel.lively.rawValue
        case .voiceTalk:
            appState.voice.beginVoiceInput()
        case .wakeToggle:
            appState.settings.petWakeEnabled.toggle()
        case .speechToggle:
            appState.settings.petSpeechEnabled.toggle()
        case .openMain:
            openMainWindow()
        case .sessionStatus, .watchingHeader, .perceptionDetails,
             .detailSummary, .detailPrivacy, .detailPermissionHint,
             .detailReplyHint,
             .attachHint, .switchWindow, .outfit, .activity:
            break
        }
    }

    /// Confirm-stop as a native menu at the pet (double-click
    /// during recording). AppKit constrains it on-screen; the
    /// stop action re-checks confirmStop so a menu left open
    /// past the timeout cannot stop a later recording.
    func showConfirmStopMenu() {
        guard let appState, let catcherView else { return }
        let l = appState.settings.l10n
        let menu = NSMenu()
        menu.delegate = self
        let title = NSMenuItem(title: l.t("pet.confirmStop"),
                               action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        let stop = NSMenuItem(
            title: l.t("pet.confirmStopYes"),
            action: #selector(confirmStopAction(_:)),
            keyEquivalent: "")
        stop.target = self
        stop.image = NSImage(systemSymbolName: "stop.fill",
                             accessibilityDescription: nil)
        menu.addItem(stop)
        let keep = NSMenuItem(
            title: l.t("pet.confirmStopNo"),
            action: #selector(confirmKeepAction(_:)),
            keyEquivalent: "")
        keep.target = self
        keep.image = NSImage(systemSymbolName: "record.circle",
                             accessibilityDescription: nil)
        menu.addItem(keep)
        menu.popUp(positioning: nil,
                   at: NSPoint(x: catcherView.bounds.midX,
                               y: catcherView.bounds.midY),
                   in: catcherView)
    }

    @objc private func confirmStopAction(_ sender: NSMenuItem) {
        guard confirmStop else { return }
        clearConfirmStop()
        appState?.session.stop()
    }

    @objc private func confirmKeepAction(_ sender: NSMenuItem) {
        clearConfirmStop()
    }
}
