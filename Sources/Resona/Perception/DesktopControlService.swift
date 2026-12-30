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
        let maxNodes = 950
        let maxElements = 85
        let maxDepth = 42
        let deadline = Date().addingTimeInterval(0.35)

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
            let probeDeadline = Date().addingTimeInterval(0.18)
            while idx < queue.count, probeCount < 320, Date() < probeDeadline {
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
            Thread.sleep(forTimeInterval: 0.05)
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
            Thread.sleep(forTimeInterval: 0.055)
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

        if preferCoordinateClick, let entry,
           clickPoint(x: entry.centerX, y: entry.centerY, pid: snapshot.pid) {
            return true
        }
        if let el, supportsAXPress(el) {
            activateIfNeeded(pid: snapshot.pid > 0 ? snapshot.pid : nil)
            if let entry {
                let pt = CGPoint(x: entry.centerX, y: entry.centerY)
                let rect = CGRect(x: entry.x, y: entry.y, width: entry.width, height: entry.height)
                let tag = entry.name.isEmpty ? "#\(id)" : String(entry.name.prefix(14))
                Task { @MainActor in
                    DesktopInkFlash.flashRipple(atCGPoint: pt, targetCGRect: rect, label: tag)
                }
            }
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                return true
            }
        }
        guard let entry else { return false }
        let tag = entry.name.isEmpty ? "#\(id)" : String(entry.name.prefix(14))
        return clickPoint(
            x: entry.centerX,
            y: entry.centerY,
            pid: snapshot.pid,
            label: tag,
            targetCGRect: CGRect(x: entry.x, y: entry.y, width: entry.width, height: entry.height)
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
        Thread.sleep(forTimeInterval: 0.014)

        for clickState in 1...tapCount {
            guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
            else { return false }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            down.setIntegerValueField(.eventSourceUserData, value: eventTag)
            up.setIntegerValueField(.eventSourceUserData, value: eventTag)
            down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.018)
            up.post(tap: .cghidEventTap)
            if clickState < tapCount {
                Thread.sleep(forTimeInterval: 0.025)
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
/// CGEvent target coordinates so automated clicks, typing, and element highlights
/// stay visibly transparent on screen without intercepting events or stealing focus.
@MainActor
private enum DesktopInkFlash {
    private static var ripplePanel: NSPanel?
    private static var boxPanel: NSPanel?
    private static var hideWork: DispatchWorkItem?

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
        let appKitY = primaryH > 0 ? (primaryH - cgPoint.y) : cgPoint.y
        let hasLabel = label.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let width: CGFloat = hasLabel ? 148 : 56
        let height: CGFloat = hasLabel ? 72 : 56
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

            let outerRect = CGRect(x: center.x - 20, y: center.y - 20, width: 40, height: 40)
            let ring = CAShapeLayer()
            ring.frame = outerRect
            ring.path = CGPath(ellipseIn: CGRect(origin: .zero, size: outerRect.size), transform: nil)
            ring.fillColor = NSColor.systemCyan.withAlphaComponent(0.16).cgColor
            ring.strokeColor = NSColor.systemCyan.withAlphaComponent(0.95).cgColor
            ring.lineWidth = 2.4
            root.addSublayer(ring)

            let dot = CAShapeLayer()
            dot.frame = CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)
            dot.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 8, height: 8), transform: nil)
            dot.fillColor = NSColor.systemCyan.cgColor
            root.addSublayer(dot)

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.45
            scale.toValue = 1.35
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 1.0
            opacity.toValue = 0.0
            let group = CAAnimationGroup()
            group.animations = [scale, opacity]
            group.duration = 0.42
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            ring.add(group, forKey: "ripple")

            if let label, !label.isEmpty {
                let text = CATextLayer()
                let clipped = String(label.prefix(14))
                let pillW: CGFloat = min(132, max(44, CGFloat(clipped.count) * 10 + 18))
                let pillH: CGFloat = 20
                let pillFrame = CGRect(
                    x: (frame.width - pillW) / 2,
                    y: center.y + 18,
                    width: pillW,
                    height: pillH
                )
                let pillBg = CALayer()
                pillBg.frame = pillFrame
                pillBg.cornerRadius = 10
                pillBg.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
                pillBg.borderWidth = 0.75
                pillBg.borderColor = NSColor.systemCyan.withAlphaComponent(0.8).cgColor
                root.addSublayer(pillBg)

                text.frame = CGRect(x: 6, y: 2.5, width: pillW - 12, height: 15)
                text.string = clipped
                text.fontSize = 11
                text.alignmentMode = .center
                text.truncationMode = .end
                text.contentsScale = p.backingScaleFactor
                text.foregroundColor = NSColor.white.cgColor
                pillBg.addSublayer(text)

                let pillFade = CABasicAnimation(keyPath: "opacity")
                pillFade.fromValue = 1.0
                pillFade.toValue = 0.0
                pillFade.beginTime = CACurrentMediaTime() + 0.18
                pillFade.duration = 0.28
                pillFade.fillMode = .forwards
                pillFade.isRemovedOnCompletion = false
                pillBg.add(pillFade, forKey: "fade")
            }
        }
        p.orderFrontRegardless()

        if let cgBox = targetCGRect, cgBox.width > 4, cgBox.height > 4, cgBox.width < 1600, cgBox.height < 1200 {
            let boxAppKitY = primaryH > 0 ? (primaryH - cgBox.origin.y - cgBox.height) : cgBox.origin.y
            let pad: CGFloat = 4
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
                outline.path = CGPath(roundedRect: inset, cornerWidth: 6, cornerHeight: 6, transform: nil)
                outline.fillColor = NSColor.systemCyan.withAlphaComponent(0.08).cgColor
                outline.strokeColor = NSColor.systemCyan.withAlphaComponent(0.85).cgColor
                outline.lineWidth = 2.0
                root.addSublayer(outline)

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.beginTime = CACurrentMediaTime() + 0.14
                fade.duration = 0.34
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
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.50, execute: work)
    }
}
