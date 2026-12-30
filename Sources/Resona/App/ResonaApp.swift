import SwiftUI

@main
struct ResonaApp: App {
    @NSApplicationDelegateAdaptor(ResonaAppDelegate.self)
    private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        // Singular Window scene (not WindowGroup): the main
        // window is a singleton — Cmd-N / openWindow(id:) /
        // Dock reopen all reuse the one window instead of
        // minting duplicates (Carlton, 2026-12-25).
        Window("Resona", id: "main") {
            MainView(setup: appState.setup)
                .background(OpenMainWindowCapturer(appState: appState))
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.voiceprints)
                .environmentObject(appState.library)
                .environmentObject(appState.intelligence)
                .preferredColorScheme(colorScheme)
                .onAppear {
                    appDelegate.attach(appState: appState)
                    appState.overlay.bind(appState: appState)
                    appState.pet.updateVisibility(appState: appState)
                }
                .onChange(of: appState.settings.showOctopusPet) {
                    appState.pet.updateVisibility(appState: appState)
                }
                .onChange(of: appState.settings.hasCompletedOnboarding) {
                    appState.pet.updateVisibility(appState: appState)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    appState.refreshRuntimeStatesOnActivate()
                }
        }
        .windowToolbarStyle(.unifiedCompact)

        Window(appState.settings.l10n.t("menu.settings"), id: "settings") {
            SettingsView(settings: appState.settings, updater: appState.updater, setup: appState.setup)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.voiceprints)
                .environmentObject(appState.library)
                .environmentObject(appState.intelligence)
        }
        .defaultSize(width: 880, height: 680)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(appState.settings.l10n.t("menu.settings")) {
                    appState.openSettingsWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: appState.settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

}

/// Captures SwiftUI's openWindow so non-view code (pet menu,
/// Dock reopen) can recreate the main window after close.
private struct OpenMainWindowCapturer: View {
    @Environment(\.openWindow) private var openWindow
    let appState: AppState
    var body: some View {
        Color.clear.onAppear {
            appState.openMainWindowAction = { openWindow(id: "main") }
            appState.openSettingsAction = {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "settings")
            }
        }
    }
}

/// Dock-icon click / reopen: order the main window front
/// immediately instead of SwiftUI's default recreation path,
/// which waited on scene restoration (seconds, with the pet
/// panels counting as "visible windows" so nothing came
/// forward at all).
final class ResonaAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    private var statusBarController: MenuBarStatusController?

    @MainActor
    func attach(appState: AppState) {
        self.appState = appState
        let controller = statusBarController ?? MenuBarStatusController()
        statusBarController = controller
        controller.installIfNeeded(appState: appState)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = BrandLogoRenderer.dockIconImage(pixelSize: 512)
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        appState?.pet.openMainWindow()
        if let appState {
            if NSEvent.modifierFlags.contains(.option) {
                appState.pet.recallPetToUser(appState: appState, nearMainWindow: true)
            } else if !appState.perception.isAttached && appState.settings.showOctopusPet {
                appState.pet.reclampToScreens()
                appState.pet.panel?.orderFrontRegardless()
            }
        }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let appState else { return nil }
        return appState.pet.buildDockMenu(appState: appState)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session = appState?.session else { return .terminateNow }
        let busyStopping = session.isFinalizing || session.state == .stopping
        let busyImporting = session.isImportingMedia
        guard busyStopping || busyImporting else { return .terminateNow }
        // Cancel any in-flight media import cleanly and allow up to 12s
        // for ASR drain + audio checkpoint/mic merge before terminating.
        if busyImporting {
            session.cancelMediaImport()
        }
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(busyStopping ? 12.0 : 2.5)
            while (session.isFinalizing || session.state == .stopping || session.isImportingMedia)
                    && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(80))
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard Thread.isMainThread else { return }
        appState?.pet.makeRoom.moveBack()
    }
}
