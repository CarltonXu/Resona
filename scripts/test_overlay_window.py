#!/usr/bin/env python3
"""Exercise the production AppKit overlay controller without recording audio.

Uses a minimal SwiftUI content stub to isolate native window geometry. Requires
macOS with a GUI session and Swift; no XCTest or full Xcode installation needed.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
source = (ROOT / "Sources/Resona/Presentation/SubtitleOverlay.swift").read_text()
controller = source.split("/// Invisible AppKit drag surface:", 1)[0]
harness = r'''
@MainActor
final class AppSettings: ObservableObject {
    @Published var overlayWidth = 720.0
    @Published var overlayMaxHeight = 240.0
    @Published var showOverlay = true
    @Published var showFloatingBar = true
    @Published var overlayEdgeSnap = true
}
@MainActor
final class AppState: ObservableObject {
    enum SessionState: Equatable {
        case idle
        case recording
    }
    let settings = AppSettings()
    @Published var state: SessionState = .idle
    @Published var overlayCollapsed = false
    @Published var overlayExpanded = false
    @Published var transcript = ""
    @Published var paused = false
    var isActive: Bool { state == .recording }
}
struct FloatingPanelView: View {
    @ObservedObject var settings: AppSettings
    var body: some View { Color.clear }
}
extension SubtitleOverlayController {
    var testedPanel: NSPanel { panel! }
}
@main
struct OverlayWindowTests {
    @MainActor static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        // The temporary executable has its own preferences domain. Restore keys
        // nevertheless so repeated runs always start with the same geometry.
        let defaults = UserDefaults.standard
        let keys = ["overlayOrigin", "overlayExpandedSize"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        for key in keys { defaults.removeObject(forKey: key) }
        let state = AppState()
        state.state = .recording
        let controller = SubtitleOverlayController()
        controller.show(appState: state)
        let panel = controller.testedPanel
        defer { controller.hide() }
        let initial = panel.frame
        precondition(panel.isVisible, "Active session did not show the panel")
        precondition(initial.width == 720, "Window and content width differ")
        precondition(initial.height == 319, "Subtitle viewport lacks reserved height")
        precondition(!panel.isMovableByWindowBackground, "Controls can drag the window")

        // Stopping the session must close the panel even without the main
        // window's SwiftUI onChange callbacks. Repeated stops stay harmless.
        state.state = .idle
        try? await Task.sleep(for: .milliseconds(30))
        precondition(!panel.isVisible, "Stopped session left the overlay on screen")
        state.state = .idle
        try? await Task.sleep(for: .milliseconds(30))
        precondition(!panel.isVisible, "Repeated stop reopened the overlay")
        state.state = .recording
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.isVisible, "Restarted session did not show the overlay")
        precondition(panel.frame == initial, "Reopening moved the window")

        for i in 0..<100 {
            state.transcript = String(repeating: "实时字幕 English. ", count: i + 1)
            state.paused.toggle()
            try? await Task.sleep(for: .milliseconds(2))
            precondition(panel.frame == initial, "Content/control update moved the window")
        }
        // Reopening an existing overlay must not change its frame either.
        controller.show(appState: state)
        precondition(panel.frame == initial, "Showing the panel moved it")

        state.overlayCollapsed = true
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.frame.height == 64, "Collapsed height is incorrect")
        precondition(panel.frame.minX == initial.minX, "Collapsing shifted horizontally")
        state.overlayCollapsed = false
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.frame == initial, "Restoring compact mode lost subtitle space")

        state.settings.showOverlay = false
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.frame.height == 78, "Controls-only height is incorrect")
        state.settings.showOverlay = true
        state.settings.overlayMaxHeight = 320
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.frame.height == 399, "Custom subtitle height was not applied")
        precondition(panel.frame.minX == initial.minX, "Height setting shifted horizontally")
        state.settings.overlayMaxHeight = 240
        try? await Task.sleep(for: .milliseconds(30))

        state.overlayExpanded = true
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.styleMask.contains(.resizable), "Expanded panel is not resizable")
        var resized = panel.frame
        resized.size = NSSize(width: 1000, height: 600)
        panel.setFrame(resized, display: true)
        let expanded = panel.frame
        state.transcript = "More content"
        state.paused.toggle()
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.frame == expanded, "Content reset user's expanded size")
        state.overlayExpanded = false
        try? await Task.sleep(for: .milliseconds(30))
        precondition(panel.frame.size == initial.size, "Compact size not restored")
        print("PASS: 100 subtitle/pause updates preserve frame; viewport, reopening, collapse, settings, and expanded sizing")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="resona-overlay-test-") as directory:
    swift = Path(directory) / "OverlayWindowTests.swift"
    binary = Path(directory) / "OverlayWindowTests"
    swift.write_text(controller + harness)
    subprocess.run(["swiftc", "-parse-as-library", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
