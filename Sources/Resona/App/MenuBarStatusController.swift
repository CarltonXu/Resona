import AppKit
import Combine
import Foundation

/// AppKit-native menu bar item replacing SwiftUI `MenuBarExtra`.
/// Updates its 22x18 template icon only when recording state changes and
/// populates `NSMenu` items lazily on open, avoiding SwiftUI's `MenuBarClientCore`
/// RunLoop executor checks on macOS 27.
@MainActor
final class MenuBarStatusController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var appState: AppState?
    private var stateCancellable: AnyCancellable?
    private var lastIconState: (recording: Bool, paused: Bool)?

    func installIfNeeded(appState: AppState) {
        self.appState = appState
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.toolTip = "Resona"
        item.button?.setAccessibilityLabel("Resona")

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item

        updateIcon(force: true)

        stateCancellable = appState.session.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateIcon(force: false)
            }
    }

    private func updateIcon(force: Bool) {
        guard let session = appState?.session,
              let button = statusItem?.button else { return }
        let isRecording = session.isRecording
        let isPaused = session.isPaused
        if !force,
           let last = lastIconState,
           last.recording == isRecording,
           last.paused == isPaused {
            return
        }
        lastIconState = (isRecording, isPaused)
        let image = BrandLogoRenderer.menuBarImage(
            isRecording: isRecording,
            isPaused: isPaused
        )
        button.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let appState else { return }
        let session = appState.session
        let l = appState.settings.l10n

        let isTransitioning = session.state == .starting || session.state == .stopping
        let meetingTitle: String
        if session.state == .starting && session.currentKind == .meeting {
            meetingTitle = "⏳ " + l.t("session.starting")
        } else if session.state == .stopping && session.currentKind == .meeting {
            meetingTitle = "⏹ " + l.t("session.stopping")
        } else {
            meetingTitle = (session.isActive && session.currentKind == .meeting)
                ? l.t("session.stopMeeting")
                : l.t("session.startMeeting")
        }
        let meetingItem = NSMenuItem(
            title: meetingTitle,
            action: #selector(handleToggleMeeting),
            keyEquivalent: ""
        )
        meetingItem.target = self
        meetingItem.isEnabled = !(isTransitioning || session.isFinalizing || (session.isActive && session.currentKind == .memo))
        menu.addItem(meetingItem)

        let memoTitle: String
        if session.state == .starting && session.currentKind == .memo {
            memoTitle = "⏳ " + l.t("session.starting")
        } else if session.state == .stopping && session.currentKind == .memo {
            memoTitle = "⏹ " + l.t("session.stopping")
        } else {
            memoTitle = (session.isActive && session.currentKind == .memo)
                ? l.t("session.stopMemo")
                : l.t("session.startMemo")
        }
        let memoItem = NSMenuItem(
            title: memoTitle,
            action: #selector(handleToggleMemo),
            keyEquivalent: ""
        )
        memoItem.target = self
        memoItem.isEnabled = !(isTransitioning || session.isFinalizing || (session.isActive && session.currentKind == .meeting))
        menu.addItem(memoItem)

        if session.isActive {
            let pauseItem = NSMenuItem(
                title: session.isPaused ? l.t("menu.resume") : l.t("menu.pause"),
                action: #selector(handleTogglePause),
                keyEquivalent: ""
            )
            pauseItem.target = self
            menu.addItem(pauseItem)
        }

        let statusLine = NSMenuItem(title: session.state.label(l), action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        menu.addItem(.separator())

        for item in appState.pet.buildPetQuickControlItems(appState: appState, surface: .menuBar) {
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let openMainItem = NSMenuItem(
            title: l.t("pet.openMain"),
            action: #selector(handleOpenMainWindow),
            keyEquivalent: ""
        )
        openMainItem.target = self
        menu.addItem(openMainItem)

        let settingsItem = NSMenuItem(
            title: l.t("menu.settings"),
            action: #selector(handleOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(
            title: l.t("update.checkNow"),
            action: #selector(handleCheckUpdates),
            keyEquivalent: ""
        )
        updateItem.target = self
        menu.addItem(updateItem)

        let quitItem = NSMenuItem(
            title: l.t("menu.quit"),
            action: #selector(handleQuit),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleToggleMeeting() {
        appState?.session.toggle()
    }

    @objc private func handleToggleMemo() {
        appState?.session.toggleMemo()
    }

    @objc private func handleTogglePause() {
        appState?.session.togglePause()
    }

    @objc private func handleOpenMainWindow() {
        appState?.pet.openMainWindow()
    }

    @objc private func handleOpenSettings() {
        appState?.openSettingsWindow()
    }

    @objc private func handleCheckUpdates() {
        appState?.pet.openMainWindow()
        appState?.checkForUpdates(manual: true)
        appState?.showUpdateSheet = true
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func handleQuit() {
        NSApplication.shared.terminate(nil)
    }
}
