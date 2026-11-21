import CoreGraphics
import Foundation
import GustyCore

/// Pure geometry for the camera bubble: where it appears, how it's kept inside the area being
/// recorded, and how it resizes. All rects and points are AppKit global coordinates (points,
/// bottom-left origin). A bubble's "origin" is the bottom-left corner of its square frame.
///
/// The bubble stays inside its *bounds* (see `bounds(for:visibleFrame:diameter:)`): the area,
/// minus whatever of it is under the menu bar or the Dock.
enum CameraGeometry {
    /// Distance between the bubble and the edges of its bounds in its default spot (and the corners).
    static let inset: CGFloat = 24

    /// The corners the capture toolbar's Position items and VoiceOver's "Move to" actions offer.
    typealias Corner = CameraBubbleCorner

    /// Space kept between the bubble and something it has to stay clear of, such as the capture
    /// toolbar.
    static let obstacleGap: CGFloat = 12

    static func frame(origin: CGPoint, diameter: CGFloat) -> CGRect {
        CGRect(x: origin.x, y: origin.y, width: diameter, height: diameter)
    }

    /// Where a bubble of `diameter` may go for `area`: the part of the area inside `visibleFrame`
    /// (clear of the menu bar and the Dock), so a full-screen recording doesn't put it on either.
    /// The whole area when the bubble doesn't fit in that part, or no screen is known.
    static func bounds(for area: CGRect, visibleFrame: CGRect?, diameter: CGFloat) -> CGRect {
        guard let visibleFrame else { return area }
        let inside = area.intersection(visibleFrame)
        guard !inside.isNull, inside.width >= diameter, inside.height >= diameter else { return area }
        return inside
    }

    /// The index of the screen (of `screenFrames`) that holds most of `area`; nil when none does.
    static func screenIndex(for area: CGRect, screenFrames: [CGRect]) -> Int? {
        var best: (index: Int, overlap: CGFloat)?
        for (index, frame) in screenFrames.enumerated() {
            let shared = frame.intersection(area)
            guard !shared.isNull else { continue }
            let overlap = shared.width * shared.height
            if overlap > (best?.overlap ?? 0) {
                best = (index, overlap)
            }
        }
        return best?.index
    }

    /// The default spot: the area's bottom-left corner, `inset` in.
    static func defaultOrigin(diameter: CGFloat, in area: CGRect) -> CGPoint {
        cornerOrigin(.bottomLeft, diameter: diameter, in: area)
    }

    /// `corner` of `area`, `inset` in (closer when the area is too small for the full inset).
    static func cornerOrigin(_ corner: Corner, diameter: CGFloat, in area: CGRect) -> CGPoint {
        let left = area.minX + inset
        let right = area.maxX - inset - diameter
        let bottom = area.minY + inset
        let top = area.maxY - inset - diameter
        let proposed: CGPoint
        switch corner {
        case .bottomLeft: proposed = CGPoint(x: left, y: bottom)
        case .bottomRight: proposed = CGPoint(x: right, y: bottom)
        case .topLeft: proposed = CGPoint(x: left, y: top)
        case .topRight: proposed = CGPoint(x: right, y: top)
        }
        return clampedOrigin(proposed, diameter: diameter, in: area)
    }

    /// `origin` moved as little as possible so the whole bubble lies inside `area`. Along an axis
    /// where the area is narrower than the bubble, the bubble is centred on the area instead.
    static func clampedOrigin(_ origin: CGPoint, diameter: CGFloat, in area: CGRect) -> CGPoint {
        let x = clampAxis(origin.x, lower: area.minX, length: area.width, size: diameter)
        let y = clampAxis(origin.y, lower: area.minY, length: area.height, size: diameter)
        return CGPoint(x: x, y: y)
    }

    /// True when a bubble at `origin` lies entirely inside `area` (within half a point).
    static func fits(origin: CGPoint, diameter: CGFloat, in area: CGRect) -> Bool {
        let bubble = frame(origin: origin, diameter: diameter).insetBy(dx: 0.5, dy: 0.5)
        return area.contains(bubble)
    }

    /// Where the bubble goes in `area`: the remembered spot when the whole bubble fits there,
    /// otherwise the default spot.
    static func placement(remembered: CGPoint?, diameter: CGFloat, in area: CGRect) -> CGPoint {
        if let remembered, fits(origin: remembered, diameter: diameter, in: area) {
            return remembered
        }
        return defaultOrigin(diameter: diameter, in: area)
    }

    /// The origin after resizing a bubble at `frame` to `diameter`: same centre, kept inside `area`.
    static func resizedOrigin(from frame: CGRect, to diameter: CGFloat, in area: CGRect) -> CGPoint {
        let proposed = CGPoint(x: frame.midX - diameter / 2, y: frame.midY - diameter / 2)
        return clampedOrigin(proposed, diameter: diameter, in: area)
    }

    /// The origin while dragging: where the drag started, moved by how far the pointer has moved,
    /// kept inside `area`.
    static func draggedOrigin(
        start: CGPoint,
        pointerStart: CGPoint,
        pointer: CGPoint,
        diameter: CGFloat,
        in area: CGRect
    ) -> CGPoint {
        let dx = pointer.x - pointerStart.x
        let dy = pointer.y - pointerStart.y
        return clampedOrigin(CGPoint(x: start.x + dx, y: start.y + dy), diameter: diameter, in: area)
    }

