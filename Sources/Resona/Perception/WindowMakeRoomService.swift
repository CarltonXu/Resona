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
        var effectiveHorizontalHome: (x: Double, width: Double)?
        if let existing = currentRecord {
            if existing.pid == attachedPID,
               let win = matchingAXWindow(pid: attachedPID, expectedAppKitFrame: attachedFrameAppKit),
               let currentCG = AXWindowHelper.cgFrame(of: win),
               PetMakeRoomPlanner.isStillWherePut(current: currentCG.petRect, record: existing) {
                effectiveHorizontalHome = (existing.homeX, existing.homeWidth)
            } else {
                moveBack()
            }
        }

        guard let win = matchingAXWindow(pid: attachedPID, expectedAppKitFrame: attachedFrameAppKit),
              !AXWindowHelper.isFullscreen(win),
              let liveCG = AXWindowHelper.cgFrame(of: win)
        else { return false }
        let homeCG: CGRect = if let horiz = effectiveHorizontalHome {
            CGRect(x: horiz.x, y: Double(liveCG.origin.y), width: horiz.width, height: Double(liveCG.size.height))
        } else {
            liveCG
        }

        let primaryHeight = AXWindowHelper.primaryScreenHeight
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

        AXWindowHelper.setFrame(win, frame: putCG)

        // Brief settle lets Chromium/Electron windows apply their min-width clamp
        // before we read back true bounds for restore validation.
        Thread.sleep(forTimeInterval: 0.025)
        let actualCG = AXWindowHelper.cgFrame(of: win) ?? putCG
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
    /// Keeps the crash-recovery file until AX trust is present and restoration (or staleness) is confirmed.
    func moveBack() {
        let record = currentRecord ?? loadRecordFromDisk()
        guard let record else {
            currentRecord = nil
            deleteRecordFromDisk()
            return
        }
        guard AXIsProcessTrusted() else {
            currentRecord = record
            return
        }

        let putFrameCG = CGRect(
            x: record.putX,
            y: record.putY,
            width: record.putWidth,
            height: record.putHeight
        )
        if let win = matchingAXWindowCG(pid: record.pid, expectedCGFrame: putFrameCG),
           let currentCG = AXWindowHelper.cgFrame(of: win),
           PetMakeRoomPlanner.isStillWherePut(current: currentCG.petRect, record: record) {
            // Preserve any manual vertical resize the user performed while chat was open.
            let homeFrameCG = CGRect(
                x: record.homeX,
                y: Double(currentCG.origin.y),
                width: record.homeWidth,
                height: Double(currentCG.size.height)
            )
            AXWindowHelper.setFrame(win, frame: homeFrameCG)
        }
        currentRecord = nil
        deleteRecordFromDisk()
    }

    // MARK: - AX helpers

    private func matchingAXWindow(pid: Int32, expectedAppKitFrame: CGRect) -> AXUIElement? {
        let primaryHeight = CGFloat(AXWindowHelper.primaryScreenHeight)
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
        AXWindowHelper.locateWindowCG(pid: pid, expectedCGFrame: expectedCGFrame)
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
