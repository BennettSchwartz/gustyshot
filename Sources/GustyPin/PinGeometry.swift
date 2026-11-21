import CoreGraphics
import Foundation
import GustyCore

/// Pure geometry and formatting for pinned images (no AppKit state).
enum PinGeometry {
    static let minZoom: CGFloat = 0.1
    static let maxZoom: CGFloat = 4.0
    /// A pin never gets smaller than this on its shortest side, so it stays grabbable.
    static let minSide: CGFloat = 24
    /// Initial pins are capped to this fraction of the screen.
    static let screenFraction: CGFloat = 0.8
    static let cornerRadius: CGFloat = 10

    /// The zoom (≤ 100%) at which an image of `pointSize` fits in `fraction` of `screen`.
    static func fitZoom(pointSize: CGSize, screen: CGSize, fraction: CGFloat = screenFraction) -> CGFloat {
        guard pointSize.width > 0, pointSize.height > 0, screen.width > 0, screen.height > 0 else { return 1 }
        return min(1, screen.width * fraction / pointSize.width, screen.height * fraction / pointSize.height)
    }

    /// Clamps to 10%–400% and never lets the shortest side drop below `minSide`. An image so
    /// large that even 10% overflows the screen may go down to its `fit` zoom.
    static func clampZoom(_ zoom: CGFloat, pointSize: CGSize, fit: CGFloat = 1) -> CGFloat {
        guard zoom.isFinite else { return 1 }
        let shortest = max(min(pointSize.width, pointSize.height), 1)
        var lower = min(max(minZoom, minSide / shortest), 1)
        if fit.isFinite, fit > 0 { lower = min(lower, fit) }
        return min(max(zoom, lower), maxZoom)
    }

    static func size(for pointSize: CGSize, zoom: CGFloat) -> CGSize {
        CGSize(width: max(1, (pointSize.width * zoom).rounded()), height: max(1, (pointSize.height * zoom).rounded()))
    }

    /// The frame after resizing to `newSize` so the image point under `anchor` stays put.
    static func zoomedFrame(_ frame: CGRect, newSize: CGSize, anchor: CGPoint) -> CGRect {
        let rx = frame.width > 0 ? (anchor.x - frame.minX) / frame.width : 0.5
        let ry = frame.height > 0 ? (anchor.y - frame.minY) / frame.height : 0.5
        let fx = min(max(rx, 0), 1), fy = min(max(ry, 0), 1)
        return CGRect(
            x: (anchor.x - fx * newSize.width).rounded(),
            y: (anchor.y - fy * newSize.height).rounded(),
            width: newSize.width,
            height: newSize.height
        )
    }

    /// Where a new pin goes: centred on its source rect when that is on screen (so an uncapped pin
    /// lands exactly over what was captured), otherwise centred in `fallbackVisibleFrame`.
    static func initialFrame(size: CGSize, sourceRect: CGRect?, sourceIsOnScreen: Bool, fallbackVisibleFrame: CGRect) -> CGRect {
        let center: CGPoint
        if let sourceRect, sourceIsOnScreen, !sourceRect.isNull, !sourceRect.isEmpty {
            center = CGPoint(x: sourceRect.midX, y: sourceRect.midY)
        } else {
            center = CGPoint(x: fallbackVisibleFrame.midX, y: fallbackVisibleFrame.midY)
        }
        return CGRect(
            x: (center.x - size.width / 2).rounded(),
            y: (center.y - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    /// Zoom multiplier for one scroll event. Trackpads send precise point deltas (smooth zoom);
    /// mouse wheels send line deltas (10% per notch). Scrolling up zooms in.
    static func scrollZoomFactor(deltaY: CGFloat, precise: Bool) -> CGFloat {
        guard deltaY != 0, deltaY.isFinite else { return 1 }
        if precise { return exp(min(max(deltaY, -60), 60) * 0.005) }
        return deltaY > 0 ? 1.1 : 1 / 1.1
    }

    /// Double-click: back to 100% from any other zoom; from 100% to "fit" when the image is
    /// larger than the fit size.
    static func doubleClickZoom(current: CGFloat, fit: CGFloat) -> CGFloat {
        abs(current - 1) < 0.005 ? min(fit, 1) : 1
    }

    /// Stops at exactly 100% when a zoom gesture crosses it, so actual size is easy to hit.
    /// (Continuing the gesture moves on from 100% on the next event.)
    static func snapped(_ zoom: CGFloat, from previous: CGFloat) -> CGFloat {
        let crossed = (previous < 1 && zoom > 1) || (previous > 1 && zoom < 1)
        return crossed ? 1 : zoom
    }

    /// "75%".
    static func percentString(_ zoom: CGFloat) -> String {
        "\(Int((zoom * 100).rounded()))%"
    }

    /// Arrow-key nudge: 1pt, or 10pt with Shift.
    static func nudge(for keyCode: UInt16, shift: Bool) -> CGVector? {
        let step: CGFloat = shift ? 10 : 1
        switch keyCode {
        case 123: return CGVector(dx: -step, dy: 0)   // ←
        case 124: return CGVector(dx: step, dy: 0)    // →
        case 125: return CGVector(dx: 0, dy: -step)   // ↓
        case 126: return CGVector(dx: 0, dy: step)    // ↑
        default: return nil
        }
    }

    /// "Pinned screenshot, 1440 by 900 pixels".
    static func accessibilityLabel(pixelSize: CGSize) -> String {
        "Pinned screenshot, \(Int(pixelSize.width)) by \(Int(pixelSize.height)) pixels"
    }

    /// Image format implied by a file extension (Save As… lets the user pick).
    static func imageFormat(forExtension ext: String) -> ImageFormat {
        switch ext.lowercased() {
        case "jpg", "jpeg": .jpeg
        case "heic", "heif": .heic
        default: .png
        }
    }
}
