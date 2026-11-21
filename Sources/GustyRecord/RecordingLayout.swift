import CoreGraphics
import Foundation

/// Pure geometry and formatting helpers for screen recording.
///
/// Nothing here touches AppKit state, so every rule (codec and frame rate, even pixel sizes, where
/// the control bar goes, how the timer reads) is unit-testable. All rects are AppKit global
/// coordinates (points, bottom-left origin) unless a name says otherwise.
enum RecordingLayout {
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

    // MARK: Format

    /// The fastest frame rate recorded with H.264. Anything faster needs HEVC.
    static let standardMaxFPS = 60
    /// The frame rate assumed for a display that doesn't report its refresh rate.
    static let unknownDisplayFPS = 60

    /// The frame rate a recording runs at: the one asked for, but never faster than the display
    /// refreshes (`NSScreen.maximumFramesPerSecond`; unknown counts as 60) and never below 1.
    static func effectiveFPS(requested: Int, displayMaximum: Int) -> Int {
        let display = displayMaximum > 0 ? displayMaximum : unknownDisplayFPS
        return max(min(requested, display), 1)
    }

    /// How a recording of `pointSize` points on a display with `scale` pixels per point is
    /// encoded. H.264 plays everywhere, so it's used whenever it can carry the frame; HEVC takes
    /// over above 60 fps and for frames larger than H.264 allows. Without HEVC, H.264 records at
    /// up to 60 fps, scaled down to its limits. `maxShortSide` (from `RecordingResolution`) caps
    /// the video's shorter side first.
    static func format(
        pointSize: CGSize,
        scale: CGFloat,
        requestedFPS: Int,
        displayMaximumFPS: Int,
        hevcAvailable: Bool,
        maxShortSide: Int? = nil
    ) -> RecordingFormat {
        let scale = cappedScale(pointSize: pointSize, scale: scale, maxShortSide: maxShortSide)
        var fps = effectiveFPS(requested: requestedFPS, displayMaximum: displayMaximumFPS)
        let nativeWidth = evenPixels(pixelLength(pointSize.width, scale: scale))
        let nativeHeight = evenPixels(pixelLength(pointSize.height, scale: scale))
        let h264Fits = EncoderLimits.h264.allows(width: nativeWidth, height: nativeHeight, fps: fps)
        let codec: VideoCodec
        if hevcAvailable && (fps > standardMaxFPS || !h264Fits) {
            codec = .hevc
        } else {
            codec = .h264
            fps = min(fps, standardMaxFPS)
        }
        let size = videoPixelSize(pointSize: pointSize, scale: scale, limits: codec.limits, fps: fps)
        return RecordingFormat(codec: codec, fps: fps, width: size.width, height: size.height)
    }

    /// The pixels per point that give `pointSize` a shorter side of at most `maxShortSide` pixels.
    /// Never more than `scale`, so a recording is never upscaled.
    static func cappedScale(pointSize: CGSize, scale: CGFloat, maxShortSide: Int?) -> CGFloat {
        let k = scale.isFinite && scale > 0 ? scale : 1
        guard let maxShortSide, maxShortSide > 0 else { return k }
        let shortSide = min(pixelLength(pointSize.width, scale: k), pixelLength(pointSize.height, scale: k))
        guard shortSide > CGFloat(maxShortSide) else { return k }
        return k * CGFloat(maxShortSide) / shortSide
    }

    /// How many frames ScreenCaptureKit keeps in flight: more at high frame rates, where frames
    /// arrive faster than the encoder may hand them back.
    static func queueDepth(fps: Int) -> Int {
        fps > standardMaxFPS ? 8 : 6
    }

    // MARK: Pixel sizes

    /// Rounds a pixel length to the nearest even number (encoders need even dimensions), at least 2.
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
    /// point, recorded with an encoder's `limits` at `fps`.
    static func videoPixelSize(pointSize: CGSize, scale: CGFloat, limits: EncoderLimits, fps: Int) -> (width: Int, height: Int) {
        videoPixelSize(
            pointSize: pointSize,
            scale: scale,
            maxDimension: limits.maxDimension,
            maxPixelCount: limits.maxPixelCount(fps: fps)
        )
    }

