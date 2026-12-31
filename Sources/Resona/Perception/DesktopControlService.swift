import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Captured Accessibility snapshot for fast zero-shot / single-turn grounding.
struct DesktopWindowSnapshot {
    let pid: pid_t
    let windowID: UInt32?
    let appName: String
    let windowTitle: String
    /// Quartz top-left global points frame for coordinate conversion.
    let cgFrame: CGRect?
    let elements: [DesktopElementEntry]
    let elementRefs: [Int: AXUIElement]
    /// Quartz global points of password/PIN boxes to black out on screenshots.
    let secureRects: [CGRect]
    let isSensitiveApp: Bool
}

/// Native macOS Accessibility + Quartz execution engine modeled directly after Freefall:
/// - Batched `AXUIElementCopyMultipleAttributeValues` (2 IPC reads per visited node)
/// - `AXSecureTextField` + password-manager frame masking (`SecureFrameMasker`)
/// - Direct `AXUIElementPerformAction(kAXPressAction)` / `kAXValueAttribute` before `CGEvent`
/// - Synthetic events tagged with `userData = 0x5245534F`
enum DesktopControlService {
    static let eventTag: Int64 = 0x5245534F

    private static let axRestoreLock = NSLock()
    nonisolated(unsafe) private static var axRestoreWorks: [pid_t: DispatchWorkItem] = [:]

