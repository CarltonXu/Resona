import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

/// Platform layer for perception (blueprint §2.9): read-only window
/// enumeration/geometry/title, and frames of the one attached
/// window OCR'd locally with Vision (manual look-once, plus
/// throttled continuous watching while attached).
///
/// No-hands boundary: Accessibility is used only to *read* window
/// titles when CGWindowList cannot provide them (no Screen
/// Recording permission). Nothing here clicks, types, scrolls,
/// sends, or writes AX attributes. The captured image is OCR'd in
/// memory and discarded — never persisted, never uploaded.
enum PerceptionServiceError: Error {
    case screenCaptureDenied
    case windowNotFound
    case captureFailed(String)
}

final class WindowAttachService {
    private var bundleIDCache: [Int32: String?] = [:]

    // MARK: Permissions (explicit, user-triggered only)

    var screenCaptureAuthorized: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Asks macOS for Screen Recording. Returns the resulting state;
    /// a fresh grant sometimes needs an app relaunch before window
    /// titles/capture start working — the UI says so via the
    /// degraded-mode notice rather than looping prompts.
    @discardableResult
    func requestScreenCapture() -> Bool {
        if screenCaptureAuthorized { return true }
        return CGRequestScreenCaptureAccess()
    }

    var accessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    func openScreenCaptureSettings() {
        openPrivacySettings(pane: "Privacy_ScreenCapture")
    }

    func openAccessibilitySettings() {
        openPrivacySettings(pane: "Privacy_Accessibility")
    }

