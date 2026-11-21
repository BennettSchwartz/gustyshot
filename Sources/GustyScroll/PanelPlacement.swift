import AppKit
import GustyCore

/// Where the scrolling-capture control panel goes relative to the captured region.
/// Pure geometry in AppKit global coordinates, so it is unit-tested.
enum PanelPlacement {
    enum Side: Equatable {
        case right, left, below, above
        /// No room outside the region: tucked into its bottom-right corner (still excluded from
        /// the capture, but it covers part of the region).
        case inside
    }

    static let gap: CGFloat = 14

    /// Origin for a panel of `size` beside `region`: to the right if it fits on `visible`, else
    /// to the left, else below, else above, else inside. Always kept within `visible`.
    static func place(_ size: CGSize, beside region: CGRect, in visible: CGRect, gap: CGFloat = PanelPlacement.gap) -> (origin: CGPoint, side: Side) {
        func clampX(_ x: CGFloat) -> CGFloat { max(visible.minX, min(x, visible.maxX - size.width)) }
        func clampY(_ y: CGFloat) -> CGFloat { max(visible.minY, min(y, visible.maxY - size.height)) }
        // Beside the region, top edges aligned (AppKit y grows upward).
        let besideY = clampY(region.maxY - size.height)

        let rightX = region.maxX + gap
        if rightX + size.width <= visible.maxX {
            return (CGPoint(x: rightX, y: besideY), .right)
        }
        let leftX = region.minX - gap - size.width
        if leftX >= visible.minX {
            return (CGPoint(x: leftX, y: besideY), .left)
        }
        let belowY = region.minY - gap - size.height
        if belowY >= visible.minY {
            return (CGPoint(x: clampX(region.midX - size.width / 2), y: belowY), .below)
        }
        let aboveY = region.maxY + gap
        if aboveY + size.height <= visible.maxY {
            return (CGPoint(x: clampX(region.midX - size.width / 2), y: aboveY), .above)
        }
        return (CGPoint(x: clampX(region.maxX - gap - size.width), y: clampY(region.minY + gap)), .inside)
    }
}

enum CaptureScale {
    /// Pixels per point for the stitched capture: the screen's backing scale, unless the frames
    /// clearly came back at another resolution (then the measured ratio keeps the point size right).
    static func resolve(imageWidth: Int, regionWidth: CGFloat, backingScale: CGFloat) -> CGFloat {
        let backing = max(backingScale, 1)
        guard regionWidth > 0, imageWidth > 0 else { return backing }
        let measured = CGFloat(imageWidth) / regionWidth
        return abs(measured - backing) <= backing * 0.05 ? backing : measured
    }
}

/// The geometry of the display a scrolling capture runs on. Frames only line up while it stays
/// the same: a new resolution or scale changes their pixel size, and a new arrangement moves the
/// region (in global coordinates) onto other content.
struct DisplayState: Equatable {
    var displayID: CGDirectDisplayID
    var frame: CGRect
    var scale: CGFloat

    init(displayID: CGDirectDisplayID, frame: CGRect, scale: CGFloat) {
        self.displayID = displayID
        self.frame = frame
        self.scale = scale
    }

    @MainActor
    init(_ screen: NSScreen) {
        self.init(displayID: screen.displayID, frame: screen.frame, scale: screen.backingScaleFactor)
    }

    /// True when the display is gone (`current` is nil) or its frame or scale differs. Changes
    /// that leave both alone (the Dock or menu bar, other displays) don't matter.
    func hasChanged(comparedWith current: DisplayState?) -> Bool {
        guard let current else { return true }
        return current.frame != frame || current.scale != scale
    }
}
