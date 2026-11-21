import CoreGraphics
import Foundation
import GustyCore

// Pure geometry, gesture and text helpers for Quick Access. Nothing here touches AppKit state.

/// Card dimensions. The plate is the Liquid Glass rounded rectangle; the image sits inside it with
/// a concentric inset, and the panel adds a transparent margin so the glass shadow isn't clipped.
enum QuickAccessMetrics {
    /// Largest thumbnail, in points — about the size of macOS's own floating thumbnail.
    static let maxThumbnail = CGSize(width: 184, height: 136)
    /// The image area never gets smaller than this, so the hover controls always fit
    /// (two small capsule buttons centred, a close button and two icon buttons in the corners).
    static let minImageArea = CGSize(width: 144, height: 112)
    /// Tiny captures are enlarged at most this much (keeps them crisp-ish).
    static let maxUpscale: CGFloat = 2
    static let plateInset: CGFloat = 6
    static let plateCornerRadius: CGFloat = 18
    /// Concentric with the plate: outer radius − inset.
    static var imageCornerRadius: CGFloat { plateCornerRadius - plateInset }
    static let panelPadding: CGFloat = 10
    /// Distance between the panel and the screen's visible frame (plus `panelPadding` visually).
    static let screenMargin: CGFloat = 6
    /// Vertical gap between panels. Negative because their paddings already separate the plates
    /// by 2 × `panelPadding`.
    static let stackSpacing: CGFloat = -4
    static let maxCards = 5

    /// Aspect-fit size of the thumbnail for an image of `pointSize`.
    static func thumbnailSize(for pointSize: CGSize) -> CGSize {
        guard pointSize.width > 0, pointSize.height > 0, pointSize.width.isFinite, pointSize.height.isFinite else {
            return CGSize(width: minImageArea.width, height: minImageArea.height)
        }
        let scale = min(maxThumbnail.width / pointSize.width, maxThumbnail.height / pointSize.height, maxUpscale)
        return CGSize(
            width: max(1, (pointSize.width * scale).rounded()),
            height: max(1, (pointSize.height * scale).rounded())
        )
    }

    static func imageAreaSize(for thumbnail: CGSize) -> CGSize {
        CGSize(width: max(thumbnail.width, minImageArea.width), height: max(thumbnail.height, minImageArea.height))
    }

    static func plateSize(for thumbnail: CGSize) -> CGSize {
        let area = imageAreaSize(for: thumbnail)
        return CGSize(width: area.width + 2 * plateInset, height: area.height + 2 * plateInset)
    }

    static func panelSize(for thumbnail: CGSize) -> CGSize {
        let plate = plateSize(for: thumbnail)
        return CGSize(width: plate.width + 2 * panelPadding, height: plate.height + 2 * panelPadding)
    }

    /// Where the thumbnail sits inside the plate (top-left origin), centred.
    static func thumbnailRect(for thumbnail: CGSize) -> CGRect {
        let plate = plateSize(for: thumbnail)
        return CGRect(
            x: ((plate.width - thumbnail.width) / 2).rounded(),
            y: ((plate.height - thumbnail.height) / 2).rounded(),
            width: thumbnail.width,
            height: thumbnail.height
        )
    }

    /// Corner radius for the thumbnail: concentric when it fills the image area, smaller when the
    /// image is letterboxed so thin strips don't turn into pills.
    static func thumbnailCornerRadius(for thumbnail: CGSize) -> CGFloat {
        min(imageCornerRadius, max(2, min(thumbnail.width, thumbnail.height) / 4))
    }
}

enum QuickAccessLayout {
    /// Panel frames for cards given oldest-first. The newest card sits at the bottom of the
    /// visible frame and older cards stack upward.
    static func frames(
        for sizes: [CGSize],
        in visible: CGRect,
        side: QuickAccessSide,
        margin: CGFloat = QuickAccessMetrics.screenMargin,
        spacing: CGFloat = QuickAccessMetrics.stackSpacing
    ) -> [CGRect] {
        var frames = Array(repeating: CGRect.zero, count: sizes.count)
        var y = visible.minY + margin
        for index in sizes.indices.reversed() {
            let size = sizes[index]
            let x = side == .left ? visible.minX + margin : visible.maxX - margin - size.width
            frames[index] = CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
            y += size.height + spacing
        }
        return frames
    }

    /// How many of the newest cards fit in the visible frame (always at least one).
    static func fittingCount(
        for sizes: [CGSize],
        in visible: CGRect,
        margin: CGFloat = QuickAccessMetrics.screenMargin,
        spacing: CGFloat = QuickAccessMetrics.stackSpacing
    ) -> Int {
        var used = margin
        var count = 0
        for size in sizes.reversed() {
            let needed = used + (count > 0 ? spacing : 0) + size.height
            if count > 0, needed + margin > visible.height { break }
            used = needed
            count += 1
        }
        return count
    }

    /// The frame a card slides in from / out to: just beyond the stack's screen edge.
    static func offscreenFrame(for frame: CGRect, in visible: CGRect, side: QuickAccessSide) -> CGRect {
        var result = frame
        result.origin.x = side == .left ? visible.minX - frame.width : visible.maxX
        return result
    }
}

