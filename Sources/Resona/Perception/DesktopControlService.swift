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

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXSearchField", "AXTextArea",
        "AXComboBox", "AXTab", "AXMenuItem", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXDisclosureTriangle", "AXMenuButton",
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
            let placement = AttachPlacement(
                windowID: candidate.windowID,
                edge: .right,
                side: .outside,
                spriteOrigin: PetPoint(x: candidate.frame.maxX + 6, y: candidate.frame.maxY - 90),
                alongRatio: 0.24,
                distance: 0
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
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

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
        let maxNodes = 550
        let deadline = Date().addingTimeInterval(0.32)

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

        func walk(_ el: AXUIElement, depth: Int, inWebArea: Bool) {
            guard visited < maxNodes, depth <= 20, Date() < deadline, elements.count < 60 else { return }
            visited += 1

            let b1 = readBatch(el, firstAttrs)
            let role = (b1[0] as? String) ?? ""
            let subrole = (b1[1] as? String) ?? ""
            let rect = cgRect(pos: b1[2], size: b1[3])

            if role == "AXScrollBar" || role == "AXMenuBar" {
                return
            }
            let isSecure = subrole == "AXSecureTextField" || role == "AXSecureTextField"
            if isSecure {
                if let rect { secureRects.append(rect) }
                // Never inspect children or read values of password fields!
                if let rect {
                    elements.append(DesktopElementEntry(
                        id: nextID, role: role, name: "Password Field", value: nil,
                        x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                        isEnabled: true, isSecure: true, isInteractive: true
                    ))
                    elementRefs[nextID] = el
                    nextID += 1
                }
                return
            }

            let b2 = readBatch(el, detailAttrs)
            let title = (b2[0] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = (b2[1] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let placeholder = (b2[2] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let value = (b2[3] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let enabled = (b2[4] as? NSNumber)?.boolValue ?? true
            let children = (b2[5] as? [AXUIElement]) ?? []

            let bestName = [title, desc, placeholder, value ?? ""].first { !$0.isEmpty } ?? ""
            let web = inWebArea || role == "AXWebArea"

            let isListedInteractive = interactiveRoles.contains(role)
            let isUsefulWebText = web && contentCardRoles.contains(role) && bestName.count >= 4
            if (isListedInteractive || isUsefulWebText),
               let rect, !bestName.isEmpty || role == "AXTextField" || role == "AXSearchField" {
                // Skip elements off-window or tiny 1px trackers
                let inWindow = winFrame.map { $0.intersects(rect.insetBy(dx: 2, dy: 2)) } ?? true
                if inWindow {
                    let entry = DesktopElementEntry(
                        id: nextID, role: role, name: bestName, value: value,
                        x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                        isEnabled: enabled, isSecure: false, isInteractive: isListedInteractive
                    )
                    elements.append(entry)
                    elementRefs[nextID] = el
                    nextID += 1
                }
            }

            let ordered = children.count > 50 ? Array(children.prefix(50)) : children
            for child in ordered {
                if visited >= maxNodes || elements.count >= 60 { break }
                walk(child, depth: depth + 1, inWebArea: web)
            }
        }

        walk(rootWindow, depth: 0, inWebArea: false)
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

    static func pressElement(id: Int, in snapshot: DesktopWindowSnapshot) -> Bool {
        guard let el = snapshot.elementRefs[id] else { return false }
        if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
            return true
        }
        guard let entry = snapshot.elements.first(where: { $0.id == id }) else { return false }
        return clickPoint(x: entry.centerX, y: entry.centerY, pid: snapshot.pid)
    }

    static func clickPoint(x: Double, y: Double, pid: pid_t? = nil) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if let pid, let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [])
        }
        let pt = CGPoint(x: x, y: y)
        guard let src = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left),
              let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
              let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
        else { return false }
        for ev in [move, down, up] {
            ev.setIntegerValueField(.eventSourceUserData, value: eventTag)
            ev.post(tap: .cghidEventTap)
        }
        return true
    }

    static func typeText(elementID: Int?, text: String, in snapshot: DesktopWindowSnapshot) -> Bool {
        let wantsEnter = text.hasSuffix("\n")
        let cleanText = wantsEnter ? String(text.dropLast()) : text
        if let elementID, let el = snapshot.elementRefs[elementID] {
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
        if snapshot.pid > 0, let app = NSRunningApplication(processIdentifier: snapshot.pid) {
            app.activate(options: [])
        }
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

    static func scroll(direction: String, lines: Int) -> Bool {
        guard AXIsProcessTrusted() else { return false }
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
        if let pid, let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [])
        }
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
