import CoreGraphics
import Foundation

/// Pure geometry and formatting helpers for screen recording.
///
/// Nothing here touches AppKit state, so every rule (even pixel sizes, where the control bar goes,
/// how the timer reads) is unit-testable. All rects are AppKit global coordinates (points,
/// bottom-left origin) unless a name says otherwise.
enum RecordingLayout {
    // MARK: Encoder limits

    /// Largest width or height handed to the H.264 encoder.
    static let maxEncoderDimension = 4096
    /// H.264 level 5.2 frame-size limit (4096 × 2304 worth of macroblocks). Larger frames
    /// (e.g. a full 5K display at 2x) are scaled down uniformly to fit.
    static let maxEncoderPixelCount = 4096 * 2304

    // MARK: Spacing

    /// The dashed outline is drawn in a band this wide just outside the recorded rect.
    static let outlineBand: CGFloat = 3
    /// Gap between the outline and the control bar.
    static let barGap: CGFloat = 10
    /// Minimum distance between the control bar and the edge of the usable screen area.
    static let screenMargin: CGFloat = 8
    /// Distance of the control bar from the bottom of the usable area for full-screen recordings.
    static let fullScreenBottomInset: CGFloat = 24
    /// Inset from the region's bottom edge when the bar has to sit inside the region.
    static let insideInset: CGFloat = 16

    // MARK: Pixel sizes

    /// Rounds a pixel length to the nearest even number (H.264 needs even dimensions), at least 2.
    static func evenPixels(_ value: CGFloat) -> Int {
        guard value.isFinite, value > 0 else { return 2 }
        return max(2, Int((value / 2).rounded()) * 2)
    }

    /// Rounds a pixel length *down* to an even number, at least 2 (used when a limit must hold).
    static func evenPixelsRoundingDown(_ value: CGFloat) -> Int {
        guard value.isFinite, value > 0 else { return 2 }
        return max(2, Int((value / 2).rounded(.down)) * 2)
    }

    /// Output video size for a region of `pointSize` points on a display with `scale` pixels per
    /// point: native resolution with even dimensions, scaled down uniformly only when the frame
    /// would exceed what the H.264 encoder accepts.
    static func videoPixelSize(
        pointSize: CGSize,
        scale: CGFloat,
        maxDimension: Int = maxEncoderDimension,
        maxPixelCount: Int = maxEncoderPixelCount
    ) -> (width: Int, height: Int) {
        let k = scale.isFinite && scale > 0 ? scale : 1
        let w = max(pointSize.width, 1) * k
        let h = max(pointSize.height, 1) * k
        var factor: CGFloat = 1
        factor = min(factor, CGFloat(maxDimension) / w)
        factor = min(factor, CGFloat(maxDimension) / h)
        factor = min(factor, (CGFloat(maxPixelCount) / (w * h)).squareRoot())
        if factor >= 1 {
            return (evenPixels(w), evenPixels(h))
        }
        return (evenPixelsRoundingDown(w * factor), evenPixelsRoundingDown(h * factor))
    }

    // MARK: Region

    /// True when `rect` covers the whole screen (within `tolerance` points on every edge).
    static func isFullScreen(_ rect: CGRect, screenFrame: CGRect, tolerance: CGFloat = 1) -> Bool {
        abs(rect.minX - screenFrame.minX) <= tolerance
            && abs(rect.minY - screenFrame.minY) <= tolerance
            && abs(rect.maxX - screenFrame.maxX) <= tolerance
            && abs(rect.maxY - screenFrame.maxY) <= tolerance
    }

