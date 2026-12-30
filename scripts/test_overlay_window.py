#!/usr/bin/env python3
"""Run the production overlay controller in a standalone AppKit test process.

Requires Swift and a macOS GUI session. The temporary test bundle has its own
preferences identity and uses synthetic state and content instead of starting Resona.
"""
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import uuid

PRESENTATION = Path(__file__).resolve().parents[1] / "Sources/Resona/Presentation"
HARNESS = r'''
import AppKit
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    @Published var overlayWidth = 720.0
    @Published var overlayMaxHeight = 240.0
    @Published var showOverlay = true
    @Published var showFloatingBar = true
    @Published var overlayEdgeSnap = true
}

@MainActor
final class SessionStore: ObservableObject {
    enum State { case idle, recording, paused }
    @Published var state: State = .idle
    @Published var transcript = ""
    var isPaused: Bool { state == .paused }
    var isActive: Bool { state == .recording || isPaused }
}

final class IntelligenceStore: ObservableObject {}

@MainActor
final class AppState: ObservableObject {
    let settings = AppSettings()
    let session = SessionStore()
    let intelligence = IntelligenceStore()
    @Published var overlayCollapsed = false
    @Published var overlayExpanded = false
}

struct FloatingPanelView: View {
    @EnvironmentObject var session: SessionStore
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack {
            Text(session.transcript)
            Text(session.isPaused ? "Paused" : "Recording")
        }
    }
}

extension NSRect {
    var petRect: PetRect {
        PetRect(origin: PetPoint(x: origin.x, y: origin.y),
                size: PetSize(width: width, height: height))
    }
}

@main
@MainActor
struct OverlayWindowTests {
    static func settle(_ panel: NSPanel? = nil) async {
        for _ in 0..<2 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        panel?.contentView?.layoutSubtreeIfNeeded()
    }

    static func main() async {
        guard let domain = Bundle.main.bundleIdentifier,
              domain.hasPrefix("org.resona-tests.overlay.") else {
            fatalError("Refusing to use preferences outside the overlay test bundle")
        }
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        guard let screen = NSScreen.main else {
            fatalError("Overlay acceptance requires a macOS GUI session with a display")
        }

        let state = AppState()
        let controller = SubtitleOverlayController()
        func window() -> NSPanel? {
            app.windows.compactMap { $0 as? NSPanel }.first { $0.delegate === controller }
        }
        controller.bind(appState: state)
        defer { controller.hide() }
        await settle()
        precondition(window()?.isVisible != true, "Idle session showed the overlay")

        state.session.state = .recording
        await settle()
        guard let panel = window(), panel.isVisible else {
            fatalError("Active session did not show a native panel through the controller binding")
        }
        precondition(panel.frame.size == NSSize(width: 724, height: 323), "Incorrect compact frame: \(panel.frame)")
        precondition(panel.styleMask.contains(.nonactivatingPanel), "Overlay steals activation")
        precondition(!panel.isMovableByWindowBackground, "Controls can drag the window")
        let visible = screen.visibleFrame
        panel.setFrameTopLeftPoint(NSPoint(x: visible.minX + 24, y: visible.maxY - 24))
        let initial = panel.frame

        state.session.state = .idle
        await settle(panel)
        precondition(!panel.isVisible, "Stopped session left the overlay on screen")
        state.session.state = .idle
        await settle(panel)
        precondition(!panel.isVisible, "Repeated stop reopened the overlay")
        state.session.state = .recording
        await settle(panel)
        precondition(panel.isVisible && panel.frame == initial, "Restart did not restore the same panel and frame")

        for update in 1...100 {
            state.session.transcript = String(repeating: "实时字幕 English. ", count: update)
            state.session.state = state.session.isPaused ? .recording : .paused
            await settle(panel)
            precondition(panel.isVisible && panel.frame == initial,
                         "Transcript/pause update \(update) hid, moved, or resized the panel")
        }
        controller.show(appState: state)
        precondition(window() === panel && panel.frame == initial, "Showing again replaced or moved the panel")

        state.overlayCollapsed = true
        await settle(panel)
        precondition(panel.frame.height == 72, "Incorrect collapsed height: \(panel.frame)")
        precondition(panel.frame.minX == initial.minX && panel.frame.maxY == initial.maxY,
                     "Collapsing shifted the top-left anchor")
        state.overlayCollapsed = false
        await settle(panel)
        precondition(panel.frame == initial, "Uncollapsing did not restore the compact frame")

        state.settings.showOverlay = false
        await settle(panel)
        precondition(panel.isVisible && panel.frame.height == 82, "Incorrect controls-only mode")
        state.settings.showFloatingBar = false
        await settle(panel)
        precondition(!panel.isVisible, "Disabling both overlay elements left the panel visible")
        state.settings.showOverlay = true
        await settle(panel)
        precondition(panel.isVisible && panel.frame.height == 274, "Incorrect subtitles-only mode")
        state.settings.showFloatingBar = true
        state.settings.overlayWidth = 760
        state.settings.overlayMaxHeight = 320
        await settle(panel)
        precondition(panel.frame.size == NSSize(width: 764, height: 403), "Custom compact size was not applied")
        precondition(panel.frame.minX == initial.minX && panel.frame.maxY == initial.maxY,
                     "Changing compact size shifted the top-left anchor")
        state.settings.overlayWidth = 720
        state.settings.overlayMaxHeight = 240
        await settle(panel)
        precondition(panel.frame == initial, "Resetting settings did not restore the compact frame")

        state.overlayExpanded = true
        await settle(panel)
        precondition(panel.styleMask.contains([.titled, .resizable]), "Expanded panel is not natively resizable")
        precondition(panel.frame.size == NSSize(width: 960, height: 520), "Incorrect default expanded size")
        var resized = panel.frame
        resized.origin.y -= 40
        resized.size = NSSize(width: 980, height: 560)
        panel.setFrame(resized, display: true)
        await settle(panel)
        precondition(panel.frame.size == resized.size, "AppKit did not apply the requested expanded size")
        let expanded = panel.frame
        state.session.transcript = "More content"
        state.session.state = .paused
        await settle(panel)
        precondition(panel.frame == expanded, "Content reset the manually resized expanded frame")

        state.overlayExpanded = false
        await settle(panel)
        precondition(!panel.styleMask.contains(.resizable) && panel.frame.size == initial.size,
                     "Closing expanded mode did not restore compact sizing")
        state.overlayExpanded = true
        await settle(panel)
        precondition(panel.frame.size == expanded.size, "Re-expanding forgot the manually resized size")
        print("PASS: AppKit overlay visibility, 100 transcript/pause updates, compact geometry, and expanded resizing")
    }
}
'''


