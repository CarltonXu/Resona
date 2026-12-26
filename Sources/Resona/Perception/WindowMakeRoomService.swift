import AppKit
import ApplicationServices
import Foundation

/// Temporarily slides/narrows an attached window left to make room for the
/// right-side Pet Chat drawer (`PetMakeRoomPlanner`), persisting original bounds
/// to `moved-window-restore.json` for crash-safe restoration (`moveBack`).
@MainActor
final class WindowMakeRoomService {
    private(set) var currentRecord: MovedWindowRecord?

    private var recordURL: URL {
        DataStoragePaths.currentRootURL.appendingPathComponent("moved-window-restore.json")
    }

    /// Restore any leftover window displaced before an unexpected termination.
    func restoreLeftoverOnLaunch() {
        guard AXIsProcessTrusted() else { return }
        if currentRecord == nil {
            currentRecord = loadRecordFromDisk()
        }
        if currentRecord != nil {
            moveBack()
        }
    }

    /// Slide/narrow the attached window when right-side space is tighter than `minChatWidth`.
    /// Returns `true` if the target window frame was moved/resized.
    @discardableResult
    func makeRoom(
        attached: AttachedWindowContext,
        attachedPID: Int32,
        attachedFrameAppKit: CGRect,
        screenVisibleAppKit: CGRect,
        preferredChatWidth: Double = PetMakeRoomPlanner.defaultPreferredChatWidth
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var effectiveHomeCG: CGRect?
        if let existing = currentRecord {
            if existing.pid == attachedPID,
               let win = matchingAXWindow(pid: attachedPID, expectedAppKitFrame: attachedFrameAppKit),
               let currentCG = Self.axCGFrame(win),
               PetMakeRoomPlanner.isStillWherePut(current: currentCG.petRect, record: existing) {
                effectiveHomeCG = CGRect(
                    x: existing.homeX,
                    y: existing.homeY,
                    width: existing.homeWidth,
                    height: existing.homeHeight
                )
            } else {
                moveBack()
            }
        }

        guard let win = matchingAXWindow(pid: attachedPID, expectedAppKitFrame: attachedFrameAppKit),
              !Self.isFullscreen(win),
              let liveCG = Self.axCGFrame(win)
        else { return false }
        let homeCG = effectiveHomeCG ?? liveCG

        let primaryHeight = Double(NSScreen.screens.first?.frame.height ?? 0)
        guard primaryHeight > 0 else { return false }

        let visibleCG = PetRect(
            origin: PetPoint(
                x: Double(screenVisibleAppKit.minX),
                y: primaryHeight - Double(screenVisibleAppKit.maxY)
            ),
            size: PetSize(
                width: Double(screenVisibleAppKit.width),
                height: Double(screenVisibleAppKit.height)
            )
        )
        let targetCG = PetRect(
            origin: PetPoint(x: Double(homeCG.origin.x), y: Double(homeCG.origin.y)),
            size: PetSize(width: Double(homeCG.size.width), height: Double(homeCG.size.height))
        )

        let plan = PetMakeRoomPlanner.plan(
            targetFrame: targetCG,
            visibleScreen: visibleCG,
            preferredChatWidth: preferredChatWidth
        )
        guard plan.changed || abs(plan.putFrame.origin.x - Double(liveCG.origin.x)) > 2
            || abs(plan.putFrame.size.width - Double(liveCG.size.width)) > 2
        else { return false }

        let putCG = CGRect(
            x: plan.putFrame.origin.x,
            y: plan.putFrame.origin.y,
            width: plan.putFrame.size.width,
            height: plan.putFrame.size.height
        )

        let initialRecord = MovedWindowRecord(
            pid: attachedPID,
            appName: attached.appName,
            homeX: Double(homeCG.origin.x),
            homeY: Double(homeCG.origin.y),
            homeWidth: Double(homeCG.size.width),
            homeHeight: Double(homeCG.size.height),
            putX: Double(putCG.origin.x),
            putY: Double(putCG.origin.y),
            putWidth: Double(putCG.size.width),
            putHeight: Double(putCG.size.height),
            movedAt: Date()
        )
        saveRecordToDisk(initialRecord)

        Self.setAXFrame(win, frame: putCG)

        // Read back true frame so min-width clamps enforced by the target app are tracked.
        let actualCG = Self.axCGFrame(win) ?? putCG
        let verifiedRecord = MovedWindowRecord(
            pid: initialRecord.pid,
            appName: initialRecord.appName,
            homeX: initialRecord.homeX,
            homeY: initialRecord.homeY,
            homeWidth: initialRecord.homeWidth,
            homeHeight: initialRecord.homeHeight,
            putX: Double(actualCG.origin.x),
            putY: Double(actualCG.origin.y),
            putWidth: Double(actualCG.size.width),
            putHeight: Double(actualCG.size.height),
            movedAt: initialRecord.movedAt
        )
        currentRecord = verifiedRecord
        saveRecordToDisk(verifiedRecord)
        return true
    }