    private static func readBoolAXAttr(_ appEl: AXUIElement, key: String) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, key as CFString, &ref) == .success,
              let num = ref as? NSNumber
        else { return false }
        return num.boolValue
    }

    private static func scheduleAXRestore(
        pid: pid_t,
        restoreManual: Bool,
        restoreEnhanced: Bool
    ) {
        axRestoreLock.lock()
        axRestoreWorks[pid]?.cancel()
        let work = DispatchWorkItem {
            axRestoreLock.lock()
            axRestoreWorks.removeValue(forKey: pid)
            axRestoreLock.unlock()
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            if restoreManual {
                _ = AXUIElementSetAttributeValue(
                    appEl, "AXManualAccessibility" as CFString, kCFBooleanFalse
                )
            }
            if restoreEnhanced {
                _ = AXUIElementSetAttributeValue(
                    appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse
                )
            }
        }
        axRestoreWorks[pid] = work
        axRestoreLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXSearchField", "AXTextArea",
        "AXComboBox", "AXTab", "AXMenuItem", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXDisclosureTriangle", "AXMenuButton",
        "AXSwitch", "AXRow", "AXOutlineRow", "AXCell", "AXSlider", "AXSegmentedControl",
    ]
    private static let webClickPreferredRoles: Set<String> = [
        "AXLink", "AXRow", "AXOutlineRow", "AXCell", "AXStaticText",
        "AXHeading", "AXImage", "AXGroup",
    ]
    private static let contentCardRoles: Set<String> = [
        "AXHeading", "AXStaticText",
    ]
    private static let sensitiveAppMarkers: [String] = [
        "1password", "bitwarden", "keepass", "keychain", "passwords", "dashlane",
        "lastpass", "proton pass", "enpass", "钥匙串",
    ]

    static func isBrowserBundleOrName(bundleID: String?, appName: String) -> Bool {
        let b = (bundleID ?? "").lowercased()
        let n = appName.lowercased()
        return b.contains("safari") || b.contains("chrome") || b.contains("thebrowser")
            || b.contains("edgemac") || b.contains("firefox") || b.contains("brave")
            || b.contains("vivaldi") || b.contains("opera")
            || n.contains("safari") || n.contains("chrome") || n == "arc"
            || n.contains("edge") || n.contains("firefox") || n.contains("brave")
    }

    // MARK: - Window Targeting & Programmatic Attach

    @MainActor
    static func pickBrowserCandidate(perception: PerceptionStore) -> WindowCandidate? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates = perception.service.candidates().filter { $0.pid != ownPID }
        // 1. Prefer already-attached window if it is a browser
        if let attachedID = perception.attachedWindowIDValue,
           let match = candidates.first(where: { $0.windowID == attachedID }),
           isBrowserBundleOrName(bundleID: match.bundleID, appName: match.appName) {
            return match
        }
        // 2. Otherwise pick top-most zIndex browser window on screen
        return candidates
            .filter { isBrowserBundleOrName(bundleID: $0.bundleID, appName: $0.appName) }
            .sorted { $0.zIndex < $1.zIndex }
            .first
    }

    @MainActor
    static func pickTargetCandidate(perception: PerceptionStore, goal: String) -> WindowCandidate? {
        let lower = goal.lowercased()
        let wantsBrowser = lower.contains("b站") || lower.contains("bilibili")
            || lower.contains("youtube") || lower.contains("油管")
            || lower.contains("网页") || lower.contains("网站") || lower.contains("浏览器")
            || lower.contains("chrome") || lower.contains("safari") || lower.contains("arc")
            || lower.contains("http://") || lower.contains("https://")
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates = perception.service.candidates().filter { $0.pid != ownPID }

        if let attachedID = perception.attachedWindowIDValue,
           let match = candidates.first(where: { $0.windowID == attachedID }),
           !wantsBrowser || isBrowserBundleOrName(bundleID: match.bundleID, appName: match.appName) {
            return match
        }
        if wantsBrowser, let browser = pickBrowserCandidate(perception: perception) {
            return browser
        }
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != ownPID,
           let frontWin = candidates
                .filter({ $0.pid == frontPID && $0.layer == 0 && !AttachGeometry.isSystemWindow($0) })
                .sorted(by: { $0.zIndex < $1.zIndex })
                .first {
            return frontWin
        }
        return candidates
            .filter { $0.layer == 0 && $0.isOnScreen && !AttachGeometry.isSystemWindow($0)
                && $0.frame.size.width >= 200 && $0.frame.size.height >= 160 }
            .sorted { $0.zIndex < $1.zIndex }
            .first
    }

    @MainActor
    @discardableResult
    static func attachToActiveBrowser(perception: PerceptionStore, focusApp: Bool = true) -> WindowCandidate? {
        guard let candidate = pickBrowserCandidate(perception: perception) else {
            return nil
        }
        if focusApp, let app = NSRunningApplication(processIdentifier: candidate.pid) {
            app.activate(options: [])
        }
        if perception.attachedWindowIDValue != candidate.windowID {
            let placement = WindowQuickSwitchPolicy.programmaticPlacement(
                for: candidate,
                screens: NSScreen.screens.map(\.visibleFrame.petRect)
            )
            perception.attach(placement: placement, candidate: candidate)
        }
        return candidate
    }

    // MARK: - Fast Batched AXUIElement Reader (Freefall AX.swift)

    static func snapshotTargetWindow(
        preferredPID: pid_t? = nil,
        preferredWindowFrameCG: CGRect? = nil,
        windowID: UInt32? = nil,
        appNameHint: String = "",
        windowTitleHint: String = ""
    ) -> DesktopWindowSnapshot {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let pid = preferredPID ?? frontApp?.processIdentifier ?? 0
        let resolvedAppName = (NSRunningApplication(processIdentifier: pid)?.localizedName)
            ?? (appNameHint.isEmpty ? (frontApp?.localizedName ?? "App") : appNameHint)
        let bundleLower = (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "").lowercased()
        let appLower = resolvedAppName.lowercased()
        let isSensitiveApp = sensitiveAppMarkers.contains { bundleLower.contains($0) || appLower.contains($0) }

        guard AXIsProcessTrusted(), pid > 0, !isSensitiveApp else {
            return DesktopWindowSnapshot(
                pid: pid, windowID: windowID, appName: resolvedAppName,
                windowTitle: windowTitleHint, cgFrame: preferredWindowFrameCG,
                elements: [], elementRefs: [:], secureRects: [], isSensitiveApp: isSensitiveApp
            )
        }

        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.22)
        let prevManual = readBoolAXAttr(appEl, key: "AXManualAccessibility")
        let prevEnhanced = readBoolAXAttr(appEl, key: "AXEnhancedUserInterface")
        var restoredManual = false
        var restoredEnhanced = false
        if !prevManual {
            restoredManual = AXUIElementSetAttributeValue(
                appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue
            ) == .success
        }
        if !prevEnhanced {
            restoredEnhanced = AXUIElementSetAttributeValue(
                appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue
            ) == .success
        }
        if restoredManual || restoredEnhanced {
            scheduleAXRestore(
                pid: pid,
                restoreManual: restoredManual,
                restoreEnhanced: restoredEnhanced
            )
        }

        var targetWindow: AXUIElement?
        if let expected = preferredWindowFrameCG {
            targetWindow = AXWindowHelper.locateWindowCG(pid: pid, expectedCGFrame: expected, maxDistance: 160)
        }
        if targetWindow == nil {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &ref) == .success,
               let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
                targetWindow = (ref as! AXUIElement)
            } else if AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &ref) == .success,
                      let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
                targetWindow = (ref as! AXUIElement)
            }
        }
        guard let rootWindow = targetWindow else {
            return DesktopWindowSnapshot(
                pid: pid, windowID: windowID, appName: resolvedAppName,
                windowTitle: windowTitleHint, cgFrame: preferredWindowFrameCG,
                elements: [], elementRefs: [:], secureRects: [], isSensitiveApp: false
            )
        }

        let winFrame = AXWindowHelper.cgFrame(of: rootWindow) ?? preferredWindowFrameCG
        let liveTitle = AXWindowHelper.string(rootWindow, kAXTitleAttribute) ?? windowTitleHint

        var elements: [DesktopElementEntry] = []
        var elementRefs: [Int: AXUIElement] = [:]
        var secureRects: [CGRect] = []
        var nextID = 1
        var visited = 0
        let maxNodes = 650
        let maxElements = 85
        let maxDepth = 38
        let deadline = Date().addingTimeInterval(0.24)

        func readBatch(_ el: AXUIElement, _ attrs: [String]) -> [CFTypeRef?] {
            var out: CFArray?
            let err = AXUIElementCopyMultipleAttributeValues(
                el, attrs as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out
            )
            guard err == .success, let arr = out as? [AnyObject], arr.count == attrs.count else {
                return Array(repeating: nil, count: attrs.count)
            }
            return arr.map { v -> CFTypeRef? in
                if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError {
                    return nil
                }
                return v is NSNull ? nil : v
            }
        }

        func cgRect(pos: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
            guard let pos, let size,
                  CFGetTypeID(pos) == AXValueGetTypeID(),
                  CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var p = CGPoint.zero
            var s = CGSize.zero
            AXValueGetValue(pos as! AXValue, .cgPoint, &p)
            AXValueGetValue(size as! AXValue, .cgSize, &s)
            guard s.width >= 4, s.height >= 4 else { return nil }
            return CGRect(origin: p, size: s)
        }

        let firstAttrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute]
        let detailAttrs = [
            kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue",
            kAXValueAttribute, kAXEnabledAttribute, kAXChildrenAttribute
        ]
        let labelAttrs = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXChildrenAttribute]

        func firstReadableChildText(in rootChildren: [AXUIElement], depth: Int) -> String {
            guard depth <= 2 else { return "" }
            for child in rootChildren.prefix(5) {
                let lb = readBatch(child, labelAttrs)
                let t = (lb[0] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
                let d = (lb[1] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !d.isEmpty { return d }
                if let v = lb[2] as? String {
                    let vt = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !vt.isEmpty { return vt }
                }
                if let nested = lb[3] as? [AXUIElement], !nested.isEmpty {
                    let sub = firstReadableChildText(in: nested, depth: depth + 1)
                    if !sub.isEmpty { return sub }
                }
            }
            return ""
        }

        func findWebAreas(from root: AXUIElement) -> [AXUIElement] {
            var found: [AXUIElement] = []
            var queue: [(el: AXUIElement, depth: Int)] = [(root, 0)]
            var idx = 0
            var probeCount = 0
            let probeDeadline = Date().addingTimeInterval(0.12)
            while idx < queue.count, probeCount < 240, Date() < probeDeadline {
                let item = queue[idx]
                idx += 1
                probeCount += 1
                let b1 = readBatch(item.el, [kAXRoleAttribute, kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute])
                let role = (b1[0] as? String) ?? ""
                if role == "AXScrollBar" || role == "AXMenuBar" { continue }
                if role == "AXWebArea" {
                    let areaRect = cgRect(pos: b1[2], size: b1[3])
                    let inWin = areaRect.flatMap { r in winFrame.map { $0.intersects(r) } } ?? true
                    if inWin { found.append(item.el) }
                    continue
                }
                guard item.depth < 16, let kids = b1[1] as? [AXUIElement] else { continue }
                for child in kids.prefix(40) {
                    queue.append((child, item.depth + 1))
                }
            }
            return found
        }

        func walkBFS(
            starts: [(el: AXUIElement, depth: Int, inWebArea: Bool)],
            elementLimit: Int,
            skipWebAreas: Bool
        ) {
            var queue = starts
            var head = 0
            while head < queue.count,
                  visited < maxNodes,
                  elements.count < elementLimit,
                  Date() < deadline {
                let item = queue[head]
                head += 1
                guard item.depth <= maxDepth else { continue }
                visited += 1

                let b1 = readBatch(item.el, firstAttrs)
                let role = (b1[0] as? String) ?? ""
                let subrole = (b1[1] as? String) ?? ""
                let rect = cgRect(pos: b1[2], size: b1[3])

                if role == "AXScrollBar" || role == "AXMenuBar" {
                    continue
                }
                if skipWebAreas && role == "AXWebArea" {
                    continue
                }
                let isSecure = subrole == "AXSecureTextField" || role == "AXSecureTextField"
                if isSecure {
                    if let rect {
                        secureRects.append(rect)
                        elements.append(DesktopElementEntry(
                            id: nextID, role: role, name: "Password Field", value: nil,
                            x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                            isEnabled: true, isSecure: true, isInteractive: true
                        ))
                        elementRefs[nextID] = item.el
                        nextID += 1
                    }
                    continue
                }

                let b2 = readBatch(item.el, detailAttrs)
                let title = (b2[0] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = (b2[1] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let placeholder = (b2[2] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let value = (b2[3] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let enabled = (b2[4] as? NSNumber)?.boolValue ?? true
                let children = (b2[5] as? [AXUIElement]) ?? []

                let web = item.inWebArea || role == "AXWebArea"
                var bestName = [title, desc, placeholder, value ?? ""].first { !$0.isEmpty } ?? ""
                let isListedInteractive = interactiveRoles.contains(role)
                if bestName.isEmpty && isListedInteractive && !children.isEmpty {
                    bestName = firstReadableChildText(in: children, depth: 0)
                }

                let isTextInput = role == "AXTextField" || role == "AXSearchField" || role == "AXTextArea"
                let isUsefulWebText = web && contentCardRoles.contains(role) && bestName.count >= 2
                let isNamedRow = (role == "AXRow" || role == "AXOutlineRow" || role == "AXCell")
                let allowInteractive = isListedInteractive && (!isNamedRow || !bestName.isEmpty)
                if (allowInteractive || isUsefulWebText),
                   let rect, (!bestName.isEmpty || isTextInput) {
                    let inWindow = winFrame.map { $0.intersects(rect.insetBy(dx: 2, dy: 2)) } ?? true
                    if inWindow {
                        let entry = DesktopElementEntry(
                            id: nextID, role: role, name: bestName, value: value,
                            x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                            isEnabled: enabled, isSecure: false, isInteractive: isListedInteractive
                        )
                        elements.append(entry)
                        elementRefs[nextID] = item.el
                        nextID += 1
                    }
                }

                let childCap = skipWebAreas && role == "AXTabGroup" ? 12 : 120
                for child in children.prefix(childCap) {
                    if queue.count >= maxNodes * 2 { break }
                    queue.append((child, item.depth + 1, web))
                }
            }
        }

        let isBrowser = isBrowserBundleOrName(bundleID: bundleLower, appName: resolvedAppName)
        var webAreas = findWebAreas(from: rootWindow)
        if webAreas.isEmpty && isBrowser {
            Thread.sleep(forTimeInterval: 0.025)
            webAreas = findWebAreas(from: rootWindow)
        }
        if !webAreas.isEmpty {
            let webBudget = min(maxElements, 70)
            walkBFS(
                starts: webAreas.map { ($0, 1, true) },
                elementLimit: webBudget,
                skipWebAreas: false
            )
            // Also index top browser chrome (address bar, nav controls) with remaining budget.
            if elements.count < maxElements {
                walkBFS(
                    starts: [(rootWindow, 0, false)],
                    elementLimit: maxElements,
                    skipWebAreas: true
                )
            }
        } else {
            walkBFS(
                starts: [(rootWindow, 0, false)],
                elementLimit: maxElements,
                skipWebAreas: false
            )
        }
        return DesktopWindowSnapshot(
            pid: pid, windowID: windowID, appName: resolvedAppName,
            windowTitle: liveTitle, cgFrame: winFrame,
            elements: elements, elementRefs: elementRefs,
            secureRects: secureRects, isSensitiveApp: false
        )
    }

    // MARK: - Secure Frame Masking (Freefall SecureFieldMask)

    static func maskSensitiveRegions(
        in image: CGImage,
        windowCGFrame: CGRect?,
        secureRects: [CGRect]
    ) -> CGImage {
        guard !secureRects.isEmpty, let winRect = windowCGFrame,
              winRect.width > 0, winRect.height > 0 else {
            return image
        }
        let w = image.width
        let h = image.height
        guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: w, height: h,
                  bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let scaleX = CGFloat(w) / winRect.width
        let scaleY = CGFloat(h) / winRect.height
        ctx.setFillColor(CGColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1.0))
        for sr in secureRects {
            let localX = (sr.minX - winRect.minX) * scaleX
            let localYTop = (sr.minY - winRect.minY) * scaleY
            let bw = sr.width * scaleX
            let bh = sr.height * scaleY
            // CGContext origin is bottom-left.
            let drawRect = CGRect(x: localX, y: CGFloat(h) - localYTop - bh, width: bw, height: bh)
            ctx.fill(drawRect)
        }
        return ctx.makeImage() ?? image
    }

    // MARK: - Dual-Mode Actuators (AX first -> tagged CGEvent fallback)

    @MainActor
    static func openURL(_ urlString: String) -> Bool {
        guard DesktopLineParser.isAllowedWebURL(urlString),
              let url = URL(string: urlString) else { return false }
        return NSWorkspace.shared.open(url)
    }

    @MainActor
    static func openApp(_ appName: String) -> Bool {
        let lower = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").lowercased() == lower
                || ($0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == lower)
        }) {
            return running.activate(options: [])
        }
        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/Applications/Utilities",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
        ]
        for dir in searchDirs {
            let direct = (dir as NSString).appendingPathComponent("\(appName).app")
            if FileManager.default.fileExists(atPath: direct) {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: direct), configuration: .init())
                return true
            }
            if let items = try? FileManager.default.contentsOfDirectory(atPath: dir),
               let match = items.first(where: { item in
                   item.hasSuffix(".app") && item.dropLast(4).lowercased() == lower
               }) {
                let url = URL(fileURLWithPath: (dir as NSString).appendingPathComponent(match))
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                return true
            }
        }
        return false
    }

    private static func activateIfNeeded(pid: pid_t?) {
        guard let pid, pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            app.activate(options: [])
            Thread.sleep(forTimeInterval: 0.035)
        }
    }

    private static func supportsAXPress(_ el: AXUIElement) -> Bool {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(el, &namesRef) == .success,
              let names = namesRef as? [String] else { return false }
        return names.contains(kAXPressAction as String)
    }

    static func pressElement(id: Int, in snapshot: DesktopWindowSnapshot) -> Bool {
        let el = snapshot.elementRefs[id]
        let entry = snapshot.elements.first(where: { $0.id == id })
        let bundleID = snapshot.pid > 0 ? NSRunningApplication(processIdentifier: snapshot.pid)?.bundleIdentifier : nil
        let isBrowser = isBrowserBundleOrName(bundleID: bundleID, appName: snapshot.appName)
        let role = entry?.role ?? ""
        let preferCoordinateClick = isBrowser || webClickPreferredRoles.contains(role)
        let tag = entry.map { $0.name.isEmpty ? "#\(id)" : String($0.name.prefix(16)) } ?? "#\(id)"
        let entryRect = entry.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }

        if preferCoordinateClick, let entry,
           clickPoint(x: entry.centerX, y: entry.centerY, pid: snapshot.pid, label: "🎯 \(tag)", targetCGRect: entryRect) {
            return true
        }
        if let el, supportsAXPress(el) {
            activateIfNeeded(pid: snapshot.pid > 0 ? snapshot.pid : nil)
            if let entry {
                let pt = CGPoint(x: entry.centerX, y: entry.centerY)
                Task { @MainActor in
                    DesktopInkFlash.flashRipple(atCGPoint: pt, targetCGRect: entryRect, label: "🎯 \(tag)")
                }
            }
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                return true
            }
        }
        guard let entry else { return false }
        return clickPoint(
            x: entry.centerX,
            y: entry.centerY,
            pid: snapshot.pid,
            label: "🎯 \(tag)",
            targetCGRect: entryRect
        )
    }

    static func clickPoint(
        x: Double,
        y: Double,
        pid: pid_t? = nil,
        clicks: Int = 1,
        label: String? = nil,
        targetCGRect: CGRect? = nil
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        activateIfNeeded(pid: pid)
        let pt = CGPoint(x: x, y: y)
        Task { @MainActor in
            DesktopInkFlash.flashRipple(atCGPoint: pt, targetCGRect: targetCGRect, label: label)
        }
        let tapCount = max(1, min(2, clicks))
        guard let src = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)
        else { return false }
        move.setIntegerValueField(.eventSourceUserData, value: eventTag)
        move.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.010)

        for clickState in 1...tapCount {
            guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
            else { return false }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            down.setIntegerValueField(.eventSourceUserData, value: eventTag)
            up.setIntegerValueField(.eventSourceUserData, value: eventTag)
            down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.012)
            up.post(tap: .cghidEventTap)
            if clickState < tapCount {
                Thread.sleep(forTimeInterval: 0.020)
            }
        }
        return true
    }

    static func typeText(elementID: Int?, text: String, in snapshot: DesktopWindowSnapshot) -> Bool {
        let wantsEnter = text.hasSuffix("\n")
        let cleanText = wantsEnter ? String(text.dropLast()) : text
        if let elementID, let el = snapshot.elementRefs[elementID] {
            if let entry = snapshot.elements.first(where: { $0.id == elementID }) {
                let pt = CGPoint(x: entry.centerX, y: entry.centerY)
                let rect = CGRect(x: entry.x, y: entry.y, width: entry.width, height: entry.height)
                Task { @MainActor in
                    DesktopInkFlash.flashRipple(atCGPoint: pt, targetCGRect: rect, label: "⌨︎")
                }
            }
            activateIfNeeded(pid: snapshot.pid > 0 ? snapshot.pid : nil)
            _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, cleanText as CFString) == .success {
                if wantsEnter { _ = pressKey("return", pid: snapshot.pid) }
                return true
            }
            if let entry = snapshot.elements.first(where: { $0.id == elementID }) {
                _ = clickPoint(x: entry.centerX, y: entry.centerY, pid: snapshot.pid)
                Thread.sleep(forTimeInterval: 0.08)
            }
        }
        activateIfNeeded(pid: snapshot.pid > 0 ? snapshot.pid : nil)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(cleanText, forType: .string)
        Thread.sleep(forTimeInterval: 0.05)
        let pasted = pressKey("cmd+v", pid: nil)
        if wantsEnter {
            Thread.sleep(forTimeInterval: 0.06)
            _ = pressKey("return", pid: nil)
        }
        return pasted
    }

    static func scroll(
        direction: String,
        lines: Int,
        targetFrameCG: CGRect? = nil,
        pid: pid_t? = nil
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        activateIfNeeded(pid: pid)
        if let frame = targetFrameCG, frame.width > 10, frame.height > 10,
           let src = CGEventSource(stateID: .hidSystemState),
           let move = CGEvent(
               mouseEventSource: src,
               mouseType: .mouseMoved,
               mouseCursorPosition: CGPoint(x: frame.midX, y: frame.midY),
               mouseButton: .left
           ) {
            let pt = CGPoint(x: frame.midX, y: frame.midY)
            let arrow = direction == "up" ? "↑" : "↓"
            Task { @MainActor in DesktopInkFlash.flashRipple(atCGPoint: pt, label: arrow) }
            move.setIntegerValueField(.eventSourceUserData, value: eventTag)
            move.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.015)
        }
        let delta: Int32 = direction == "up" ? Int32(lines) : -Int32(lines)
        guard let ev = CGEvent(
            scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState),
            units: .line,
            wheelCount: 1,
            wheel1: delta,
            wheel2: 0,
            wheel3: 0
        ) else { return false }
        ev.setIntegerValueField(.eventSourceUserData, value: eventTag)
        ev.post(tap: .cghidEventTap)
        return true
    }

    static func pressKey(_ chord: String, pid: pid_t? = nil) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        activateIfNeeded(pid: pid)
        let parts = chord.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, let code = keyCode(for: keyName) else { return false }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "ctrl", "control": flags.insert(.maskControl)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            default: break
            }
        }
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        else { return false }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: eventTag)
        up.setIntegerValueField(.eventSourceUserData, value: eventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func keyCode(for key: String) -> CGKeyCode? {
        switch key {
        case "return", "enter": return 36
        case "tab": return 48
        case "space": return 49
        case "delete", "backspace": return 51
        case "escape", "esc": return 53
        case "left": return 123
        case "right": return 124
        case "down": return 125
        case "up": return 126
        case "a": return 0
        case "c": return 8
        case "f": return 3
        case "l": return 37
        case "n": return 45
        case "q": return 12
        case "r": return 15
        case "s": return 1
        case "t": return 17
        case "v": return 9
        case "w": return 13
        case "z": return 6
        case "[": return 33
        case "]": return 30
        case "=", "+": return 24
        case "-": return 27
        default: return nil
        }
    }
}

