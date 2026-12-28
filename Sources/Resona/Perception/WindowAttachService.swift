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
/// Result of a fast Accessibility read of the attached window.
struct AXWindowSnapshot: Sendable {
    let lines: [String]
    /// `nil` = no editable input focused; `""` = empty focused input;
    /// non-empty = trimmed text in the currently focused input box.
    let focusedInputText: String?
}

enum PerceptionServiceError: Error {
    case screenCaptureDenied
    case windowNotFound
    case captureFailed(String)
}

enum AXWindowHelper {
    static var primaryScreenHeight: Double {
        let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero })
            ?? NSScreen.screens.first
        return Double(primary?.frame.height ?? 0)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value) == .success,
              let number = value as? NSNumber
        else { return nil }
        return number.boolValue
    }

    static func cgFrame(of element: AXUIElement) -> CGRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                element, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(
                element, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let posVal, let sizeVal,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posVal as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    static func isFullscreen(_ window: AXUIElement) -> Bool {
        bool(window, "AXFullScreen") == true
    }

    static func frameDistance(
        _ window: AXUIElement,
        to appKitFrame: PetRect,
        primaryHeight: Double
    ) -> Double {
        guard let cg = cgFrame(of: window) else { return .greatestFiniteMagnitude }
        let cgY = primaryHeight - appKitFrame.origin.y - appKitFrame.size.height
        return abs(Double(cg.origin.x) - appKitFrame.origin.x)
            + abs(Double(cg.origin.y) - cgY)
            + abs(Double(cg.size.width) - appKitFrame.size.width)
            + abs(Double(cg.size.height) - appKitFrame.size.height)
    }

    static func locateWindowCG(
        pid: Int32,
        expectedCGFrame: CGRect,
        maxDistance: Double = 120
    ) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var windowsVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsVal) == .success,
              let windows = windowsVal as? [AXUIElement]
        else { return nil }
        var best: (el: AXUIElement, dist: Double)?
        for win in windows {
            guard let frame = cgFrame(of: win) else { continue }
            let d = abs(Double(frame.minX) - Double(expectedCGFrame.minX))
                + abs(Double(frame.minY) - Double(expectedCGFrame.minY))
                + abs(Double(frame.width) - Double(expectedCGFrame.width))
                + abs(Double(frame.height) - Double(expectedCGFrame.height))
            if best == nil || d < best!.dist {
                best = (win, d)
            }
        }
        guard let best, best.dist < maxDistance else { return nil }
        return best.el
    }

    static func setFrame(_ window: AXUIElement, frame: CGRect) {
        var pos = frame.origin
        var size = frame.size
        // Move origin before shrinking/expanding width, then re-assert origin cleanly
        // so macOS screen-edge constraints never clip width prematurely.
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
    }
}

final class WindowAttachService {
    private var bundleIDCache: [Int32: String?] = [:]
    /// Throttled Accessibility minimized check (see snapshot):
    /// AX round-trips can block on a busy target app, so while a
    /// window reads off-screen it is asked at most ~1 Hz.
    private var minimizedCache:
        (windowID: UInt32, at: Date, value: Bool?)?
    private var minimizedRefreshInFlight: Set<UInt32> = []
    private static let axMinimizedQueue = DispatchQueue(
        label: "resona.ax.minimized", qos: .userInitiated)
    /// Throttled .optionAll fallback (see snapshot): the full
    /// window list is hundreds of entries, and a busy follow
    /// poll can run at display rate while the target is missing.
    private var allLookupCache:
        (windowID: UInt32, at: Date, dict: [String: Any]?)?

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