    /// `origin` moved as little as possible so a bubble of `diameter` stays `gap` clear of
    /// `obstacle` (such as the capture toolbar's glass), kept inside `bounds`: the nearest of the
    /// spots just above, below, left and right of the obstacle that fit. `origin` comes back
    /// unchanged when the bubble is already clear, or when no clear spot fits in `bounds`.
    static func avoiding(
        _ obstacle: CGRect?,
        origin: CGPoint,
        diameter: CGFloat,
        in bounds: CGRect,
        gap: CGFloat = obstacleGap
    ) -> CGPoint {
        guard let obstacle, !obstacle.isNull, !obstacle.isEmpty else { return origin }
        let padded = obstacle.insetBy(dx: -gap, dy: -gap)
        func isClear(_ candidate: CGPoint) -> Bool {
            !overlaps(frame(origin: candidate, diameter: diameter), padded)
        }
        guard !isClear(origin) else { return origin }

        let sides = [
            CGPoint(x: origin.x, y: padded.maxY),
            CGPoint(x: origin.x, y: padded.minY - diameter),
            CGPoint(x: padded.minX - diameter, y: origin.y),
            CGPoint(x: padded.maxX, y: origin.y),
        ]
        let clear = sides
            .map { clampedOrigin($0, diameter: diameter, in: bounds) }
            .filter(isClear)
        // A side without room is a side no spot in `bounds` clears, so when every side fails, no
        // clear spot exists (such as in a small area) and the bubble stays put.
        return clear.min(by: { distance(origin, $0) < distance(origin, $1) }) ?? origin
    }

    /// True when `a` and `b` share some area (touching edges don't count).
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// True when `point` (in the bubble's own coordinates, origin at a corner of its square) is
    /// on the round video rather than in a transparent corner.
    static func circleContains(_ point: CGPoint, diameter: CGFloat) -> Bool {
        let radius = diameter / 2
        let dx = point.x - radius
        let dy = point.y - radius
        return dx * dx + dy * dy <= radius * radius
    }

    private static func clampAxis(_ value: CGFloat, lower: CGFloat, length: CGFloat, size: CGFloat) -> CGFloat {
        let upper = lower + length - size
        guard upper >= lower else { return lower + (length - size) / 2 }
        return min(max(value, lower), upper)
    }
}

extension CameraBubbleCorner {
    /// VoiceOver action name.
    var actionName: String { "Move to \(displayName)" }
}

/// The bubble's last position, kept across recordings (private preference "record.cameraOrigin").
enum CameraPlacementStore {
    static let key = "record.cameraOrigin"

    static func encode(_ origin: CGPoint) -> [Double] {
        [Double(origin.x), Double(origin.y)]
    }

    static func decode(_ value: Any?) -> CGPoint? {
        guard let values = value as? [Double], values.count == 2 else { return nil }
        guard values[0].isFinite, values[1].isFinite else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }

    static var remembered: CGPoint? {
        get { decode(UserDefaults.standard.array(forKey: key)) }
        set {
            if let newValue {
                UserDefaults.standard.set(encode(newValue), forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}

/// What the camera bubble shows.
enum CameraPresentation: Equatable {
    /// No bubble.
    case hidden
    /// A placeholder the user can already place. It stands in for the camera until a recording
    /// starts, so choosing what to record never turns the camera on.
    case placeholder
    /// A crossed-out camera: access is denied or restricted, so a camera that's turned on still
    /// shows on screen. Never part of a recording.
    case noAccess
    /// The live camera.
    case live

    /// The bubble for the camera setting, the camera permission and whether any camera exists
    /// (only looked up when it matters). Access is never requested here: that waits until a
    /// recording starts. The camera runs only while `recording`: before that a placeholder stands
    /// in, even with access granted. A recording leaves a camera without access out of the video.
    static func resolve(
        enabled: Bool,
        access: CameraAccess.Status,
        hasCamera: @autoclosure () -> Bool,
        recording: Bool = false
    ) -> CameraPresentation {
        guard enabled else { return .hidden }
        switch access {
        case .denied: return recording ? .hidden : .noAccess
        case .notDetermined: return hasCamera() ? .placeholder : .hidden
        case .authorized: return hasCamera() ? (recording ? .live : .placeholder) : .hidden
        }
    }

    /// The SF Symbol standing in for the camera, or nil when there's none to show.
    var placeholderSymbol: String? {
        switch self {
        case .placeholder, .live: "video.fill"
        case .noAccess: "video.slash"
        case .hidden: nil
        }
    }
}

/// Which recording owns the camera bubble. Every recording gets a new token, so one that has let
/// go (or any stale token) can never act on a bubble shown since.
struct CameraOwnership: Equatable {
    /// The owning recording's token; nil while no recording owns the bubble.
    private(set) var owner: Int?
    private var lastToken = 0

    var isOwned: Bool { owner != nil }

    /// A recording takes the bubble over. Returns its token.
    mutating func begin() -> Int {
        lastToken += 1
        owner = lastToken
        return lastToken
    }

    func isOwner(_ token: Int) -> Bool {
        owner == token
    }

    /// The recording that began with `token` lets go. False, changing nothing, when it doesn't own
    /// the bubble (any more).
    mutating func end(_ token: Int) -> Bool {
        guard owner == token else { return false }
        owner = nil
        return true
    }
}
