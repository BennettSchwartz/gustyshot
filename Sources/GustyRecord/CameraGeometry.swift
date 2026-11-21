import CoreGraphics
import Foundation

/// Pure geometry for the camera bubble: where it appears, how it's kept inside the area being
/// recorded, and how it resizes. All rects and points are AppKit global coordinates (points,
/// bottom-left origin). A bubble's "origin" is the bottom-left corner of its square frame.
enum CameraGeometry {
    /// Distance between the bubble and the area's edges in its default spot (and the corners).
    static let inset: CGFloat = 24

    enum Corner: CaseIterable {
        case bottomLeft
        case bottomRight
        case topLeft
        case topRight

        /// VoiceOver action name.
        var actionName: String {
            switch self {
            case .bottomLeft: "Move to Bottom Left"
            case .bottomRight: "Move to Bottom Right"
            case .topLeft: "Move to Top Left"
            case .topRight: "Move to Top Right"
            }
        }
    }

    static func frame(origin: CGPoint, diameter: CGFloat) -> CGRect {
        CGRect(x: origin.x, y: origin.y, width: diameter, height: diameter)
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
    /// A placeholder the user can already place, before macOS has been asked for camera access.
    case placeholder
    /// The live camera.
    case live

    /// The bubble for the camera setting, the camera permission and whether any camera exists
    /// (only looked up when it matters). Access is never requested here: that waits until a
    /// recording starts.
    static func resolve(enabled: Bool, access: CameraAccess.Status, hasCamera: @autoclosure () -> Bool) -> CameraPresentation {
        guard enabled else { return .hidden }
        switch access {
        case .denied: return .hidden
        case .notDetermined: return hasCamera() ? .placeholder : .hidden
        case .authorized: return hasCamera() ? .live : .hidden
        }
    }
}