    /// The part of `rect` that lies on the screen, snapped to the device-pixel grid. Returns nil
    /// when less than a couple of points remain (ScreenCaptureKit rejects such source rects).
    static func recordableRect(_ rect: CGRect, screenFrame: CGRect, scale: CGFloat) -> CGRect? {
        let clipped = rect.standardized.intersection(screenFrame)
        guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { return nil }
        let k = scale.isFinite && scale > 0 ? scale : 1
        func snap(_ v: CGFloat) -> CGFloat { (v * k).rounded() / k }
        let minX = max(snap(clipped.minX), screenFrame.minX)
        let minY = max(snap(clipped.minY), screenFrame.minY)
        let maxX = min(snap(clipped.maxX), screenFrame.maxX)
        let maxY = min(snap(clipped.maxY), screenFrame.maxY)
        guard maxX - minX >= 2, maxY - minY >= 2 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Frame of the click-through outline window: the recorded rect grown by the outline band,
    /// so the dashes sit entirely outside the recorded pixels.
    static func outlineFrame(for recordRect: CGRect) -> CGRect {
        recordRect.insetBy(dx: -outlineBand, dy: -outlineBand)
    }

    // MARK: Control bar

    enum BarPlacement: Equatable {
        case below
        case above
        case inside
        case fullScreen
    }

    /// Where the control bar goes: centred just below the region; above it when there's no room
    /// below; inside its bottom edge when there's no room either side; and bottom-centre above
    /// the Dock for full-screen recordings. Always kept within `visibleFrame`.
    static func controlBarFrame(
        barSize: CGSize,
        recordRect: CGRect,
        visibleFrame: CGRect,
        fullScreen: Bool
    ) -> (frame: CGRect, placement: BarPlacement) {
        let w = barSize.width
        let h = barSize.height
        let minY = visibleFrame.minY + screenMargin
        let maxY = visibleFrame.maxY - screenMargin - h

        let placement: BarPlacement
        var y: CGFloat
        var midX = recordRect.midX
        if fullScreen {
            placement = .fullScreen
            y = visibleFrame.minY + fullScreenBottomInset
            midX = visibleFrame.midX
        } else {
            let outline = outlineFrame(for: recordRect)
            let below = outline.minY - barGap - h
            let above = outline.maxY + barGap
            if below >= minY {
                placement = .below
                y = below
            } else if above <= maxY {
                placement = .above
                y = above
            } else {
                placement = .inside
                y = max(recordRect.minY + insideInset, minY)
            }
        }
        y = clamp(y, lower: minY, upper: maxY)
        let x = clamp(midX - w / 2, lower: visibleFrame.minX + screenMargin, upper: visibleFrame.maxX - screenMargin - w)
        return (CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h), placement)
    }

    /// Keeps a dragged control bar fully inside `bounds` (normally the screen's visible frame).
    static func clampedBarOrigin(_ origin: CGPoint, barSize: CGSize, within bounds: CGRect) -> CGPoint {
        CGPoint(
            x: clamp(origin.x, lower: bounds.minX, upper: bounds.maxX - barSize.width),
            y: clamp(origin.y, lower: bounds.minY, upper: bounds.maxY - barSize.height)
        )
    }

    /// `value` limited to `lower...upper`; when the range is empty, `lower` wins.
    static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        guard upper >= lower else { return lower }
        return min(max(value, lower), upper)
    }

    // MARK: Timer text

    /// Compact timer text: "0:00", "0:12", "12:04", "1:02:03".
    static func elapsedText(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(Int(seconds.rounded(.down)), 0) : 0
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return "\(h):" + twoDigits(m) + ":" + twoDigits(s)
        }
        return "\(m):" + twoDigits(s)
    }

    /// Spoken form for VoiceOver, e.g. "1 minute, 5 seconds".
    static func spokenElapsed(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(Int(seconds.rounded(.down)), 0) : 0
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = total >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.zeroFormattingBehavior = .dropAll
        if total == 0 { return formatter.string(from: DateComponents(second: 0)) ?? "0 seconds" }
        return formatter.string(from: TimeInterval(total)) ?? "\(total) seconds"
    }

    private static func twoDigits(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    // MARK: Window filtering

    /// Finder's desktop-icon windows live below the normal window level; its browser windows don't.
    static func isDesktopIconWindow(bundleIdentifier: String?, windowLayer: Int) -> Bool {
        bundleIdentifier == "com.apple.finder" && windowLayer < Int(CGWindowLevelForKey(.normalWindow))
    }

    /// GustyShot's own menu bar item (a window of this process at the status-bar level), which
    /// shows the recording timer and must stay out of the video.
    static func isOwnStatusItemWindow(ownerProcessID: pid_t?, windowLayer: Int, ownProcessID: pid_t) -> Bool {
        ownerProcessID == ownProcessID && windowLayer == Int(CGWindowLevelForKey(.statusWindow))
    }
}