    /// Output video size for a region of `pointSize` points on a display with `scale` pixels per
    /// point: native resolution with even dimensions, scaled down uniformly only when the frame
    /// would exceed `maxDimension` on a side or `maxPixelCount` in all (H.264's by default).
    static func videoPixelSize(
        pointSize: CGSize,
        scale: CGFloat,
        maxDimension: Int = EncoderLimits.h264.maxDimension,
        maxPixelCount: Int = EncoderLimits.h264.maxPixelCount
    ) -> (width: Int, height: Int) {
        let w = pixelLength(pointSize.width, scale: scale)
        let h = pixelLength(pointSize.height, scale: scale)
        let dimension = CGFloat(maxDimension)
        var factor: CGFloat = 1
        factor = min(factor, dimension / w)
        factor = min(factor, dimension / h)
        factor = min(factor, (CGFloat(maxPixelCount) / (w * h)).squareRoot())
        if factor >= 1 {
            let width = evenPixels(w)
            let height = evenPixels(h)
            // Rounding to even can push a frame that just fits over a limit; then round down.
            if width <= maxDimension, height <= maxDimension, width * height <= maxPixelCount {
                return (width, height)
            }
            factor = 1
        }
        return (evenPixelsRoundingDown(w * factor), evenPixelsRoundingDown(h * factor))
    }

    /// `points` in pixels at `scale` (1 when the scale is unusable), at least one point's worth.
    private static func pixelLength(_ points: CGFloat, scale: CGFloat) -> CGFloat {
        let k = scale.isFinite && scale > 0 ? scale : 1
        let length = points.isFinite ? max(points, 1) : 1
        return length * k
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

// MARK: - Encoding

/// The video codecs a recording can use.
enum VideoCodec: Equatable, CaseIterable, Sendable {
    /// Plays everywhere: used whenever it can carry the frame and the frame rate.
    case h264
    /// Larger frames and frame rates above 60.
    case hevc

    var limits: EncoderLimits {
        switch self {
        case .h264: .h264
        case .hevc: .hevc
        }
    }
}

/// The most an encoder is handed: pixels on the longest side, pixels in one frame, and pixels per
/// second (so frames shrink at high frame rates instead of overwhelming the encoder).
struct EncoderLimits: Equatable, Sendable {
    var maxDimension: Int
    var maxPixelCount: Int
    var maxPixelRate: Int

    /// H.264 level 5.2: 4096 × 2304 (a 5K display at 2x is scaled down to it), at up to 60 fps.
    static let h264 = EncoderLimits(maxDimension: 4096, maxPixelCount: 9_437_184, maxPixelRate: 566_231_040)

    /// HEVC: 8192 on a side and 8192 × 4320 in all, which the hardware encoder accepts, at the
    /// pixel rate of HEVC level 6 (4096 × 2176 at 120 fps), about what it keeps up with in real
    /// time. A built-in Retina display at its default resolution records at full size at 120 fps,
    /// a 5K display at 60.
    static let hevc = EncoderLimits(maxDimension: 8192, maxPixelCount: 35_389_440, maxPixelRate: 1_069_547_520)

    /// The most pixels one frame may have at `fps`.
    func maxPixelCount(fps: Int) -> Int {
        min(maxPixelCount, maxPixelRate / max(fps, 1))
    }

    /// True when a `width` × `height` frame at `fps` is within these limits.
    func allows(width: Int, height: Int, fps: Int) -> Bool {
        width <= maxDimension && height <= maxDimension && width * height <= maxPixelCount(fps: fps)
    }
}

/// How a recording is encoded.
struct RecordingFormat: Equatable, Sendable {
    var codec: VideoCodec
    var fps: Int
    /// Even pixel dimensions of the video.
    var width: Int
    var height: Int
}
