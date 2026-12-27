import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BrowserActiveTabInfo: Equatable, Sendable {
    let title: String
    let url: String
}

/// Read-only browser tab discovery + explicitly requested play trigger +
/// compressed keyframe encoding for Video Watch Mode.
enum BrowserWatchService {
    /// Safely reads active tab title & URL for Chromium/Safari/Arc browsers
    /// via AppleScript off the main thread. Returns nil silently on unsupported
    /// apps or missing Automation permission.
    static func readActiveTabInfo(
        bundleID: String?,
        appName: String
    ) async -> BrowserActiveTabInfo? {
        guard let scriptSource = appleScriptForActiveTab(bundleID: bundleID, appName: appName)
        else { return nil }
        return await Task.detached(priority: .utility) {
            var err: NSDictionary?
            guard let script = NSAppleScript(source: scriptSource),
                  let result = script.executeAndReturnError(&err).stringValue
            else { return nil }
            let parts = result.components(separatedBy: "\n---\n")
            let url = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = parts.count > 1
                ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            guard !url.isEmpty || !title.isEmpty else { return nil }
            return BrowserActiveTabInfo(title: title, url: url)
        }.value
    }

    private static func appleScriptForActiveTab(
        bundleID: String?,
        appName: String
    ) -> String? {
        let b = (bundleID ?? "").lowercased()
        let name = appName.lowercased()
        if b.contains("com.apple.safari") || name.contains("safari") {
            return """
            tell application "Safari"
                if (count of windows) > 0 then
                    set t to current tab of front window
                    return (URL of t) & "\n---\n" & (name of t)
                end if
            end tell
            """
        }
        let chromiumTarget: String? = {
            if b.contains("com.google.chrome") || name.contains("chrome") { return "Google Chrome" }
            if b.contains("company.thebrowser.browser") || name == "arc" { return "Arc" }
            if b.contains("com.microsoft.edgemac") || name.contains("edge") { return "Microsoft Edge" }
            if b.contains("com.brave.browser") || name.contains("brave") { return "Brave Browser" }
            if b.contains("com.vivaldi.vivaldi") || name.contains("vivaldi") { return "Vivaldi" }
            return nil
        }()
        if let appTitle = chromiumTarget {
            return """
            tell application "\(appTitle)"
                if (count of windows) > 0 then
                    set t to active tab of front window
                    return (URL of t) & "\n---\n" & (title of t)
                end if
            end tell
            """
        }
        return nil
    }

    /// Explicitly requested play trigger: brings the attached browser window
    /// to focus and sends a single Space keystroke so a paused video starts playing.
    /// Only called when the user triggered Video Watch and no system audio is flowing yet.
    @MainActor
    static func triggerPlayIfAuthorized(
        pid: pid_t,
        windowFrame: PetRect?
    ) -> Bool {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication(processIdentifier: pid)
        else { return false }
        app.activate(options: [])
        if let windowFrame {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            let primaryHeight = AXWindowHelper.primaryScreenHeight
            if primaryHeight > 0 {
                let expectedCG = CGRect(
                    x: windowFrame.origin.x,
                    y: primaryHeight - windowFrame.maxY,
                    width: windowFrame.size.width,
                    height: windowFrame.size.height
                )
                if let win = AXWindowHelper.locateWindowCG(pid: pid, expectedCGFrame: expectedCG) {
                    _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            guard let src = CGEventSource(stateID: .hidSystemState),
                  let down = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: false)
            else { return }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }

    /// Resizes `image` so its longest side is <= `maxDimension` and encodes as JPEG Data.
    static func encodeJPEGWithDimensions(
        from image: CGImage,
        maxDimension: CGFloat = 1024,
        quality: CGFloat = 0.72
    ) -> (data: Data, width: Int, height: Int)? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        guard w > 0, h > 0 else { return nil }
        let scale = min(1.0, maxDimension / max(w, h))
        let targetW = max(1, Int((w * scale).rounded()))
        let targetH = max(1, Int((h * scale).rounded()))

        let finalImage: CGImage
        if scale < 0.99 {
            guard let ctx = CGContext(
                data: nil,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            guard let resized = ctx.makeImage() else { return nil }
            finalImage = resized
        } else {
            finalImage = image
        }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let opts = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, finalImage, opts)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (mutable as Data, finalImage.width, finalImage.height)
    }

    static func encodeJPEG(
        from image: CGImage,
        maxDimension: CGFloat = 1024,
        quality: CGFloat = 0.72
    ) -> Data? {
        encodeJPEGWithDimensions(from: image, maxDimension: maxDimension, quality: quality)?.data
    }
}