/// Lightweight click-through visual overlay (Freefall / InkFlash style) shown at
/// CGEvent target coordinates so automated clicks, typing, trails, and element
/// highlights stay visibly transparent on screen without stealing focus.
@MainActor
enum DesktopInkFlash {
    private static var ripplePanel: NSPanel?
    private static var boxPanel: NSPanel?
    private static var trailPanel: NSPanel?
    private static var hideWork: DispatchWorkItem?
    private static var lastCGPoint: CGPoint?
    private static var lastFlashAt: Date?

    private static func makeOverlayPanel(frame: NSRect) -> NSPanel {
        let created = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.ignoresMouseEvents = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        created.contentView = host
        return created
    }

    static func flashRipple(
        atCGPoint cgPoint: CGPoint,
        targetCGRect: CGRect? = nil,
        label: String? = nil
    ) {
        let primaryH = AXWindowHelper.primaryScreenHeight
        let toAppKitY: (CGFloat) -> CGFloat = { y in
            primaryH > 0 ? (primaryH - y) : y
        }
        let appKitY = toAppKitY(cgPoint.y)
        let now = Date()

        // Freefall trajectory beam from previous automated point to current target.
        if let prev = lastCGPoint,
           let prevAt = lastFlashAt,
           now.timeIntervalSince(prevAt) <= 8.0 {
            let prevAppKit = CGPoint(x: prev.x, y: toAppKitY(prev.y))
            let curAppKit = CGPoint(x: cgPoint.x, y: appKitY)
            let dist = hypot(curAppKit.x - prevAppKit.x, curAppKit.y - prevAppKit.y)
            if dist >= 24 && dist <= 3200 {
                let minX = min(prevAppKit.x, curAppKit.x) - 18
                let minY = min(prevAppKit.y, curAppKit.y) - 18
                let maxX = max(prevAppKit.x, curAppKit.x) + 18
                let maxY = max(prevAppKit.y, curAppKit.y) + 18
                let trailFrame = NSRect(x: minX.rounded(), y: minY.rounded(), width: (maxX - minX).rounded(), height: (maxY - minY).rounded())
                let tp = trailPanel ?? makeOverlayPanel(frame: trailFrame)
                trailPanel = tp
                tp.setFrame(trailFrame, display: true)
                tp.contentView?.frame = NSRect(origin: .zero, size: trailFrame.size)
                if let root = tp.contentView?.layer {
                    root.sublayers?.forEach { $0.removeFromSuperlayer() }
                    let startLocal = CGPoint(x: prevAppKit.x - trailFrame.minX, y: prevAppKit.y - trailFrame.minY)
                    let endLocal = CGPoint(x: curAppKit.x - trailFrame.minX, y: curAppKit.y - trailFrame.minY)
                    let path = CGMutablePath()
                    path.move(to: startLocal)
                    let ctrl = CGPoint(
                        x: (startLocal.x + endLocal.x) / 2,
                        y: (startLocal.y + endLocal.y) / 2 + min(48, dist * 0.12)
                    )
                    path.addQuadCurve(to: endLocal, control: ctrl)

                    let line = CAShapeLayer()
                    line.frame = root.bounds
                    line.path = path
                    line.fillColor = nil
                    line.strokeColor = NSColor.systemCyan.withAlphaComponent(0.75).cgColor
                    line.lineWidth = 2.4
                    line.lineCap = .round
                    line.lineDashPattern = [6, 5]
                    root.addSublayer(line)

                    let draw = CABasicAnimation(keyPath: "strokeEnd")
                    draw.fromValue = 0.0
                    draw.toValue = 1.0
                    draw.duration = 0.18
                    draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    line.add(draw, forKey: "drawTrail")

                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 0.9
                    fade.toValue = 0.0
                    fade.beginTime = CACurrentMediaTime() + 0.18
                    fade.duration = 0.42
                    fade.fillMode = .forwards
                    fade.isRemovedOnCompletion = false
                    line.add(fade, forKey: "fadeTrail")
                }
                tp.orderFrontRegardless()
            }
        }
        lastCGPoint = cgPoint
        lastFlashAt = now

        let hasLabel = label.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let width: CGFloat = hasLabel ? 196 : 64
        let height: CGFloat = hasLabel ? 84 : 64
        let frame = NSRect(
            x: (cgPoint.x - width / 2).rounded(),
            y: (appKitY - height / 2).rounded(),
            width: width,
            height: height
        )

        let p: NSPanel
        if let existing = ripplePanel {
            p = existing
        } else {
            let created = makeOverlayPanel(frame: frame)
            ripplePanel = created
            p = created
        }

        p.setFrame(frame, display: true)
        p.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        if let root = p.contentView?.layer {
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            let center = CGPoint(x: frame.width / 2, y: frame.height / 2)

            let outerRect = CGRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44)
            let ring = CAShapeLayer()
            ring.frame = outerRect
            ring.path = CGPath(ellipseIn: CGRect(origin: .zero, size: outerRect.size), transform: nil)
            ring.fillColor = NSColor.systemCyan.withAlphaComponent(0.18).cgColor
            ring.strokeColor = NSColor.systemCyan.withAlphaComponent(0.95).cgColor
            ring.lineWidth = 2.6
            root.addSublayer(ring)

            let dot = CAShapeLayer()
            dot.frame = CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)
            dot.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 9, height: 9), transform: nil)
            dot.fillColor = NSColor.systemCyan.cgColor
            root.addSublayer(dot)

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.45
            scale.toValue = 1.45
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 1.0
            opacity.toValue = 0.0
            let group = CAAnimationGroup()
            group.animations = [scale, opacity]
            group.duration = 0.65
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            ring.add(group, forKey: "ripple")

            if let label, !label.isEmpty {
                let text = CATextLayer()
                let clipped = String(label.prefix(20))
                let pillW: CGFloat = min(184, max(54, CGFloat(clipped.count) * 10 + 22))
                let pillH: CGFloat = 22
                let pillFrame = CGRect(
                    x: (frame.width - pillW) / 2,
                    y: center.y + 18,
                    width: pillW,
                    height: pillH
                )
                let pillBg = CALayer()
                pillBg.frame = pillFrame
                pillBg.cornerRadius = 11
                pillBg.backgroundColor = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 0.86).cgColor
                pillBg.borderWidth = 1.0
                pillBg.borderColor = NSColor.systemCyan.withAlphaComponent(0.85).cgColor
                root.addSublayer(pillBg)

                text.frame = CGRect(x: 7, y: 3, width: pillW - 14, height: 16)
                text.string = clipped
                text.fontSize = 11.5
                text.alignmentMode = .center
                text.truncationMode = .end
                text.contentsScale = p.backingScaleFactor
                text.foregroundColor = NSColor.white.cgColor
                pillBg.addSublayer(text)

                let pillFade = CABasicAnimation(keyPath: "opacity")
                pillFade.fromValue = 1.0
                pillFade.toValue = 0.0
                pillFade.beginTime = CACurrentMediaTime() + 0.42
                pillFade.duration = 0.34
                pillFade.fillMode = .forwards
                pillFade.isRemovedOnCompletion = false
                pillBg.add(pillFade, forKey: "fade")
            }
        }
        p.orderFrontRegardless()

        if let cgBox = targetCGRect, cgBox.width > 4, cgBox.height > 4, cgBox.width < 1600, cgBox.height < 1200 {
            let boxAppKitY = primaryH > 0 ? (primaryH - cgBox.origin.y - cgBox.height) : cgBox.origin.y
            let pad: CGFloat = 5
            let boxFrame = NSRect(
                x: (cgBox.origin.x - pad).rounded(),
                y: (boxAppKitY - pad).rounded(),
                width: (cgBox.width + pad * 2).rounded(),
                height: (cgBox.height + pad * 2).rounded()
            )
            let bp: NSPanel
            if let existingBox = boxPanel {
                bp = existingBox
            } else {
                let created = makeOverlayPanel(frame: boxFrame)
                boxPanel = created
                bp = created
            }
            bp.setFrame(boxFrame, display: true)
            bp.contentView?.frame = NSRect(origin: .zero, size: boxFrame.size)
            if let root = bp.contentView?.layer {
                root.sublayers?.forEach { $0.removeFromSuperlayer() }
                let outline = CAShapeLayer()
                outline.frame = root.bounds
                let inset = root.bounds.insetBy(dx: 2, dy: 2)
                outline.path = CGPath(roundedRect: inset, cornerWidth: 7, cornerHeight: 7, transform: nil)
                outline.fillColor = NSColor.systemCyan.withAlphaComponent(0.11).cgColor
                outline.strokeColor = NSColor.systemCyan.withAlphaComponent(0.92).cgColor
                outline.lineWidth = 2.4
                root.addSublayer(outline)

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.beginTime = CACurrentMediaTime() + 0.38
                fade.duration = 0.38
                fade.fillMode = .forwards
                fade.isRemovedOnCompletion = false
                outline.add(fade, forKey: "fadeBox")
            }
            bp.orderFrontRegardless()
        } else {
            boxPanel?.orderOut(nil)
        }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak p] in
            p?.orderOut(nil)
            boxPanel?.orderOut(nil)
            trailPanel?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.78, execute: work)
    }
}

