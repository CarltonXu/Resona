import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import QuartzCore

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
                if let src = CGEventSource(stateID: .hidSystemState) {
                    movePointerSmoothly(to: pt, src: src)
                }
                Task { @MainActor in
                    DesktopCursorAura.pulseAction(atCGPoint: pt)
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

    private static func movePointerSmoothly(to pt: CGPoint, src: CGEventSource) {
        let current = CGEvent(source: nil)?.location ?? pt
        let dist = hypot(pt.x - current.x, pt.y - current.y)
        let steps = dist > 48 && dist < 3200 ? 5 : 1
        if steps > 1 {
            for i in 1..<steps {
                let rawT = Double(i) / Double(steps)
                let t = 1.0 - pow(1.0 - rawT, 2.2)
                let p = CGPoint(
                    x: current.x + (pt.x - current.x) * t,
                    y: current.y + (pt.y - current.y) * t
                )
                if let stepMove = CGEvent(
                    mouseEventSource: src,
                    mouseType: .mouseMoved,
                    mouseCursorPosition: p,
                    mouseButton: .left
                ) {
                    stepMove.setIntegerValueField(.eventSourceUserData, value: eventTag)
                    stepMove.post(tap: .cghidEventTap)
                }
                Thread.sleep(forTimeInterval: 0.007)
            }
        }
        if let move = CGEvent(
            mouseEventSource: src,
            mouseType: .mouseMoved,
            mouseCursorPosition: pt,
            mouseButton: .left
        ) {
            move.setIntegerValueField(.eventSourceUserData, value: eventTag)
            move.post(tap: .cghidEventTap)
        }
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
        guard let src = CGEventSource(stateID: .hidSystemState) else { return false }
        movePointerSmoothly(to: pt, src: src)
        Task { @MainActor in
            DesktopCursorAura.pulseAction(atCGPoint: pt)
            DesktopInkFlash.flashRipple(atCGPoint: pt, targetCGRect: targetCGRect, label: label)
        }
        Thread.sleep(forTimeInterval: 0.008)

        let tapCount = max(1, min(2, clicks))
        for clickState in 1...tapCount {
            guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
            else { return false }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            down.setIntegerValueField(.eventSourceUserData, value: eventTag)
            up.setIntegerValueField(.eventSourceUserData, value: eventTag)
            down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.010)
            up.post(tap: .cghidEventTap)
            if clickState < tapCount {
                Thread.sleep(forTimeInterval: 0.018)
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
                if let src = CGEventSource(stateID: .hidSystemState) {
                    movePointerSmoothly(to: pt, src: src)
                }
                Task { @MainActor in
                    DesktopCursorAura.pulseAction(atCGPoint: pt)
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
                Thread.sleep(forTimeInterval: 0.06)
            }
        }
        activateIfNeeded(pid: snapshot.pid > 0 ? snapshot.pid : nil)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(cleanText, forType: .string)
        Thread.sleep(forTimeInterval: 0.04)
        let pasted = pressKey("cmd+v", pid: nil)
        if wantsEnter {
            Thread.sleep(forTimeInterval: 0.05)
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
           let src = CGEventSource(stateID: .hidSystemState) {
            let pt = CGPoint(x: frame.midX, y: frame.midY)
            let arrow = direction == "up" ? "↑" : "↓"
            movePointerSmoothly(to: pt, src: src)
            Task { @MainActor in
                DesktopCursorAura.pulseAction(atCGPoint: pt)
                DesktopInkFlash.flashRipple(atCGPoint: pt, label: arrow)
            }
            Thread.sleep(forTimeInterval: 0.012)
        } else {
            Task { @MainActor in
                DesktopCursorAura.pulseAction()
            }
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
        Task { @MainActor in
            DesktopCursorAura.pulseAction()
        }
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

/// Persistent click-through cursor halo tracking the live pointer while Freefall
/// automates desktop UI: spins an orbital arc when thinking/observing and emits
/// expanding cyan/emerald sonar rings on clicks, typing, scrolling, and shortcuts.
@MainActor
enum DesktopCursorAura {
    enum Phase {
        case observing
        case planning
        case acting
        case confirming
        case completed
        case failed

        var color: NSColor {
            switch self {
            case .observing: return NSColor.systemCyan
            case .planning: return NSColor.systemTeal
            case .acting: return NSColor.systemCyan
            case .confirming: return NSColor.systemOrange
            case .completed: return NSColor.systemGreen
            case .failed: return NSColor.systemRed
            }
        }
    }

    private final class AuraPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            frameRect
        }
    }

    private final class AuraView: NSView {
        let glowRing = CAShapeLayer()
        let baseRing = CAShapeLayer()
        let orbitArc = CAShapeLayer()
        let pulseRing = CAShapeLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            guard let root = layer else { return }

            let center = CGPoint(x: frameRect.width / 2, y: frameRect.height / 2)

            let glowDiameter: CGFloat = 34
            glowRing.frame = CGRect(
                x: center.x - glowDiameter / 2,
                y: center.y - glowDiameter / 2,
                width: glowDiameter,
                height: glowDiameter
            )
            glowRing.path = CGPath(ellipseIn: CGRect(origin: .zero, size: glowRing.frame.size), transform: nil)
            glowRing.fillColor = NSColor.systemCyan.withAlphaComponent(0.10).cgColor
            glowRing.strokeColor = NSColor.systemCyan.withAlphaComponent(0.28).cgColor
            glowRing.lineWidth = 4.0
            root.addSublayer(glowRing)

            let baseDiameter: CGFloat = 24
            baseRing.frame = CGRect(
                x: center.x - baseDiameter / 2,
                y: center.y - baseDiameter / 2,
                width: baseDiameter,
                height: baseDiameter
            )
            baseRing.path = CGPath(ellipseIn: CGRect(origin: .zero, size: baseRing.frame.size), transform: nil)
            baseRing.fillColor = nil
            baseRing.strokeColor = NSColor.systemCyan.withAlphaComponent(0.70).cgColor
            baseRing.lineWidth = 1.8
            root.addSublayer(baseRing)

            let orbitDiameter: CGFloat = 32
            orbitArc.frame = CGRect(
                x: center.x - orbitDiameter / 2,
                y: center.y - orbitDiameter / 2,
                width: orbitDiameter,
                height: orbitDiameter
            )
            orbitArc.path = CGPath(ellipseIn: CGRect(origin: .zero, size: orbitArc.frame.size), transform: nil)
            orbitArc.fillColor = nil
            orbitArc.strokeColor = NSColor.systemCyan.cgColor
            orbitArc.lineWidth = 2.6
            orbitArc.lineCap = .round
            orbitArc.strokeStart = 0.0
            orbitArc.strokeEnd = 0.36
            root.addSublayer(orbitArc)

            let pulseDiameter: CGFloat = 46
            pulseRing.frame = CGRect(
                x: center.x - pulseDiameter / 2,
                y: center.y - pulseDiameter / 2,
                width: pulseDiameter,
                height: pulseDiameter
            )
            pulseRing.path = CGPath(ellipseIn: CGRect(origin: .zero, size: pulseRing.frame.size), transform: nil)
            pulseRing.fillColor = nil
            pulseRing.strokeColor = NSColor.systemCyan.cgColor
            pulseRing.lineWidth = 2.4
            pulseRing.opacity = 0
            root.addSublayer(pulseRing)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("unused") }
    }

    private static let auraSize: CGFloat = 78
    private static var panel: AuraPanel?
    private static var auraView: AuraView?
    private static var followTimer: Timer?
    private static var dismissWork: DispatchWorkItem?
    private static var currentPhase: Phase = .observing
    private static var displayGeneration: UInt64 = 0

    static func start(phase: Phase = .observing) {
        dismissWork?.cancel()
        dismissWork = nil
        displayGeneration &+= 1
        currentPhase = phase

        let mouse = NSEvent.mouseLocation
        let frame = NSRect(
            x: (mouse.x - auraSize / 2).rounded(),
            y: (mouse.y - auraSize / 2).rounded(),
            width: auraSize,
            height: auraSize
        )
        let p: AuraPanel
        let v: AuraView
        if let existing = panel, let existingView = auraView {
            p = existing
            v = existingView
        } else {
            let created = AuraPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.hidesOnDeactivate = false
            created.canHide = false
            created.ignoresMouseEvents = true
            created.level = .floating
            created.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
            let view = AuraView(frame: NSRect(origin: .zero, size: frame.size))
            created.contentView = view
            panel = created
            auraView = view
            p = created
            v = view
        }

        p.setFrame(frame, display: false)
        p.alphaValue = 1.0
        applyPhaseAppearance(phase, in: v)
        startOrbitAnimation(in: v)
        p.orderFrontRegardless()

        if followTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
                Task { @MainActor in
                    updateCursorPosition()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            followTimer = timer
        }
    }

    static func setPhase(_ phase: Phase) {
        currentPhase = phase
        if panel == nil || panel?.isVisible == false {
            start(phase: phase)
            return
        }
        guard let v = auraView else { return }
        applyPhaseAppearance(phase, in: v)
    }

    static func pulseAction(atCGPoint cgPoint: CGPoint? = nil) {
        if panel == nil || panel?.isVisible == false {
            start(phase: .acting)
        }
        if let cgPoint {
            let primaryH = AXWindowHelper.primaryScreenHeight
            let appKitY = primaryH > 0 ? (primaryH - cgPoint.y) : cgPoint.y
            let frame = NSRect(
                x: (cgPoint.x - auraSize / 2).rounded(),
                y: (appKitY - auraSize / 2).rounded(),
                width: auraSize,
                height: auraSize
            )
            panel?.setFrame(frame, display: true)
        }
        currentPhase = .acting
        guard let v = auraView else { return }
        applyPhaseAppearance(.acting, in: v)
        triggerImpactPulse(color: Phase.acting.color, in: v)
    }

    static func finish(isError: Bool) {
        guard let p = panel, let v = auraView, p.isVisible else { return }
        let phase: Phase = isError ? .failed : .completed
        currentPhase = phase
        v.orbitArc.removeAnimation(forKey: "spinOrbit")
        v.orbitArc.isHidden = true
        applyPhaseAppearance(phase, in: v)
        triggerImpactPulse(color: phase.color, in: v)

        dismissWork?.cancel()
        let generation = displayGeneration
        let work = DispatchWorkItem {
            guard generation == displayGeneration,
                  let activePanel = panel, activePanel.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                activePanel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    guard generation == displayGeneration else { return }
                    hide()
                }
            })
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
    }

    static func hide() {
        displayGeneration &+= 1
        dismissWork?.cancel()
        dismissWork = nil
        followTimer?.invalidate()
        followTimer = nil
        if let v = auraView {
            v.orbitArc.removeAnimation(forKey: "spinOrbit")
            v.pulseRing.removeAllAnimations()
        }
        panel?.orderOut(nil)
    }

    private static func updateCursorPosition() {
        guard let p = panel, p.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        let targetOrigin = NSPoint(
            x: (mouse.x - auraSize / 2).rounded(),
            y: (mouse.y - auraSize / 2).rounded()
        )
        if abs(targetOrigin.x - p.frame.origin.x) >= 0.5 || abs(targetOrigin.y - p.frame.origin.y) >= 0.5 {
            p.setFrameOrigin(targetOrigin)
        }
    }

    private static func applyPhaseAppearance(_ phase: Phase, in v: AuraView) {
        let c = phase.color
        v.glowRing.fillColor = c.withAlphaComponent(0.12).cgColor
        v.glowRing.strokeColor = c.withAlphaComponent(0.32).cgColor
        v.baseRing.strokeColor = c.withAlphaComponent(0.76).cgColor
        v.orbitArc.strokeColor = c.cgColor
        if phase != .completed && phase != .failed {
            v.orbitArc.isHidden = false
            startOrbitAnimation(in: v)
        }
    }

    private static func startOrbitAnimation(in v: AuraView) {
        guard v.orbitArc.animation(forKey: "spinOrbit") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0.0
        spin.toValue = Double.pi * 2.0
        spin.duration = 0.95
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        v.orbitArc.add(spin, forKey: "spinOrbit")
    }

    private static func triggerImpactPulse(color: NSColor, in v: AuraView) {
        v.pulseRing.removeAllAnimations()
        v.pulseRing.strokeColor = color.cgColor
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.52
        scale.toValue = 1.48
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.95
        opacity.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 0.48
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        v.pulseRing.add(group, forKey: "impact")
    }
}