    @discardableResult
    func requestAccessibility(prompt: Bool = true) -> Bool {
        if accessibilityTrusted { return true }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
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
    /// The signals distinguish "on another Space" from
    /// "minimized/hidden" — CGWindowList alone cannot (both read
    /// isOnScreen=false), so an off-screen window additionally
    /// reports owner-app hidden state and, when Accessibility is
    /// trusted, whether this window is positively minimized.
    /// `title`/`appName`/`frame` identify the bound window among
    /// the owner's minimized windows.
    func snapshot(windowID: UInt32, title: String? = nil,
                  appName: String? = nil, frame: PetRect? = nil)
        -> (candidate: WindowCandidate?,
            signals: AttachedWindowSignals) {
        // .optionIncludingWindow only ever returns the window
        // while it is on screen: minimized, hidden, and
        // other-Space windows all read as an empty list
        // (measured on Mac mini, 2026-12-24), which used to
        // classify every Space switch as "window closed" and
        // detach. Fall back to .optionAll (matched by window
        // number) whenever the cheap query misses, so gone vs
        // merely off-screen stays distinguishable. The fallback
        // runs only while the target is missing/off-Space, never
        // on the display-rate present path.
        func lookup(_ options: CGWindowListOption,
                    relativeTo: CGWindowID) -> [String: Any]? {
            let info = CGWindowListCopyWindowInfo(options, relativeTo)
                as? [[String: Any]]
            return info?.first {
                ($0[kCGWindowNumber as String] as? UInt32) == windowID
            }
        }
        func lookupAllThrottled() -> [String: Any]? {
            let now = Date()
            if let cache = allLookupCache,
               cache.windowID == windowID,
               now.timeIntervalSince(cache.at) < 0.08 {
                return cache.dict
            }
            let dict = lookup(.optionAll, relativeTo: kCGNullWindowID)
            allLookupCache = (windowID, now, dict)
            return dict
        }
        guard let dict = lookup(.optionIncludingWindow,
                                relativeTo: windowID)
                ?? lookupAllThrottled()
        else {
            return (nil, AttachedWindowSignals(
                infoExists: false, isOnScreen: false, alpha: 1))
        }
        let candidate = parse(dict, zIndex: 0)
        let isOnScreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1
        let ownerHidden = candidate.flatMap {
            NSRunningApplication(processIdentifier: $0.pid)?.isHidden
        } ?? false
        var minimized: Bool?
        if !isOnScreen, alpha > 0.01, !ownerHidden, let candidate {
            minimized = minimizedState(
                windowID: windowID, pid: candidate.pid,
                title: title, appName: appName, frame: frame)
        }
        return (candidate, AttachedWindowSignals(
            infoExists: true, isOnScreen: isOnScreen, alpha: alpha,
            ownerHidden: ownerHidden, minimized: minimized))
    }

    /// Is this window positively minimized? Read-only AX, like
    /// the title enrichment. True only on a title/frame match
    /// among the owner's minimized windows; false when the owner
    /// has no minimized windows at all (the bound window is then
    /// on another Space or an inactive tab); nil when untrusted
    /// or the minimized set cannot be matched to this window.
    private func minimizedState(windowID: UInt32, pid: Int32,
                                title: String?, appName: String?,
                                frame: PetRect?) -> Bool? {
        let now = Date()
        if let cache = minimizedCache, cache.windowID == windowID {
            if now.timeIntervalSince(cache.at) < 0.8 {
                return cache.value
            }
            refreshMinimizedStateAsync(
                windowID: windowID, pid: pid,
                title: title, appName: appName, frame: frame)
            return cache.value
        }
        refreshMinimizedStateAsync(
            windowID: windowID, pid: pid,
            title: title, appName: appName, frame: frame)
        return nil
    }

    private func refreshMinimizedStateAsync(
        windowID: UInt32, pid: Int32,
        title: String?, appName: String?, frame: PetRect?
    ) {
        guard accessibilityTrusted, !minimizedRefreshInFlight.contains(windowID) else { return }
        minimizedRefreshInFlight.insert(windowID)
        let primaryHeight = AXWindowHelper.primaryScreenHeight > 0
            ? AXWindowHelper.primaryScreenHeight : 900
        Self.axMinimizedQueue.async { [weak self] in
            let value = Self.queryMinimizedStateSync(
                pid: pid, title: title, appName: appName,
                frame: frame, primaryHeight: primaryHeight)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.minimizedRefreshInFlight.remove(windowID)
                self.minimizedCache = (windowID, Date(), value)
            }
        }
    }

