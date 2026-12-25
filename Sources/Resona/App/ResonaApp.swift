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
                    appDelegate.appState = appState
                    appState.overlay.bind(appState: appState)
                    appState.pet.updateVisibility(appState: appState)
                }
                .onChange(of: appState.settings.showOctopusPet) {
                    appState.pet.updateVisibility(appState: appState)
                }
                .onChange(of: appState.settings.hasCompletedOnboarding) {
                    appState.pet.updateVisibility(appState: appState)
                }
        }
        .windowToolbarStyle(.unifiedCompact)

        MenuBarExtra {
            MenuBarContentView(appState: appState, session: appState.session)
        } label: {
            MenuBarLabelView(session: appState.session)
        }

        Settings {
            SettingsView(settings: appState.settings, updater: appState.updater, setup: appState.setup)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.voiceprints)
                .environmentObject(appState.library)
                .environmentObject(appState.intelligence)
        }
        .windowResizability(.contentMinSize)
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: appState.settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

}

/// Menu-bar menu: observes the session store directly so start/stop
/// labels and disabled states track the state machine without
/// AppState forwarding (blueprint §2.6/§5.3 slice 6).
private struct MenuBarContentView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var session: SessionStore

    private var l: L10n { appState.settings.l10n }

    var body: some View {
        Button(session.isActive && session.currentKind == .meeting
               ? l.t("session.stopMeeting") : l.t("session.startMeeting")) {
            session.toggle()
        }
        .disabled(session.isFinalizing || (session.isActive && session.currentKind == .memo))
        Button(session.isActive && session.currentKind == .memo
               ? l.t("session.stopMemo") : l.t("session.startMemo")) {
            session.toggleMemo()
        }
        .disabled(session.isFinalizing || (session.isActive && session.currentKind == .meeting))
        if session.isActive {
            Button(session.isPaused ? l.t("menu.resume") : l.t("menu.pause")) {
                session.togglePause()
            }
        }
        Text(session.state.label(l))
        Divider()
        SettingsLink {
            Text(l.t("menu.settings"))
        }
        Button(l.t("menu.quit")) {
            NSApplication.shared.terminate(nil)
        }
    }
}

/// Menu-bar icon indicates active recording state without
/// high-frequency redraws (meter state is not observed here).
private struct MenuBarLabelView: View {
    @ObservedObject var session: SessionStore

    var body: some View {
        Image(systemName: session.isPaused ? "pause.circle.fill"
              : session.isRecording ? "waveform.circle.fill" : "captions.bubble")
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

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        appState?.pet.openMainWindow()
        return false
    }
}
