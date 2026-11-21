import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Pure decisions used by `ScreenCapture`, split out so they can be tested without ScreenCaptureKit objects.
enum CaptureMath {
    static let finderBundleID = "com.apple.finder"

    /// True for Finder's desktop-icon window on a display: owned by Finder, below the normal window layer
    /// and covering (most of) the display. Quartz global coordinates.
    static func isDesktopIconWindow(bundleID: String?, layer: Int, frame: CGRect, displayFrame: CGRect) -> Bool {
        guard bundleID == finderBundleID, layer < 0 else { return false }
        let overlap = frame.intersection(displayFrame)
        guard !overlap.isNull, displayFrame.width > 0, displayFrame.height > 0 else { return false }
        let coverage = (overlap.width * overlap.height) / (displayFrame.width * displayFrame.height)
        return coverage >= 0.8
    }

    /// ScreenCaptureKit reports a declined / missing Screen Recording permission with this error.
    static func isPermissionError(domain: String, code: Int) -> Bool {
        domain == SCStreamErrorDomain && code == SCStreamError.Code.userDeclined.rawValue
    }

    /// Cached shareable content may be reused only if it lists every on-screen window we must exclude
    /// (a window created after the cache was filled would otherwise leak into the capture).
    static func cacheCovers(knownWindowIDs known: Set<CGWindowID>, mustExclude required: Set<CGWindowID>) -> Bool {
        required.isSubset(of: known)
    }

    /// The on-screen rect a window image corresponds to. When the image is larger than the window frame
    /// (it includes the shadow), the frame is grown evenly so the rect matches the image's point size.
    static func windowSourceRect(frame: CGRect, imagePointSize: CGSize) -> CGRect {
        let dw = max(imagePointSize.width - frame.width, 0)
        let dh = max(imagePointSize.height - frame.height, 0)
        guard dw > 0.5 || dh > 0.5 else { return frame }
        return frame.insetBy(dx: -dw / 2, dy: -dh / 2).integral
    }
}
