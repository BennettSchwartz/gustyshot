import AppKit

/// Coordinate conventions used throughout GustyShot:
///
/// * **AppKit global** — points, origin at the bottom-left of the primary display (`NSScreen.screens[0]`),
///   y grows upward. `NSEvent.mouseLocation`, `NSWindow.frame` and `NSScreen.frame` use this.
///   *All public APIs in this project exchange rects in AppKit global coordinates.*
/// * **Quartz global** — points, origin at the top-left of the primary display, y grows downward.
///   `CGWindowListCopyWindowInfo`, `SCWindow.frame` and `SCDisplay.frame` use this.
/// * **Display-local** — points, origin at the top-left of one display. `SCStreamConfiguration.sourceRect` uses this.
/// * **Pixels** — image pixel coordinates, origin top-left, = display-local × backing scale.
public enum ScreenGeometry {
    /// Height of the primary display, the pivot for flipping between AppKit and Quartz global coordinates.
    public static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    public static func quartzRect(fromAppKit r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func appKitRect(fromQuartz r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func quartzPoint(fromAppKit p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }
    public static func appKitPoint(fromQuartz p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }

    /// AppKit-global rect → display-local (top-left origin) points on `screen`.
    public static func displayLocalRect(_ r: CGRect, on screen: NSScreen) -> CGRect {
        let s = screen.frame
        return CGRect(x: r.minX - s.minX, y: s.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// AppKit-global rect → pixel rect (top-left origin) in a full-display image of `screen`.
    public static func pixelRect(_ r: CGRect, on screen: NSScreen, scale: CGFloat? = nil) -> CGRect {
        let local = displayLocalRect(r, on: screen)
        let k = scale ?? screen.backingScaleFactor
        return CGRect(x: local.minX * k, y: local.minY * k, width: local.width * k, height: local.height * k).integral
    }

    /// The screen containing most of `rect` (AppKit global).
    public static func screen(for rect: CGRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            area(a.frame.intersection(rect)) < area(b.frame.intersection(rect))
        }.flatMap { area($0.frame.intersection(rect)) > 0 ? $0 : nil }
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
}

public extension NSScreen {
    /// The CoreGraphics display ID backing this screen (matches `SCDisplay.displayID`).
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// The screen under the mouse pointer (falls back to the main screen).
    static var underMouse: NSScreen {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) } ?? main ?? screens[0]
    }
}
