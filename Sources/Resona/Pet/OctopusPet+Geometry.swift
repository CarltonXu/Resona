import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
extension OctopusPetController {
    // MARK: Geometry (rules in PresentationCore / PetPanelCore)

    /// Pet-body bounds per screen: full frame left/right/top,
    /// visible bottom above the Dock (PetPanelGeometry
    /// .mixedBounds) — the top hugs like the other sides.
    func petScreens() -> [PetRect] {
        NSScreen.screens.map {
            PetPanelGeometry.mixedBounds(
                full: $0.frame.petRect,
                visible: $0.visibleFrame.petRect)
        }
    }

    /// Body-aware clamp: the drawn body stays inside the
    /// mixed bounds, the transparent panel margins may hang
    /// off the edge, so the pet can hug every side.
    func clampedOrigin(_ origin: NSPoint) -> NSPoint {
        let screens = petScreens()
        let clamped = PetPanelGeometry.clampPanelOrigin(
            PetPoint(x: origin.x, y: origin.y), screens: screens)
        return NSPoint(x: clamped.x, y: clamped.y)
    }

    func restoredOrigin() -> NSPoint {
        if let stored = UserDefaults.standard.string(forKey: Self.originKey) {
            let parts = stored.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                return clampedOrigin(NSPoint(x: parts[0], y: parts[1]))
            }
        }
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            return clampedOrigin(NSPoint(
                x: visible.maxX - Self.panelWidth - 16,
                y: visible.minY + 18))
        }
        return NSPoint(x: 800, y: 80)
    }

    func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set("\(origin.x),\(origin.y)", forKey: Self.originKey)
    }

    /// Area the panel origin may occupy on the screen it currently
    /// overlaps most (physics floor/walls, crawl bounds).
    func originBounds() -> PetRect? {
        guard let panel else { return nil }
        let screens = petScreens()
        let visual = PetRect(
            origin: PetPoint(
                x: panel.frame.origin.x + PetPanelGeometry.visualRect.origin.x,
                y: panel.frame.origin.y + PetPanelGeometry.visualRect.origin.y),
            size: PetPanelGeometry.visualRect.size)
        guard let screen = PresentationGeometry.bestScreen(
            for: visual, in: screens) else { return nil }
        return PetPanelGeometry.originBounds(screen: screen)
    }

    /// Sprite frame in panel coordinates (y-up, AppKit style).
    func spriteFrame() -> NSRect {
        let peekOffset: CGFloat = peekActive
            ? CGFloat(PetPanelGeometry.peekOffset) : 0
        return NSRect(x: (Self.panelWidth - Self.spriteWidth) / 2 + peekOffset,
                      y: Self.spriteBottomPadding,
                      width: Self.spriteWidth, height: Self.spriteHeight)
    }

    /// Normalised sprite coordinates (0,0 top-left) for a screen point.
    func normalizedSpritePoint(_ screenPoint: NSPoint,
                               respectSeatScale: Bool = true) -> (x: Double, y: Double)? {
        guard let panel else { return nil }
        let frame = spriteFrame()
        let localX = screenPoint.x - panel.frame.origin.x - frame.origin.x
        let localY = screenPoint.y - panel.frame.origin.y - frame.origin.y
        var nx = Double(localX / Self.spriteWidth)
        var ny = 1 - Double(localY / Self.spriteHeight)
        if respectSeatScale && petChatSeated {
            let scale = PetDesktopChatPlacement.seatScale
            nx = (nx - 0.5) / scale + 0.5
            ny = (ny - 0.5) / scale + 0.5
        }
        return (nx, ny)
    }
}