/// Freefall-style floating desktop action HUD pill anchored smoothly beside the
/// live mouse cursor (`ignoresMouseEvents = true` so `CGEvent` targets never collide).
/// Displays live step progress, rolling execution trace, and streaming/final result preview.
@MainActor
enum DesktopActionHUD {
    struct TraceEntry {
        enum Kind {
            case running
            case done
            case failed

            var symbol: String {
                switch self {
                case .running: return "⚡"
                case .done: return "✓"
                case .failed: return "✕"
                }
            }

            var color: NSColor {
                switch self {
                case .running: return NSColor.systemCyan
                case .done: return NSColor.systemGreen
                case .failed: return NSColor.systemOrange
                }
            }
        }

        let id: UUID
        var kind: Kind
        var text: String
    }

    private final class HUDPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            frameRect
        }
    }

    private final class HUDContentView: NSView {
        let blur = NSVisualEffectView()
        let pulseDot = CALayer()
        let stepBadge = NSTextField(labelWithString: "")
        let titleLabel = NSTextField(labelWithString: "")
        let timerLabel = NSTextField(labelWithString: "")
        let killHintLabel = NSTextField(labelWithString: "")
        let progressTrack = CALayer()
        let progressFill = CALayer()
        let traceLabels: [NSTextField] = (0..<3).map { _ in NSTextField(labelWithString: "") }
        let previewBox = CALayer()
        let previewLabel = NSTextField(wrappingLabelWithString: "")

        var startedAt = Date()
        var isFinished = false
        var progressFraction: CGFloat = 0.14

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true

            blur.material = .hudWindow
            blur.state = .active
            blur.blendingMode = .behindWindow
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 14
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 1.0
            blur.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.50).cgColor
            blur.autoresizingMask = [.width, .height]
            blur.frame = bounds
            addSubview(blur)

            pulseDot.cornerRadius = 4
            pulseDot.backgroundColor = NSColor.systemCyan.cgColor
            blur.layer?.addSublayer(pulseDot)

            stepBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            stepBadge.textColor = NSColor.systemCyan
            stepBadge.alignment = .center
            stepBadge.wantsLayer = true
            stepBadge.layer?.backgroundColor = NSColor.systemCyan.withAlphaComponent(0.16).cgColor
            stepBadge.layer?.cornerRadius = 5
            stepBadge.lineBreakMode = .byTruncatingTail
            blur.addSubview(stepBadge)

            timerLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            timerLabel.textColor = .secondaryLabelColor
            timerLabel.alignment = .right
            blur.addSubview(timerLabel)

            killHintLabel.font = .systemFont(ofSize: 10, weight: .semibold)
            killHintLabel.textColor = .secondaryLabelColor
            killHintLabel.alignment = .center
            killHintLabel.wantsLayer = true
            killHintLabel.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
            killHintLabel.layer?.cornerRadius = 5
            blur.addSubview(killHintLabel)

            progressTrack.cornerRadius = 1.5
            progressTrack.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            blur.layer?.addSublayer(progressTrack)

            progressFill.cornerRadius = 1.5
            progressFill.backgroundColor = NSColor.systemCyan.cgColor
            progressTrack.addSublayer(progressFill)

            titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            titleLabel.textColor = .labelColor
            titleLabel.lineBreakMode = .byTruncatingTail
            blur.addSubview(titleLabel)

            for lbl in traceLabels {
                lbl.font = .systemFont(ofSize: 10.5, weight: .regular)
                lbl.textColor = .secondaryLabelColor
                lbl.lineBreakMode = .byTruncatingMiddle
                lbl.isHidden = true
                blur.addSubview(lbl)
            }

            previewBox.cornerRadius = 8
            previewBox.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            blur.layer?.addSublayer(previewBox)

            previewLabel.font = .systemFont(ofSize: 11, weight: .regular)
            previewLabel.textColor = .labelColor
            previewLabel.maximumNumberOfLines = 3
            previewLabel.lineBreakMode = .byTruncatingTail
            previewLabel.isHidden = true
            blur.addSubview(previewLabel)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("unused") }

        func requiredSize(traceCount: Int, previewText: String) -> NSSize {
            let cleanPreview = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasPreview = !cleanPreview.isEmpty
            let width: CGFloat = hasPreview ? 332 : 308
            var height: CGFloat = 58 // top row + progress bar + active title + paddings
            if traceCount > 0 {
                height += 4 + CGFloat(min(3, traceCount)) * 16
            }
            if hasPreview {
                let measured = (cleanPreview as NSString).boundingRect(
                    with: NSSize(width: width - 38, height: 60),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular)]
                )
                let boxH = min(58, max(26, ceil(measured.height) + 12))
                height += 6 + boxH
            }
            return NSSize(width: width, height: ceil(height))
        }

        func layoutContents(traces: [TraceEntry], previewText: String, showKillHint: Bool) {
            let w = bounds.width
            let h = bounds.height
            blur.frame = bounds

            var y = h - 24
            pulseDot.frame = CGRect(x: 12, y: y + 4, width: 8, height: 8)
            stepBadge.frame = CGRect(x: 26, y: y - 1, width: 68, height: 18)

            let hintW: CGFloat = showKillHint ? 62 : 0
            if showKillHint {
                killHintLabel.isHidden = false
                killHintLabel.frame = CGRect(x: w - hintW - 10, y: y - 1, width: hintW, height: 18)
            } else {
                killHintLabel.isHidden = true
            }

            let timerW: CGFloat = 42
            let timerX = w - (showKillHint ? hintW + 16 : 12) - timerW
            timerLabel.frame = CGRect(x: timerX, y: y, width: timerW, height: 16)

            y -= 8
            let trackW = max(80, w - 24)
            progressTrack.frame = CGRect(x: 12, y: y, width: trackW, height: 3)
            let clampedProg = min(1.0, max(0.06, progressFraction))
            progressFill.frame = CGRect(x: 0, y: 0, width: (trackW * clampedProg).rounded(), height: 3)

            y -= 20
            titleLabel.frame = CGRect(x: 12, y: y, width: w - 24, height: 16)

            let shownTraces = Array(traces.suffix(3))
            if !shownTraces.isEmpty {
                y -= 4
                for idx in traceLabels.indices {
                    if idx < shownTraces.count {
                        let entry = shownTraces[idx]
                        y -= 16
                        let lbl = traceLabels[idx]
                        lbl.isHidden = false
                        let attr = NSMutableAttributedString(
                            string: "\(entry.kind.symbol) ",
                            attributes: [
                                .foregroundColor: entry.kind.color,
                                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                            ]
                        )
                        attr.append(NSAttributedString(
                            string: entry.text,
                            attributes: [
                                .foregroundColor: entry.kind == .running
                                    ? NSColor.labelColor
                                    : NSColor.secondaryLabelColor,
                                .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
                            ]
                        ))
                        lbl.attributedStringValue = attr
                        lbl.frame = CGRect(x: 12, y: y, width: w - 24, height: 15)
                    } else {
                        traceLabels[idx].isHidden = true
                    }
                }
            } else {
                for lbl in traceLabels { lbl.isHidden = true }
            }

            let cleanPreview = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanPreview.isEmpty {
                let boxH = max(24, y - 16)
                previewBox.isHidden = false
                previewBox.frame = CGRect(x: 12, y: 10, width: w - 24, height: boxH)
                previewLabel.isHidden = false
                previewLabel.stringValue = cleanPreview
                previewLabel.frame = CGRect(x: 19, y: 14, width: w - 38, height: max(14, boxH - 8))
            } else {
                previewBox.isHidden = true
                previewLabel.isHidden = true
            }
        }
    }

    private static var panel: HUDPanel?
    private static var voicePanel: HUDPanel?
    private static var contentView: HUDContentView?
    private static var clockTimer: Timer?
    private static var followTimer: Timer?
    private static var dismissWork: DispatchWorkItem?
    private static var activeStartedAt = Date()
    private static var traces: [TraceEntry] = []
    private static var livePreviewText = ""
    private static var currentStepNumber = 1
    private static var currentTotalBudget = 8
    private static var currentTitle = ""
    private static var currentIsChinese = true
    private static var isFinishedState = false
    private static var displayGeneration: UInt64 = 0

    private static func makeCursorPanel(size: NSSize) -> HUDPanel {
        let created = HUDPanel(
            contentRect: NSRect(origin: cursorHUDOrigin(for: size), size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.canHide = false
        created.ignoresMouseEvents = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        return created
    }

    static func setVoiceBadge(_ badge: NSView?) {
        guard let badge else {
            voicePanel?.orderOut(nil)
            voicePanel = nil
            if panel?.isVisible != true { stopFollowing() }
            return
        }
        let size = badge.fittingSize
        let overlay = voicePanel ?? makeCursorPanel(size: size)
        voicePanel = overlay
        if overlay.contentView !== badge { overlay.contentView = badge }
        if overlay.frame.size != size { overlay.setContentSize(size) }
        showVoiceBadgeIfIdle()
    }

    private static func showVoiceBadgeIfIdle() {
        guard let overlay = voicePanel, panel?.isVisible != true else { return }
        overlay.setFrameOrigin(cursorHUDOrigin(for: overlay.frame.size))
        if !overlay.isVisible { overlay.orderFrontRegardless() }
        startFollowing()
    }

    static func beginRun(isChinese: Bool = true) {
        dismissWork?.cancel()
        dismissWork = nil
        displayGeneration &+= 1
        traces = []
        livePreviewText = ""
        currentStepNumber = 1
        currentTotalBudget = 8
        currentIsChinese = isChinese
        isFinishedState = false
        activeStartedAt = Date()
        DesktopCursorAura.start(phase: .observing)
    }

    static func recordStep(
        id: UUID = UUID(),
        kind: TraceEntry.Kind = .running,
        text: String
    ) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if let idx = traces.firstIndex(where: { $0.id == id }) {
            traces[idx].kind = kind
            traces[idx].text = clean
        } else {
            if traces.count >= 12 { traces.removeFirst() }
            traces.append(TraceEntry(id: id, kind: kind, text: clean))
        }
        if let view = contentView, let p = panel, p.isVisible, !isFinishedState {
            relayout(panel: p, view: view, showKillHint: true)
        }
    }

    static func completeStep(id: UUID, success: Bool, detail: String? = nil) {
        guard let idx = traces.firstIndex(where: { $0.id == id }) else { return }
        traces[idx].kind = success ? .done : .failed
        if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            traces[idx].text = "\(traces[idx].text) · \(detail.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        if let view = contentView, let p = panel, p.isVisible, !isFinishedState {
            relayout(panel: p, view: view, showKillHint: true)
        }
    }

    static func updatePreview(_ text: String) {
        let clean = DesktopHUDFormatter.cleanResultPreview(text, maxChars: 130)
        guard clean != livePreviewText else { return }
        livePreviewText = clean
        if let view = contentView, let p = panel, p.isVisible {
            relayout(panel: p, view: view, showKillHint: !isFinishedState)
        }
    }

    static func show(
        stepNumber: Int,
        title: String,
        detail: String? = nil,
        startedAt: Date? = nil,
        targetCGFrame: CGRect? = nil,
        isChinese: Bool = true,
        phase: DesktopCursorAura.Phase = .planning,
        onStop: (@MainActor () -> Void)? = nil
    ) {
        _ = targetCGFrame
        _ = onStop
        dismissWork?.cancel()
        dismissWork = nil
        displayGeneration &+= 1

        if let startedAt {
            activeStartedAt = startedAt
        }
        currentStepNumber = max(1, stepNumber)
        currentIsChinese = isChinese
        isFinishedState = false

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        currentTitle = cleanDetail.isEmpty ? cleanTitle : "\(cleanTitle) · \(cleanDetail)"

        let hudPanel: HUDPanel
        let view: HUDContentView
        if let existing = panel, let existingView = contentView {
            hudPanel = existing
            view = existingView
        } else {
            let initialSize = NSSize(width: 308, height: 64)
            let created = makeCursorPanel(size: initialSize)
            let v = HUDContentView(frame: NSRect(origin: .zero, size: initialSize))
            created.contentView = v
            panel = created
            contentView = v
            hudPanel = created
            view = v
        }

        view.startedAt = activeStartedAt
        view.isFinished = false
        view.progressFraction = min(0.92, max(0.14, CGFloat(currentStepNumber) / CGFloat(max(currentTotalBudget, currentStepNumber + 1))))
        view.blur.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.50).cgColor
        view.pulseDot.backgroundColor = NSColor.systemCyan.cgColor
        view.progressFill.backgroundColor = NSColor.systemCyan.cgColor
        if view.pulseDot.animation(forKey: "pulse") == nil {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1.0
            anim.toValue = 0.25
            anim.duration = 0.6
            anim.autoreverses = true
            anim.repeatCount = .infinity
            view.pulseDot.add(anim, forKey: "pulse")
        }

        view.stepBadge.stringValue = isChinese ? "第 \(currentStepNumber) 步" : "Step \(currentStepNumber)"
        view.stepBadge.textColor = NSColor.systemCyan
        view.stepBadge.layer?.backgroundColor = NSColor.systemCyan.withAlphaComponent(0.16).cgColor
        view.titleLabel.stringValue = currentTitle
        view.killHintLabel.stringValue = isChinese ? "Esc×2 急停" : "Esc×2 Stop"
        updateElapsedLabel(in: view)

        let wasHidden = !hudPanel.isVisible
        voicePanel?.orderOut(nil)
        relayout(panel: hudPanel, view: view, showKillHint: true, snap: wasHidden)
        hudPanel.alphaValue = 1.0
        hudPanel.orderFrontRegardless()

        ensureTimers()
        DesktopCursorAura.setPhase(phase)
    }

    static func finish(
        summary: String,
        isError: Bool = false,
        targetCGFrame: CGRect? = nil,
        isChinese: Bool = true
    ) {
        _ = targetCGFrame
        DesktopCursorAura.finish(isError: isError)

        let cleanSummary = DesktopHUDFormatter.cleanResultPreview(summary, maxChars: 130)
        if panel == nil {
            show(stepNumber: max(1, currentStepNumber), title: cleanSummary, isChinese: isChinese)
        }
        guard let hudPanel = panel, let view = contentView else { return }

        isFinishedState = true
        clockTimer?.invalidate()
        clockTimer = nil
        view.isFinished = true
        view.pulseDot.removeAnimation(forKey: "pulse")

        let tint = isError ? NSColor.systemOrange : NSColor.systemGreen
        view.pulseDot.backgroundColor = tint.cgColor
        view.blur.layer?.borderColor = tint.withAlphaComponent(0.55).cgColor
        view.progressFill.backgroundColor = tint.cgColor
        view.progressFraction = 1.0
        view.stepBadge.stringValue = isError
            ? (isChinese ? "已中断" : "Stopped")
            : (isChinese ? "已完成" : "Done")
        view.stepBadge.textColor = tint
        view.stepBadge.layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor

        let completedCount = traces.filter { $0.kind == .done }.count
        currentTitle = isError
            ? (isChinese ? "操作已终止" : "Action interrupted")
            : (completedCount > 0
                ? (isChinese ? "已完成 · 共 \(completedCount) 项动作" : "Completed · \(completedCount) actions")
                : (isChinese ? "处理完成" : "Completed"))
        view.titleLabel.stringValue = currentTitle
        if !cleanSummary.isEmpty {
            livePreviewText = cleanSummary
        }
        updateElapsedLabel(in: view)
        relayout(panel: hudPanel, view: view, showKillHint: false, snap: false)
        voicePanel?.orderOut(nil)
        startFollowing()
        hudPanel.alphaValue = 1.0
        hudPanel.orderFrontRegardless()

        dismissWork?.cancel()
        let generation = displayGeneration
        let work = DispatchWorkItem {
            guard generation == displayGeneration,
                  let active = panel, active.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                active.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    guard generation == displayGeneration else { return }
                    hide()
                }
            })
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 2.4 : 2.9), execute: work)
    }

    static func dismissFinishedResult() {
        if isFinishedState { hide() }
    }

    static func hide() {
        displayGeneration &+= 1
        dismissWork?.cancel()
        dismissWork = nil
        clockTimer?.invalidate()
        clockTimer = nil
        stopFollowing()
        isFinishedState = false
        panel?.orderOut(nil)
        DesktopCursorAura.hide()
        showVoiceBadgeIfIdle()
    }

    private static func ensureTimers() {
        if clockTimer == nil {
            let ct = Timer(timeInterval: 0.1, repeats: true) { _ in
                Task { @MainActor in
                    guard let v = contentView, !v.isFinished else { return }
                    updateElapsedLabel(in: v)
                }
            }
            RunLoop.main.add(ct, forMode: .common)
            clockTimer = ct
        }
        startFollowing()
    }

    private static func stopFollowing() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private static func startFollowing() {
        if followTimer == nil {
            let ft = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
                Task { @MainActor in
                    followCursorPosition()
                }
            }
            RunLoop.main.add(ft, forMode: .common)
            followTimer = ft
        }
    }

    private static func relayout(
        panel hudPanel: HUDPanel,
        view: HUDContentView,
        showKillHint: Bool,
        snap: Bool = false
    ) {
        let size = view.requiredSize(traceCount: traces.count, previewText: livePreviewText)
        let origin = snap
            ? cursorHUDOrigin(for: size)
            : smoothedOrigin(from: hudPanel.frame.origin, target: cursorHUDOrigin(for: size), factor: 0.55)
        let frame = NSRect(origin: origin, size: size)
        hudPanel.setFrame(frame, display: true)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutContents(traces: traces, previewText: livePreviewText, showKillHint: showKillHint)
    }

    private static func followCursorPosition() {
        guard let hudPanel = panel?.isVisible == true ? panel : voicePanel,
              hudPanel.isVisible else { return }
        let target = cursorHUDOrigin(for: hudPanel.frame.size)
        let smoothed = smoothedOrigin(from: hudPanel.frame.origin, target: target, factor: 0.42)
        if abs(smoothed.x - hudPanel.frame.origin.x) >= 0.5 || abs(smoothed.y - hudPanel.frame.origin.y) >= 0.5 {
            hudPanel.setFrameOrigin(smoothed)
        }
    }

    private static func smoothedOrigin(from current: NSPoint, target: NSPoint, factor: CGFloat) -> NSPoint {
        let dx = target.x - current.x
        let dy = target.y - current.y
        if hypot(dx, dy) > 220 {
            return target
        }
        if hypot(dx, dy) < 1.2 {
            return target
        }
        return NSPoint(x: (current.x + dx * factor).rounded(), y: (current.y + dy * factor).rounded())
    }

    private static func cursorHUDOrigin(for size: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = DesktopCursorGeometryPolicy.hudOrigin(
            cursorAppKitPoint: PetPoint(x: Double(mouse.x), y: Double(mouse.y)),
            panelSize: PetSize(width: Double(size.width), height: Double(size.height)),
            visibleFrame: PetRect(
                origin: PetPoint(x: Double(visible.origin.x), y: Double(visible.origin.y)),
                size: PetSize(width: Double(visible.size.width), height: Double(visible.size.height))
            )
        )
        return NSPoint(x: origin.x, y: origin.y)
    }

    private static func updateElapsedLabel(in view: HUDContentView) {
        let elapsed = max(0, Date().timeIntervalSince(view.startedAt))
        view.timerLabel.stringValue = String(format: "%.1fs", elapsed)
    }
}