    /// Restore the previously displaced window back to its original bounds if still where we put it.
    func moveBack() {
        let record = currentRecord ?? loadRecordFromDisk()
        currentRecord = nil
        deleteRecordFromDisk()
        guard let record, AXIsProcessTrusted() else { return }

        let putFrameCG = CGRect(
            x: record.putX,
            y: record.putY,
            width: record.putWidth,
            height: record.putHeight
        )
        guard let win = matchingAXWindowCG(pid: record.pid, expectedCGFrame: putFrameCG),
              let currentCG = Self.axCGFrame(win)
        else { return }

        guard PetMakeRoomPlanner.isStillWherePut(current: currentCG.petRect, record: record) else {
            return
        }

        let homeFrameCG = CGRect(
            x: record.homeX,
            y: record.homeY,
            width: record.homeWidth,
            height: record.homeHeight
        )
        Self.setAXFrame(win, frame: homeFrameCG)
    }

    // MARK: - AX helpers

    private func matchingAXWindow(pid: Int32, expectedAppKitFrame: CGRect) -> AXUIElement? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return nil }
        let expectedCG = CGRect(
            x: expectedAppKitFrame.minX,
            y: primaryHeight - expectedAppKitFrame.maxY,
            width: expectedAppKitFrame.width,
            height: expectedAppKitFrame.height
        )
        return matchingAXWindowCG(pid: pid, expectedCGFrame: expectedCG)
    }

    private func matchingAXWindowCG(pid: Int32, expectedCGFrame: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var windowsVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsVal) == .success,
              let windows = windowsVal as? [AXUIElement]
        else { return nil }

        var best: (el: AXUIElement, dist: Double)?
        for win in windows {
            guard let frame = Self.axCGFrame(win) else { continue }
            let dx = abs(Double(frame.minX) - Double(expectedCGFrame.minX))
            let dy = abs(Double(frame.minY) - Double(expectedCGFrame.minY))
            let dw = abs(Double(frame.width) - Double(expectedCGFrame.width))
            let dh = abs(Double(frame.height) - Double(expectedCGFrame.height))
            let d = dx + dy + dw + dh
            if best == nil || d < best!.dist {
                best = (win, d)
            }
        }
        guard let best, best.dist < 120 else { return nil }
        return best.el
    }

    private static func isFullscreen(_ window: AXUIElement) -> Bool {
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &val) == .success,
           let num = val as? NSNumber {
            return num.boolValue
        }
        return false
    }

    private static func axCGFrame(_ window: AXUIElement) -> CGRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeVal) == .success,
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

    private static func setAXFrame(_ window: AXUIElement, frame: CGRect) {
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

    // MARK: - Persistence

    private func loadRecordFromDisk() -> MovedWindowRecord? {
        guard let data = try? Data(contentsOf: recordURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MovedWindowRecord.self, from: data)
    }

    private func saveRecordToDisk(_ record: MovedWindowRecord) {
        try? FileManager.default.createDirectory(
            at: recordURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(record) {
            try? data.write(to: recordURL, options: .atomic)
        }
    }

    private func deleteRecordFromDisk() {
        try? FileManager.default.removeItem(at: recordURL)
    }
}