def main():
    if sys.platform != "darwin":
        raise SystemExit("Overlay acceptance requires a macOS GUI session and Swift")

    with tempfile.TemporaryDirectory(prefix="resona-overlay-test-") as directory:
        root = Path(directory)
        contents = root / "OverlayWindowTests.app" / "Contents"
        binary = contents / "MacOS" / "OverlayWindowTests"
        binary.parent.mkdir(parents=True)
        with (contents / "Info.plist").open("wb") as file:
            plistlib.dump({
                "CFBundleExecutable": binary.name,
                "CFBundleIdentifier": f"org.resona-tests.overlay.{uuid.uuid4().hex}",
                "CFBundlePackageType": "APPL",
            }, file)
        harness = root / "OverlayWindowTests.swift"
        harness.write_text(HARNESS, encoding="utf-8")
        core = (PRESENTATION / "PresentationCore.swift").read_text(encoding="utf-8")
        geometry, boundary, _ = core.partition("// MARK: - Subtitle scroll-follow policy")
        if not boundary:
            raise SystemExit("Could not locate the geometry section of PresentationCore.swift")
        geometry_source = root / "PresentationGeometry.swift"
        geometry_source.write_text(geometry, encoding="utf-8")
        subprocess.run([
            "swiftc", "-parse-as-library",
            str(PRESENTATION / "SubtitleOverlay.swift"),
            str(geometry_source),
            str(harness), "-o", str(binary),
        ], check=True)
        home = root / "home"
        home.mkdir()
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
        subprocess.run([str(binary)], env=env, check=True, timeout=30)


if __name__ == "__main__":
    main()
