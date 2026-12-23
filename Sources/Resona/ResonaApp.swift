import SwiftUI

@main
struct ResonaApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("Resona") {
            MainView(setup: appState.setup)
                .environmentObject(appState)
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
            Button(appState.isActive && appState.currentKind == .meeting
                   ? l.t("session.stopMeeting") : l.t("session.startMeeting")) {
                appState.toggle()
            }
            .disabled(appState.isFinalizing || (appState.isActive && appState.currentKind == .memo))
            Button(appState.isActive && appState.currentKind == .memo
                   ? l.t("session.stopMemo") : l.t("session.startMemo")) {
                appState.toggleMemo()
            }
            .disabled(appState.isFinalizing || (appState.isActive && appState.currentKind == .meeting))
            if appState.isActive {
                Button(appState.isPaused ? l.t("menu.resume") : l.t("menu.pause")) {
                    appState.togglePause()
                }
            }
            Text(appState.state.label(l))
            Divider()
            SettingsLink {
                Text(l.t("menu.settings"))
            }
            Button(l.t("menu.quit")) {
                NSApplication.shared.terminate(nil)
            }
        } label: {
            Image(systemName: menuBarSymbol)
        }

        Settings {
            SettingsView(settings: appState.settings, updater: appState.updater, setup: appState.setup)
                .environmentObject(appState)
                .environmentObject(appState.settings)
                .environmentObject(appState.voiceprints)
                .environmentObject(appState.library)
                .environmentObject(appState.intelligence)
        }
    }

    private var l: L10n { appState.settings.l10n }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: appState.settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Menu-bar icon indicates active recording state without high-frequency redraws.
    private var menuBarSymbol: String {
        if appState.isPaused { return "pause.circle.fill" }
        return appState.isRecording ? "waveform.circle.fill" : "captions.bubble"
    }

}