    private func openPrivacySettings(pane: String) {
        guard let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?\(pane)")
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Window enumeration (geometry + identity only)

    /// On-screen windows, front-to-back. Called only while dragging
    /// the pet (attach preview) — never as a background scan.
    func candidates() -> [WindowCandidate] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]] else { return [] }
        return info.enumerated().compactMap { index, dict in
            parse(dict, zIndex: index)
        }
    }

    /// Current state of one window by id (follow poll while
    /// attached). `candidate` is nil when the window is gone.
    func snapshot(windowID: UInt32)
        -> (candidate: WindowCandidate?, presence: AttachedWindowPresence) {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionIncludingWindow], windowID) as? [[String: Any]],
              let dict = info.first else {
            return (nil, .gone)
        }
        let isOnScreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1
        let presence = AttachedWindowPresence.classify(
            infoExists: true, isOnScreen: isOnScreen, alpha: alpha)
        return (parse(dict, zIndex: 0), presence)
    }

    /// Layer-0 window numbers strictly above `windowID`,
    /// front-to-back, for the attach stack keeper
    /// (AttachStackPolicy). Only the windows above the target
    /// are asked for — cheap enough at the keeper's cadence,
    /// and floating panels (layer > 0) never break the
    /// border/pet adjacency to the target. Geometry/identity
    /// only, like the rest of this service.
    func zOrderAbove(windowID: UInt32) -> [Int] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenAboveWindow], windowID)
            as? [[String: Any]] else { return [] }
        return info.compactMap { dict in
            guard (dict[kCGWindowLayer as String] as? Int) == 0,
                  let number = dict[kCGWindowNumber as String] as? Int
            else { return nil }
            return number
        }
    }

    private func parse(_ dict: [String: Any], zIndex: Int) -> WindowCandidate? {
        guard let windowID = dict[kCGWindowNumber as String] as? UInt32,
              let pid = dict[kCGWindowOwnerPID as String] as? Int32,
              let boundsDict = dict[kCGWindowBounds as String] as? [String: Any],
              let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
        else { return nil }
        let appName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
        // kCGWindowName is empty without Screen Recording permission;
        // Accessibility enrichment happens lazily for the one window
        // being attached, not for every candidate.
        let title = (dict[kCGWindowName as String] as? String) ?? ""
        let layer = (dict[kCGWindowLayer as String] as? Int) ?? 0
        let isOnScreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let primaryHeight = NSScreen.screens.first?.frame.height
            ?? cgRect.maxY
        let frame = AttachGeometry.appKitFrame(
            fromCG: PetRect(origin: PetPoint(x: cgRect.origin.x,
                                             y: cgRect.origin.y),
                            size: PetSize(width: cgRect.width,
                                          height: cgRect.height)),
            primaryHeight: Double(primaryHeight))
        return WindowCandidate(
            windowID: windowID, pid: pid, appName: appName,
            bundleID: bundleID(forPID: pid), title: title, frame: frame,
            layer: layer, isOnScreen: isOnScreen, zIndex: zIndex)
    }

    private func bundleID(forPID pid: Int32) -> String? {
        if let cached = bundleIDCache[pid] { return cached }
        let value = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundleIDCache[pid] = value
        return value
    }

    /// Read the window title via Accessibility (read-only) when
    /// CGWindowList has none. Matches the AX window whose frame is
    /// closest to the candidate's. Returns nil when not trusted or
    /// no match — binding then falls back to the app name.
    func accessibilityTitle(for candidate: WindowCandidate) -> String? {
        guard accessibilityTrusted else { return nil }
        let app = AXUIElementCreateApplication(candidate.pid)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            app, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windows = windowsValue as? [AXUIElement]
        else { return nil }
        var best: (title: String, score: Double)?
        for window in windows {
            guard let title = axString(window, kAXTitleAttribute),
                  !title.isEmpty else { continue }
            let score = axFrameDistance(window, to: candidate.frame)
            if best == nil || score < best!.score {
                best = (title, score)
            }
        }
        // Only trust a frame match; a same-app other window's title
        // would bind the wrong context.
        guard let best, best.score < 80 else { return nil }
        return best.title
    }

    private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    /// AX position/size are in CG coordinates (y-down); convert the
    /// candidate frame back for comparison via the primary height.
    private func axFrameDistance(_ window: AXUIElement,
                                 to appKitFrame: PetRect) -> Double {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                window, kAXPositionAttribute as CFString,
                &positionValue) == .success,
              AXUIElementCopyAttributeValue(
                window, kAXSizeAttribute as CFString,
                &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return .greatestFiniteMagnitude }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        let primaryHeight = Double(NSScreen.screens.first?.frame.height ?? 0)
        let cgY = primaryHeight - appKitFrame.origin.y - appKitFrame.size.height
        return abs(Double(position.x) - appKitFrame.origin.x)
            + abs(Double(position.y) - cgY)
            + abs(Double(size.width) - appKitFrame.size.width)
            + abs(Double(size.height) - appKitFrame.size.height)
    }

    // MARK: Frame capture + local OCR (attached window only)

    /// Capture exactly the attached window, OCR locally, return
    /// recognized lines in reading order. The image never leaves
    /// this function. Continuous watching passes a smaller cap:
    /// it runs every few seconds and only needs change-level
    /// fidelity; look-once keeps the sharper frame.
    func captureScreenTextLines(windowID: UInt32,
                                maxWidth: Double = 2560) async throws -> [String] {
        guard screenCaptureAuthorized else {
            throw PerceptionServiceError.screenCaptureDenied
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
        } catch {
            throw PerceptionServiceError.captureFailed("\(error)")
        }
        guard let window = content.windows.first(where: {
            $0.windowID == windowID
        }) else {
            throw PerceptionServiceError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        // Cap resolution: OCR gains nothing past ~2560px wide and
        // Vision cost scales with pixels. Height is capped too —
        // a tall narrow window must not mint a giant bitmap
        // (memory spike / jetsam risk on the capture path).
        guard window.frame.width > 0, window.frame.height > 0,
              window.frame.width.isFinite,
              window.frame.height.isFinite else {
            throw PerceptionServiceError.captureFailed(
                "degenerate window frame \(window.frame)")
        }
        let scale = min(2.0,
                        maxWidth / window.frame.width,
                        2560 / window.frame.height)
        configuration.width = max(1, Int(window.frame.width * scale))
        configuration.height = max(1, Int(window.frame.height * scale))
        configuration.showsCursor = false
        configuration.captureResolution = .best
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration)
        } catch {
            throw PerceptionServiceError.captureFailed("\(error)")
        }
        return try await Self.recognizeText(in: image)
    }

    private static func recognizeText(in image: CGImage) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            // perform() can throw after the completion handler has
            // already resumed; the guard makes resume exactly-once.
            let resumeOnce = ResumeOnce(continuation)
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    resumeOnce.resume(throwing:
                        PerceptionServiceError.captureFailed("\(error)"))
                    return
                }
                let observations = (request.results
                    as? [VNRecognizedTextObservation]) ?? []
                // Reading order: top-to-bottom (Vision boxes are
                // bottom-left origin), then left-to-right.
                let sorted = observations.sorted { a, b in
                    if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.012 {
                        return a.boundingBox.midY > b.boundingBox.midY
                    }
                    return a.boundingBox.minX < b.boundingBox.minX
                }
                let lines = sorted.compactMap {
                    $0.topCandidates(1).first?.string
                }
                resumeOnce.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            // Vision request/handler are not Sendable; the job box
            // is the single hand-off to the background queue and
            // neither object is touched elsewhere afterwards.
            let job = OCRJob(request: request, handler: handler)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try job.run()
                } catch {
                    resumeOnce.resume(throwing:
                        PerceptionServiceError.captureFailed("\(error)"))
                }
            }
        }
    }
}

/// Exactly-once continuation resume (Vision completion vs throw).
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation:
        CheckedContinuation<[String], Error>?

    init(_ continuation: CheckedContinuation<[String], Error>) {
        self.continuation = continuation
    }

    func resume(returning lines: [String]) {
        take()?.resume(returning: lines)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<[String], Error>? {
        lock.lock()
        defer { lock.unlock() }
        let value = continuation
        continuation = nil
        return value
    }
}

/// Single hand-off box for one Vision OCR job (see above).
private final class OCRJob: @unchecked Sendable {
    private let request: VNRecognizeTextRequest
    private let handler: VNImageRequestHandler

    init(request: VNRecognizeTextRequest, handler: VNImageRequestHandler) {
        self.request = request
        self.handler = handler
    }

    func run() throws {
        try handler.perform([request])
    }
}