/// What a drag on a card means, decided once the pointer has moved far enough.
enum CardDragIntent: Equatable {
    case undecided
    /// A quick horizontal swipe toward the screen edge: dismiss.
    case flick
    /// Anything else: drag the file into another app.
    case export
}

enum QuickAccessGesture {
    /// Points the pointer must travel before a drag is classified.
    static let threshold: CGFloat = 5

    /// `translation` is in screen points (y up).
    static func classify(_ translation: CGVector, side: QuickAccessSide) -> CardDragIntent {
        guard hypot(translation.dx, translation.dy) >= threshold else { return .undecided }
        let towardEdge = side == .left ? translation.dx < 0 : translation.dx > 0
        if towardEdge, abs(translation.dx) > abs(translation.dy) * 1.5 { return .flick }
        return .export
    }

    /// Converts a horizontal value to "toward the edge is positive".
    static func towardEdge(_ dx: CGFloat, side: QuickAccessSide) -> CGFloat {
        side == .left ? -dx : dx
    }

    /// Horizontal panel offset while flicking: follows the pointer toward the edge, resists
    /// (rubber-bands) movement away from it.
    static func flickOffset(dx: CGFloat, side: QuickAccessSide) -> CGFloat {
        let toward = towardEdge(dx, side: side)
        let adjusted = toward >= 0 ? toward : -min(18, -toward * 0.25)
        return side == .left ? -adjusted : adjusted
    }

    /// True when a released flick should dismiss the card. Velocity is in points per second.
    static func shouldDismiss(edgeOffset: CGFloat, edgeVelocity: CGFloat, cardWidth: CGFloat) -> Bool {
        edgeOffset > cardWidth * 0.35 || (edgeVelocity > 500 && edgeOffset > 10)
    }

    /// Card opacity while flicking: fades as it travels toward the edge.
    static func flickAlpha(edgeOffset: CGFloat, cardWidth: CGFloat) -> CGFloat {
        guard cardWidth > 0 else { return 1 }
        return max(0.25, 1 - max(0, edgeOffset) / cardWidth)
    }
}

/// Estimates pointer velocity from the most recent samples.
struct VelocityTracker {
    private var samples: [(time: TimeInterval, point: CGPoint)] = []
    private let window: TimeInterval = 0.1

    mutating func reset() { samples.removeAll() }

    mutating func add(_ point: CGPoint, at time: TimeInterval) {
        samples.append((time, point))
        samples.removeAll { time - $0.time > window }
    }

    /// Points per second.
    var velocity: CGVector {
        guard let first = samples.first, let last = samples.last, last.time - first.time > 0.005 else { return .zero }
        let dt = CGFloat(last.time - first.time)
        return CGVector(dx: (last.point.x - first.point.x) / dt, dy: (last.point.y - first.point.y) / dt)
    }
}

/// Auto-close countdown that can be paused (hover, menus, drags) and resumed.
struct PausableCountdown {
    private(set) var remaining: TimeInterval
    private(set) var deadline: Date?

    init(duration: TimeInterval) {
        remaining = max(duration, 0)
    }

    /// Starts counting down; returns the delay until it fires. A resumed countdown always leaves
    /// at least `minimum` seconds so the card doesn't vanish the moment the pointer leaves.
    mutating func resume(now: Date, minimum: TimeInterval = 2) -> TimeInterval {
        let delay = max(remaining, minimum)
        remaining = delay
        deadline = now.addingTimeInterval(delay)
        return delay
    }

    mutating func pause(now: Date) {
        guard let deadline else { return }
        remaining = max(deadline.timeIntervalSince(now), 0)
        self.deadline = nil
    }
}

enum QuickAccessText {
    /// "0:07", "12:30", "1:02:03".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "12 seconds", "1 minute, 5 seconds" — for VoiceOver.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.zeroFormattingBehavior = .dropAll
        let total = seconds.isFinite ? max(0, seconds.rounded()) : 0
        return formatter.string(from: total == 0 ? 0.0 : total) ?? duration(seconds)
    }

    static func pixels(_ size: CGSize) -> String {
        "\(Int(size.width.rounded())) by \(Int(size.height.rounded())) pixels"
    }

    /// "Screenshot, 1440 by 900 pixels".
    static func screenshotLabel(pixelSize: CGSize) -> String {
        "Screenshot, \(pixels(pixelSize))"
    }

    /// "Screen recording, 12 seconds, 1920 by 1080 pixels".
    static func recordingLabel(duration: TimeInterval, pixelSize: CGSize) -> String {
        var parts = ["Screen recording", spokenDuration(duration)]
        if pixelSize.width > 0, pixelSize.height > 0 { parts.append(pixels(pixelSize)) }
        return parts.joined(separator: ", ")
    }

    /// "Saved to GustyShot".
    static func savedMessage(for fileURL: URL) -> String {
        let folder = fileURL.deletingLastPathComponent()
        let name = FileManager.default.displayName(atPath: folder.path)
        return "Saved to \(name.isEmpty ? folder.lastPathComponent : name)"
    }
}
