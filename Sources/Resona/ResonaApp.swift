import SwiftUI

@main
struct ResonaApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("Resona") {
            MainView(setup: appState.setup)
                .environmentObject(appState)
                .environmentObject(appState.session)
                .environmentObject(appState.settings)
                .environmentObject(appState.voiceprints)
                .environmentObject(appState.library)
                .environmentObject(appState.intelligence)
                .preferredColorScheme(colorScheme)
                .onAppear {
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
