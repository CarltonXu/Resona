import SwiftUI

@main
struct ResonaApp: App {
    @StateObject private var appState = AppState()
    private let overlay = SubtitleOverlayController()

    var body: some Scene {
        WindowGroup("Resona") {
            MainView()
                .environmentObject(appState)
                .preferredColorScheme(colorScheme)
                .onChange(of: appState.isActive) {
                    updateFloatingPanel()
                }
                .onChange(of: appState.settings.showOverlay) {
                    updateFloatingPanel()
                }
                .onChange(of: appState.settings.showFloatingBar) {
                    updateFloatingPanel()
                }
        }
        .windowToolbarStyle(.unifiedCompact)

        MenuBarExtra {
            Button(appState.isActive && appState.currentKind == .meeting
                   ? l.t("session.stopMeeting") : l.t("session.startMeeting")) {
                appState.toggle()
            }
            .disabled(appState.isActive && appState.currentKind == .memo)
            Button(appState.isActive && appState.currentKind == .memo
                   ? l.t("session.stopMemo") : l.t("session.startMemo")) {
                appState.toggleMemo()
            }
            .disabled(appState.isActive && appState.currentKind == .meeting)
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
            SettingsView(settings: appState.settings)
                .environmentObject(appState)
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

    /// Menu-bar icon doubles as a live input meter while recording.
    private var menuBarSymbol: String {
        if appState.isPaused { return "pause.circle.fill" }
        guard appState.isRecording else { return "captions.bubble" }
        let level = max(appState.systemLevel, appState.micLevel)
        if level > 0.55 { return "waveform.circle.fill" }
        if level > 0.25 { return "waveform.circle" }
        return "record.circle.fill"
    }

    private func updateFloatingPanel() {
        // Both kinds get the floating panel when enabled: meetings show
        // bilingual captions, memos show the live transcript + stop.
        let shouldShow = appState.isActive
            && (appState.settings.showOverlay || appState.settings.showFloatingBar)
        if shouldShow {
            overlay.show(appState: appState)
        } else {
            overlay.hide()
        }
    }
}