    private nonisolated static func queryMinimizedStateSync(
        pid: Int32, title: String?, appName: String?,
        frame: PetRect?, primaryHeight: Double
    ) -> Bool? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // A hung target app must not stall the follow poll.
        AXUIElementSetMessagingTimeout(app, 0.25)
        var minimizedValue: CFTypeRef?
        let minimized: [AXUIElement]
        // No kAXMinimizedWindowsAttribute constant in the SDK;
        // the attribute name itself is stable, and the scan
        // below covers apps that do not vend it.
        if AXUIElementCopyAttributeValue(
            app, "AXMinimizedWindows" as CFString,
            &minimizedValue) == .success,
           let list = minimizedValue as? [AXUIElement] {
            minimized = list
        } else {
            // Fall back to scanning all windows' minimized flag.
            var windowsValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                app, kAXWindowsAttribute as CFString,
                &windowsValue) == .success,
                  let windows = windowsValue as? [AXUIElement],
                  !windows.isEmpty
            else { return nil }
            minimized = windows.filter {
                AXWindowHelper.bool($0, kAXMinimizedAttribute) == true
            }
        }
        if minimized.isEmpty { return false }
        // Title identity wins over frame proximity: another
        // minimized window of the same app sitting near the
        // bound frame must not claim the match.
        if let title, !title.isEmpty {
            for window in minimized {
                guard let axTitle = AXWindowHelper.string(
                    window, kAXTitleAttribute) else { continue }
                if WindowMatching.cleaned(axTitle)
                    == WindowMatching.cleaned(title)
                    || WindowMatching.cleanedTitle(
                        axTitle, appName: appName ?? "") == title {
                    return true
                }
            }
            return nil
        }
        if let frame {
            for window in minimized
            where AXWindowHelper.frameDistance(
                window, to: frame, primaryHeight: primaryHeight) < 80 {
                return true
            }
        }
        return nil
    }

    /// Layer-0 window numbers strictly above `windowID`,
    /// front-to-back, for the attach stack keeper
    /// (AttachStackPolicy). Only the windows above the target
    /// are asked for — cheap enough at the keeper's cadence,
    /// and floating panels (layer > 0) never break the
    /// border/pet adjacency to the target. Geometry/identity
    /// only, like the rest of this service.
    func zOrderAbove(
        windowID: UInt32,
        intersectingCGFrame: CGRect? = nil,
        ownWindowIDs: Set<Int> = [],
        excludingSamePID: Int32? = nil
    ) -> [Int] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenAboveWindow], windowID)
            as? [[String: Any]] else { return [] }
        return info.compactMap { dict in
            guard (dict[kCGWindowLayer as String] as? Int) == 0,
                  let number = dict[kCGWindowNumber as String] as? Int
            else { return nil }
            if ownWindowIDs.contains(number) {
                return number
            }
            let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05 else { return nil }
            let owner = ((dict[kCGWindowOwnerName as String] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if AttachGeometry.blockedOwnerNames.contains(owner) || owner.hasPrefix("wallpaper") {
                return nil
            }
            let ownerPID = (dict[kCGWindowOwnerPID as String] as? Int32) ?? 0
            if let boundsDict = dict[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) {
                guard rect.width >= 20, rect.height >= 20 else { return nil }
                if let targetRect = intersectingCGFrame {
                    if !rect.intersects(targetRect) {
                        return nil
                    }
                    // Ignore small same-app toolbars/popovers/dropdowns, while counting
                    // real peer windows of the same app (e.g. second browser window)
                    // or overlays covering most of the attached stack.
                    if let excludingSamePID, ownerPID == excludingSamePID {
                        let isSmallTransient = rect.width < 260 || rect.height < 180
                        if isSmallTransient {
                            let inter = rect.intersection(targetRect)
                            let targetArea = max(1, targetRect.width * targetRect.height)
                            let coverRatio = (inter.width * inter.height) / targetArea
                            if coverRatio < 0.65 {
                                return nil
                            }
                        }
                    }
                }
            }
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
        let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1.0
        let primaryHeight = AXWindowHelper.primaryScreenHeight > 0
            ? AXWindowHelper.primaryScreenHeight : Double(cgRect.maxY)
        let frame = AttachGeometry.appKitFrame(
            fromCG: PetRect(origin: PetPoint(x: cgRect.origin.x,
                                             y: cgRect.origin.y),
                            size: PetSize(width: cgRect.width,
                                          height: cgRect.height)),
            primaryHeight: primaryHeight)
        return WindowCandidate(
            windowID: windowID, pid: pid, appName: appName,
            bundleID: bundleID(forPID: pid), title: title, frame: frame,
            layer: layer, isOnScreen: isOnScreen, zIndex: zIndex,
            alpha: alpha)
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
        let primaryHeight = AXWindowHelper.primaryScreenHeight
        var best: (title: String, score: Double)?
        for window in windows {
            guard let title = AXWindowHelper.string(window, kAXTitleAttribute),
                  !title.isEmpty else { continue }
            let score = AXWindowHelper.frameDistance(
                window, to: candidate.frame, primaryHeight: primaryHeight)
            if best == nil || score < best!.score {
                best = (title, score)
            }
        }
        // Only trust a frame match; a same-app other window's title
        // would bind the wrong context.
        guard let best, best.score < 80 else { return nil }
        return best.title
    }

    // MARK: Fast AX Text Reading & Typing Detection (L1)

    /// Tracks PIDs for which best-effort Electron/Chromium AX tree activation
    /// was already sent so we never spam the target app every cycle.
    private static let manualAXLock = NSLock()
    private nonisolated(unsafe) static var manualAXEnabledPIDs: Set<Int32> = []

    /// Restore Electron/Chromium AXManualAccessibility flags when detaching.
    func releaseManualAccessibility(pid: Int32) {
        let shouldReset: Bool = {
            Self.manualAXLock.lock()
            defer { Self.manualAXLock.unlock() }
            return Self.manualAXEnabledPIDs.remove(pid) != nil
        }()
        guard shouldReset else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanFalse)
        _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
    }

    /// Bounded Accessibility tree read (non-blocking off-main). Skips secure
    /// password fields (`AXSecureTextField`) and hidden controls; captures focused
    /// input text so the perception layer can distinguish active edits from drafts.
    func readAccessibilitySnapshot(
        pid: Int32,
        windowFrame: PetRect?,
        isFrontmostTarget: Bool,
        primaryScreenHeight: Double
    ) async -> AXWindowSnapshot {
        guard accessibilityTrusted else {
            return AXWindowSnapshot(lines: [], focusedInputText: nil)
        }
        return await Task.detached(priority: .userInitiated) {
            Self.readAccessibilitySync(
                pid: pid,
                windowFrame: windowFrame,
                isFrontmostTarget: isFrontmostTarget,
                primaryHeight: primaryScreenHeight
            )
        }.value
    }

    private static func readAccessibilitySync(
        pid: Int32,
        windowFrame: PetRect?,
        isFrontmostTarget: Bool,
        primaryHeight: Double
    ) -> AXWindowSnapshot {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.20)

        var shouldEnableManualAX = false
        manualAXLock.lock()
        if !manualAXEnabledPIDs.contains(pid) {
            manualAXEnabledPIDs.insert(pid)
            shouldEnableManualAX = true
        }
        manualAXLock.unlock()
        if shouldEnableManualAX {
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }

        // Read focused compose box value (if target app is frontmost) so caller can track live edits.
        var focusedInputText: String?
        if isFrontmostTarget {
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(
                app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let focusedRef,
               CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
                let focused = focusedRef as! AXUIElement
                let role = AXWindowHelper.string(focused, kAXRoleAttribute) ?? ""
                if role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox" {
                    let val = (AXWindowHelper.string(focused, kAXValueAttribute) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    focusedInputText = val
                }
            }
        }

        guard let targetWindow = locateAXWindow(
            app: app, windowFrame: windowFrame, primaryHeight: primaryHeight
        ) else {
            return AXWindowSnapshot(lines: [], focusedInputText: focusedInputText)
        }

        var lines: [String] = []
        var visitedNodes = 0
        let maxNodes = 1400
        let maxDepth = 26
        let maxLines = 220
        let deadline = Date().addingTimeInterval(0.28)

        func orderedChildren(_ children: [AXUIElement], parentRole: String) -> [AXUIElement] {
            if children.count > 45,
               parentRole == "AXTable" || parentRole == "AXOutline" || parentRole == "AXList" {
                return Array(children.suffix(45))
            }
            if (2...6).contains(children.count),
               parentRole == "AXSplitGroup" || parentRole == "AXGroup" || parentRole == "AXLayoutArea" {
                let withFrames = children.map { ($0, AXWindowHelper.cgFrame(of: $0)) }
                let widePanes = withFrames.compactMap { $0.1 }.filter { $0.width >= 80 && $0.height >= 80 }
                if widePanes.count >= 2 {
                    return withFrames.sorted { lhs, rhs in
                        switch (lhs.1, rhs.1) {
                        case let (l?, r?):
                            let widthDiff = r.width - l.width
                            if abs(widthDiff) > 48 { return l.width > r.width }
                            return l.origin.x > r.origin.x
                        case (_?, nil):
                            return true
                        case (nil, _?):
                            return false
                        case (nil, nil):
                            return false
                        }
                    }.map(\.0)
                }
            }
            return children
        }

        func walk(_ element: AXUIElement, depth: Int) {
            guard visitedNodes < maxNodes, depth <= maxDepth, Date() < deadline else { return }
            visitedNodes += 1

            let role = AXWindowHelper.string(element, kAXRoleAttribute) ?? ""
            if role == "AXSecureTextField" || role == "AXScrollBar"
                || role == "AXMenuBar" || role == "AXImage" {
                return
            }
            if AXWindowHelper.bool(element, kAXHiddenAttribute) == true {
                return
            }

            // Collect readable text values.
            var candidates: [String] = []
            if let value = AXWindowHelper.string(element, kAXValueAttribute),
               role == "AXStaticText" || role == "AXTextArea" || role == "AXTextField"
                || role == "AXCell" || role == "AXRow" {
                candidates.append(value)
            }
            if let title = AXWindowHelper.string(element, kAXTitleAttribute),
               role == "AXStaticText" || role == "AXHeading" || role == "AXLink"
                || role == "AXCell" || role == "AXCheckBox" || role == "AXRadioButton"
                || (role == "AXButton" && title.count >= 2) {
                candidates.append(title)
            }
            if candidates.isEmpty,
               role == "AXStaticText" || role == "AXGroup" || role == "AXCell"
                || role == "AXRow" || role == "AXWebArea",
               let desc = AXWindowHelper.string(element, kAXDescriptionAttribute),
               desc.count >= 2 {
                candidates.append(desc)
            }

            for raw in candidates {
                for subline in raw.split(whereSeparator: \.isNewline) {
                    let clean = String(subline).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { continue }
                    if lines.last != clean {
                        lines.append(clean)
                    }
                    if lines.count >= maxLines { return }
                }
            }

            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let rawChildren = childrenRef as? [AXUIElement]
            else { return }
            let children = orderedChildren(rawChildren, parentRole: role)
            for child in children {
                if visitedNodes >= maxNodes || lines.count >= maxLines || Date() >= deadline { break }
                walk(child, depth: depth + 1)
            }
        }

        walk(targetWindow, depth: 0)
        return AXWindowSnapshot(lines: lines, focusedInputText: focusedInputText)
    }

    private static func locateAXWindow(
        app: AXUIElement,
        windowFrame: PetRect?,
        primaryHeight: Double
    ) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement],
           !windows.isEmpty {
            if let windowFrame {
                var best: (element: AXUIElement, score: Double)?
                for w in windows {
                    let score = AXWindowHelper.frameDistance(w, to: windowFrame, primaryHeight: primaryHeight)
                    if best == nil || score < best!.score {
                        best = (w, score)
                    }
                }
                if let best, best.score < 120 {
                    return best.element
                }
            }
            return windows.first
        }
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            app, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focusedRef,
           CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            return (focusedRef as! AXUIElement)
        }
        return nil
    }

    // MARK: Draft-Only Input Fill (L2 — never presses Enter/Send)

    /// MainActor convenience overload for reading an AX snapshot without forcing callers to import AppKit.
    @MainActor
    func readAccessibilitySnapshot(pid: Int32, windowFrame: PetRect?) async -> AXWindowSnapshot {
        let isFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let primaryHeight = AXWindowHelper.primaryScreenHeight
        return await readAccessibilitySnapshot(
            pid: pid,
            windowFrame: windowFrame,
            isFrontmostTarget: isFrontmost,
            primaryScreenHeight: primaryHeight
        )
    }

    /// Fill `text` as a draft into the attached window's active/compose text field.
    /// Never simulates Return/Enter or clicks Send — the user always reviews and sends.
    @MainActor
    func fillDraftIntoAttachedWindow(
        text: String,
        pid: Int32,
        windowFrame: PetRect?
    ) async -> DraftFillOutcome {
        guard accessibilityTrusted else {
            return .needsAccessibilityPermission
        }
        guard let runningApp = NSRunningApplication(processIdentifier: pid) else {
            return .windowNotFound
        }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let primaryHeight = AXWindowHelper.primaryScreenHeight
        guard let targetWindow = Self.locateAXWindow(
            app: app, windowFrame: windowFrame, primaryHeight: primaryHeight
        ) else {
            return .windowNotFound
        }

        runningApp.activate(options: [])
        _ = AXUIElementPerformAction(targetWindow, kAXRaiseAction as CFString)
        for _ in 0..<5 where !runningApp.isActive {
            try? await Task.sleep(for: .milliseconds(50))
        }

        // 1. Prefer already-focused text input if inside target app; else locate bottom-most compose input.
        let targetInput = Self.findEditableInput(app: app, window: targetWindow)
        if let targetInput {
            _ = AXUIElementSetAttributeValue(targetInput, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            var isSettable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(targetInput, kAXValueAttribute as CFString, &isSettable) == .success,
               isSettable.boolValue,
               AXUIElementSetAttributeValue(targetInput, kAXValueAttribute as CFString, text as CFTypeRef) == .success {
                let verify = AXWindowHelper.string(targetInput, kAXValueAttribute) ?? ""
                if verify == text || (!text.isEmpty && verify.contains(String(text.prefix(min(8, text.count))))) {
                    return .filledAXValue
                }
            }
        } else {
            // Only fall back to paste when the focused control is plausibly editable
            // (web/Electron composer), OR when targeting WeChat's custom-drawn composer
            // where AX does not expose AXTextArea — click its bottom-right compose area first.
            var focusedRef: CFTypeRef?
            let hasFocused = AXUIElementCopyAttributeValue(
                app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success
                && focusedRef != nil
                && CFGetTypeID(focusedRef!) == AXUIElementGetTypeID()
            var canPaste = false
            if hasFocused {
                let focusedEl = focusedRef as! AXUIElement
                let role = AXWindowHelper.string(focusedEl, kAXRoleAttribute) ?? ""
                var valSettable: DarwinBoolean = false
                let isSettable = AXUIElementIsAttributeSettable(
                    focusedEl, kAXValueAttribute as CFString, &valSettable) == .success && valSettable.boolValue
                let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXWebArea", "AXGroup"]
                canPaste = isSettable || editableRoles.contains(role)
            }
            if !canPaste {
                let isWeChat = runningApp.bundleIdentifier == "com.tencent.xinWeChat"
                    || (runningApp.localizedName?.localizedCaseInsensitiveContains("WeChat") == true)
                    || (runningApp.localizedName?.contains("微信") == true)
                if isWeChat, let cgFrame = AXWindowHelper.cgFrame(of: targetWindow),
                   cgFrame.width > 300, cgFrame.height > 200 {
                    let composeX = Double(cgFrame.minX + cgFrame.width * 0.62)
                    let composeY = Double(cgFrame.maxY - 64)
                    _ = DesktopControlService.clickPoint(x: composeX, y: composeY, pid: pid)
                    try? await Task.sleep(for: .milliseconds(60))
                    canPaste = true
                }
            }
            guard canPaste else { return .inputNotFound }
        }

        // 2. Full pasteboard-preserving Cmd+V draft insertion (never presses Return).
        let pasteboard = NSPasteboard.general
        let savedItems: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { src in
            let copy = NSPasteboardItem()
            for type in src.types {
                if let data = src.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
        let changeCountBefore = pasteboard.clearContents()
        _ = changeCountBefore
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount
        try? await Task.sleep(for: .milliseconds(60))

        let source = CGEventSource(stateID: .hidSystemState)
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) {
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            let pb = NSPasteboard.general
            if pb.changeCount == injectedChangeCount && pb.string(forType: .string) == text {
                pb.clearContents()
                if !savedItems.isEmpty {
                    pb.writeObjects(savedItems)
                }
            }
        }
        return .filledPasteboard
    }

    private static func findEditableInput(app: AXUIElement, window: AXUIElement) -> AXUIElement? {
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef,
           CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            let el = focusedRef as! AXUIElement
            let role = AXWindowHelper.string(el, kAXRoleAttribute) ?? ""
            if role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox" {
                return el
            }
        }

        var best: (element: AXUIElement, score: Double)?
        var visited = 0
        func search(_ element: AXUIElement, depth: Int) {
            guard visited < 320, depth <= 14 else { return }
            visited += 1
            let role = AXWindowHelper.string(element, kAXRoleAttribute) ?? ""
            if role == "AXSecureTextField" || role == "AXScrollBar" || role == "AXMenuBar" {
                return
            }
            if role == "AXTextArea" || role == "AXTextField" {
                if let rect = AXWindowHelper.cgFrame(of: element), rect.width >= 80, rect.height >= 16 {
                    // Bottom-most & widest text input is almost always the chat compose bar.
                    let score = Double(rect.maxY) + Double(rect.width) * 0.25
                    if best == nil || score > best!.score {
                        best = (element, score)
                    }
                }
            }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement]
            else { return }
            for child in children {
                if visited >= 320 { break }
                search(child, depth: depth + 1)
            }
        }
        search(window, depth: 0)
        return best?.element
    }

    // MARK: Frame capture + local OCR (attached window only)

    /// Capture exactly the attached window, OCR locally, return
    /// recognized lines in reading order. The image never leaves
    /// this function. Continuous watching passes a smaller cap:
    /// it runs every few seconds and only needs change-level
    /// fidelity; look-once keeps the sharper frame.
    func captureScreenTextLines(windowID: UInt32,
                                maxWidth: Double = 2560) async throws -> [String] {
        let image = try await captureWindowFrame(
            windowID: windowID, maxWidth: maxWidth)
        return try await Self.recognizeText(in: image)
    }

    /// Capture exactly the attached window as an image, no
    /// OCR. Continuous watching diffs a thumbnail of this
    /// frame first and only pays for Vision when the page
    /// actually changed (FrameDiffPolicy) — the image is
    /// still never persisted or uploaded.
    func captureWindowFrame(windowID: UInt32,
                            maxWidth: Double = 2560)
        async throws -> CGImage {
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
        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration)
        } catch {
            throw PerceptionServiceError.captureFailed("\(error)")
        }
    }

    /// OCR one already-captured frame (see captureWindowFrame).
    func recognizeScreenText(in image: CGImage) async throws
        -> [String] {
        try await Self.recognizeText(in: image)
    }

    /// Grayscale thumbnail signature of a frame for
    /// FrameDiffPolicy: 48×27 cells, one byte each. Drawn
    /// into a tiny context — microseconds, vs a full Vision
    /// pass over the 1600px frame it gates.
    static func frameSignature(of image: CGImage) -> [UInt8] {
        let width = FrameDiffPolicy.thumbWidth
        let height = FrameDiffPolicy.thumbHeight
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return [] }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(
            x: 0, y: 0, width: width, height: height))
        return pixels
    }

    /// One transient frame for the attach jelly ceremony
    /// (Tako Enchant.shudder): shown rippling for 0.85 s in
    /// the border panel, never stored or uploaded. Only
    /// when screen capture is already authorized.
    func captureWindowImage(windowID: UInt32) async -> CGImage? {
        guard screenCaptureAuthorized else { return nil }
        guard let content = try? await SCShareableContent
            .excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let window = content.windows.first(where: {
                  $0.windowID == windowID
              }), window.frame.width > 0, window.frame.height > 0
        else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = min(1.0, 1600 / window.frame.width,
                        1600 / window.frame.height)
        configuration.width = max(1, Int(window.frame.width * scale))
        configuration.height = max(1, Int(window.frame.height * scale))
        configuration.showsCursor = false
        return try? await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: configuration)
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

extension WindowAttachService {
    /// Crop the top header strip of WeChat's right-hand chat pane and OCR the active
    /// group/contact name (Tako WeChatHeader pattern).
    func detectWeChatHeaderTitle(in image: CGImage) async -> String? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        guard w > 300, h > 200 else { return nil }
        let cropRect = CGRect(
            x: w * 0.34,
            y: 0,
            width: w * 0.50,
            height: min(96, h * 0.11)
        )
        guard let cropped = image.cropping(to: cropRect),
              let lines = try? await Self.recognizeText(in: cropped)
        else { return nil }
        let ignored: Set<String> = ["微信", "wechat", "搜索", "search"]
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2, !ignored.contains(trimmed.lowercased()) {
                return trimmed
            }
        }
        return nil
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