/// Freefall-style floating desktop action HUD pill anchored above the target window
/// (or screen top when unattached). Non-activating and click-through everywhere except
/// its instant Stop button so users can clearly see step progress & timing in real time.
@MainActor
enum DesktopActionHUD {
    private final class HUDPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            frameRect
        }
    }

    private final class HUDStopButton: NSButton {
        var onTap: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            onTap?()
        }
    }

    private final class HUDContentView: NSView {
        let blur = NSVisualEffectView()
        let pulseDot = CALayer()
        let stepBadge = NSTextField(labelWithString: "")
        let titleLabel = NSTextField(labelWithString: "")
        let detailLabel = NSTextField(labelWithString: "")
        let timerLabel = NSTextField(labelWithString: "")
        let stopButton = HUDStopButton()
        var startedAt = Date()
        var isFinished = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true

            blur.material = .hudWindow
            blur.state = .active
            blur.blendingMode = .behindWindow
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 15
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 1.0
            blur.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.45).cgColor
            blur.autoresizingMask = [.width, .height]
            blur.frame = bounds
            addSubview(blur)

            let dotSize: CGFloat = 8
            pulseDot.frame = CGRect(x: 13, y: (frameRect.height - dotSize) / 2, width: dotSize, height: dotSize)
            pulseDot.cornerRadius = dotSize / 2
            pulseDot.backgroundColor = NSColor.systemCyan.cgColor
            blur.layer?.addSublayer(pulseDot)

            stepBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            stepBadge.textColor = NSColor.systemCyan
            stepBadge.alignment = .center
            stepBadge.wantsLayer = true
            stepBadge.layer?.backgroundColor = NSColor.systemCyan.withAlphaComponent(0.16).cgColor
            stepBadge.layer?.cornerRadius = 6
            stepBadge.lineBreakMode = .byTruncatingTail
            blur.addSubview(stepBadge)

            titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
            titleLabel.textColor = .labelColor
            titleLabel.lineBreakMode = .byTruncatingTail
            blur.addSubview(titleLabel)

            detailLabel.font = .systemFont(ofSize: 11, weight: .regular)
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.lineBreakMode = .byTruncatingMiddle
            blur.addSubview(detailLabel)

            timerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            timerLabel.textColor = .secondaryLabelColor
            timerLabel.alignment = .right
            blur.addSubview(timerLabel)

            stopButton.title = "停止"
            stopButton.bezelStyle = .rounded
            stopButton.isBordered = false
            stopButton.wantsLayer = true
            stopButton.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
            stopButton.layer?.cornerRadius = 10
            stopButton.contentTintColor = .white
            stopButton.font = .systemFont(ofSize: 11, weight: .semibold)
            stopButton.attributedTitle = NSAttributedString(
                string: "■ 停止",
                attributes: [
                    .foregroundColor: NSColor.white,
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                ]
            )
            blur.addSubview(stopButton)
            layoutSubviews(hasDetail: false, showStop: true)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("unused") }

        func layoutSubviews(hasDetail: Bool, showStop: Bool) {
            let w = bounds.width
            let h = bounds.height
            blur.frame = bounds
            pulseDot.frame = CGRect(x: 13, y: (h - 8) / 2, width: 8, height: 8)
            stepBadge.frame = CGRect(x: 28, y: (h - 20) / 2, width: 52, height: 20)

            let stopW: CGFloat = showStop ? 62 : 0
            let stopMargin: CGFloat = showStop ? 10 : 0
            if showStop {
                stopButton.isHidden = false
                stopButton.frame = CGRect(x: w - stopW - 10, y: (h - 24) / 2, width: stopW, height: 24)
            } else {
                stopButton.isHidden = true
            }

            let timerW: CGFloat = 44
            let timerX = w - stopW - stopMargin - timerW - 10
            timerLabel.frame = CGRect(x: timerX, y: (h - 16) / 2, width: timerW, height: 16)

            let textX: CGFloat = 88
            let textW = max(80, timerX - textX - 8)
            if hasDetail {
                titleLabel.frame = CGRect(x: textX, y: h - 22, width: textW, height: 16)
                detailLabel.isHidden = false
                detailLabel.frame = CGRect(x: textX, y: 5, width: textW, height: 14)
            } else {
                titleLabel.frame = CGRect(x: textX, y: (h - 18) / 2, width: textW, height: 18)
                detailLabel.isHidden = true
            }
        }
    }

    private static var panel: HUDPanel?
    private static var contentView: HUDContentView?
    private static var timer: Timer?
    private static var dismissWork: DispatchWorkItem?
    private static var activeStartedAt = Date()

    static func show(
        stepNumber: Int,
        title: String,
        detail: String? = nil,
        startedAt: Date? = nil,
        targetCGFrame: CGRect? = nil,
        isChinese: Bool = true,
        onStop: (@MainActor () -> Void)? = nil
    ) {
        dismissWork?.cancel()
        dismissWork = nil

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasDetail = !cleanDetail.isEmpty
        if let startedAt {
            activeStartedAt = startedAt
        }

        let width: CGFloat = hasDetail ? 400 : 340
        let height: CGFloat = hasDetail ? 44 : 38
        let frame = resolvedHUDFrame(width: width, height: height, targetCGFrame: targetCGFrame)

        let hudPanel: HUDPanel
        let view: HUDContentView
        if let existing = panel, let existingView = contentView {
            hudPanel = existing
            view = existingView
        } else {
            let created = HUDPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.hidesOnDeactivate = false
            created.canHide = false
            created.level = .floating
            created.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
            let v = HUDContentView(frame: NSRect(origin: .zero, size: frame.size))
            created.contentView = v
            panel = created
            contentView = v
            hudPanel = created
            view = v
        }

        hudPanel.setFrame(frame, display: true)
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.startedAt = activeStartedAt
        view.isFinished = false
        view.blur.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.50).cgColor
        view.pulseDot.backgroundColor = NSColor.systemCyan.cgColor
        if view.pulseDot.animation(forKey: "pulse") == nil {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1.0
            anim.toValue = 0.25
            anim.duration = 0.65
            anim.autoreverses = true
            anim.repeatCount = .infinity
            view.pulseDot.add(anim, forKey: "pulse")
        }

        view.stepBadge.stringValue = isChinese ? "第 \(max(1, stepNumber)) 步" : "Step \(max(1, stepNumber))"
        view.stepBadge.textColor = NSColor.systemCyan
        view.stepBadge.layer?.backgroundColor = NSColor.systemCyan.withAlphaComponent(0.16).cgColor
        view.titleLabel.stringValue = cleanTitle
        view.detailLabel.stringValue = cleanDetail
        let stopLabel = isChinese ? "■ 急停" : "■ Stop"
        view.stopButton.attributedTitle = NSAttributedString(
            string: stopLabel,
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            ]
        )
        view.stopButton.onTap = {
            onStop?()
        }
        view.layoutSubviews(hasDetail: hasDetail, showStop: onStop != nil)
        updateElapsedLabel(in: view)
        hudPanel.alphaValue = 1.0
        hudPanel.orderFrontRegardless()

        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
                Task { @MainActor in
                    guard let v = contentView, !v.isFinished else { return }
                    updateElapsedLabel(in: v)
                }
            }
        }
    }

    static func finish(
        summary: String,
        isError: Bool = false,
        targetCGFrame: CGRect? = nil,
        isChinese: Bool = true
    ) {
        guard let hudPanel = panel, let view = contentView, hudPanel.isVisible else { return }
        timer?.invalidate()
        timer = nil
        view.isFinished = true
        view.pulseDot.removeAnimation(forKey: "pulse")
        let tint = isError ? NSColor.systemOrange : NSColor.systemGreen
        view.pulseDot.backgroundColor = tint.cgColor
        view.blur.layer?.borderColor = tint.withAlphaComponent(0.55).cgColor
        view.stepBadge.stringValue = isError
            ? (isChinese ? "已中断" : "Stopped")
            : (isChinese ? "已完成" : "Done")
        view.stepBadge.textColor = tint
        view.stepBadge.layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor
        view.titleLabel.stringValue = summary
        updateElapsedLabel(in: view)

        let frame = resolvedHUDFrame(width: 320, height: 38, targetCGFrame: targetCGFrame)
        hudPanel.setFrame(frame, display: true)
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.layoutSubviews(hasDetail: false, showStop: false)

        dismissWork?.cancel()
        let work = DispatchWorkItem {
            hide()
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: work)
    }

    static func hide() {
        dismissWork?.cancel()
        dismissWork = nil
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
    }

    private static func updateElapsedLabel(in view: HUDContentView) {
        let elapsed = max(0, Date().timeIntervalSince(view.startedAt))
        view.timerLabel.stringValue = String(format: "%.1fs", elapsed)
    }

    private static func resolvedHUDFrame(
        width: CGFloat,
        height: CGFloat,
        targetCGFrame: CGRect?
    ) -> NSRect {
        let primaryH = AXWindowHelper.primaryScreenHeight
        let targetAppKitRect: CGRect? = targetCGFrame.map { cg in
            let appKitY = primaryH > 0 ? (primaryH - cg.origin.y - cg.height) : cg.origin.y
            return CGRect(x: cg.origin.x, y: appKitY, width: cg.width, height: cg.height)
        }
        let hostScreen: NSScreen? = {
            if let r = targetAppKitRect {
                return NSScreen.screens.max {
                    $0.visibleFrame.intersection(r).width * $0.visibleFrame.intersection(r).height
                        < $1.visibleFrame.intersection(r).width * $1.visibleFrame.intersection(r).height
                } ?? NSScreen.main
            }
            return NSScreen.main ?? NSScreen.screens.first
        }()
        let visible = hostScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let desiredX: CGFloat
        let desiredY: CGFloat
        if let r = targetAppKitRect, r.width > 120, r.height > 80 {
            desiredX = r.midX - width / 2
            desiredY = r.maxY - height - 10
        } else {
            desiredX = visible.midX - width / 2
            desiredY = visible.maxY - height - 12
        }
        let clampedX = min(max(visible.minX + 12, desiredX), visible.maxX - width - 12)
        let clampedY = min(max(visible.minY + 12, desiredY), visible.maxY - height - 8)
        return NSRect(x: clampedX.rounded(), y: clampedY.rounded(), width: width, height: height)
    }
}
