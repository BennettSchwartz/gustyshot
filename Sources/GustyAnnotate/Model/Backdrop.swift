import CoreGraphics
import Foundation

/// Gradient backgrounds designed for GustyShot, each named after a mood.
public enum BackdropGradient: String, Codable, CaseIterable, Identifiable, Sendable {
    case ember, lagoon, dusk, meadow, glacier, orchid, citrus, midnight

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .ember: "Ember"
        case .lagoon: "Lagoon"
        case .dusk: "Dusk"
        case .meadow: "Meadow"
        case .glacier: "Glacier"
        case .orchid: "Orchid"
        case .citrus: "Citrus"
        case .midnight: "Midnight"
        }
    }

    /// Colour stops, evenly spaced from start to end.
    public var colors: [RGBAColor] {
        switch self {
        case .ember:
            [RGBAColor(red: 0.89, green: 0.24, blue: 0.27), RGBAColor(red: 0.98, green: 0.49, blue: 0.27), RGBAColor(red: 1.0, green: 0.78, blue: 0.43)]
        case .lagoon:
            [RGBAColor(red: 0.05, green: 0.66, blue: 0.67), RGBAColor(red: 0.10, green: 0.45, blue: 0.80), RGBAColor(red: 0.20, green: 0.23, blue: 0.62)]
        case .dusk:
            [RGBAColor(red: 0.17, green: 0.15, blue: 0.42), RGBAColor(red: 0.55, green: 0.25, blue: 0.60), RGBAColor(red: 0.96, green: 0.50, blue: 0.50)]
        case .meadow:
            [RGBAColor(red: 0.18, green: 0.58, blue: 0.42), RGBAColor(red: 0.47, green: 0.78, blue: 0.40), RGBAColor(red: 0.93, green: 0.93, blue: 0.55)]
        case .glacier:
            [RGBAColor(red: 0.80, green: 0.92, blue: 0.99), RGBAColor(red: 0.69, green: 0.78, blue: 0.97), RGBAColor(red: 0.87, green: 0.82, blue: 0.98)]
        case .orchid:
            [RGBAColor(red: 0.45, green: 0.27, blue: 0.84), RGBAColor(red: 0.80, green: 0.36, blue: 0.80), RGBAColor(red: 1.0, green: 0.63, blue: 0.70)]
        case .citrus:
            [RGBAColor(red: 1.0, green: 0.90, blue: 0.40), RGBAColor(red: 1.0, green: 0.67, blue: 0.27), RGBAColor(red: 0.97, green: 0.42, blue: 0.33)]
        case .midnight:
            [RGBAColor(red: 0.06, green: 0.08, blue: 0.15), RGBAColor(red: 0.11, green: 0.16, blue: 0.31), RGBAColor(red: 0.25, green: 0.21, blue: 0.42)]
        }
    }

    /// Direction in degrees: 0 = left → right, 90 = top → bottom.
    public var angle: Double {
        switch self {
        case .ember: 135
        case .lagoon: 160
        case .dusk: 115
        case .meadow: 60
        case .glacier: 145
        case .orchid: 130
        case .citrus: 200
        case .midnight: 165
        }
    }

    /// Strength of the soft light bloom laid over the top-leading corner (0…1).
    var bloom: Double {
        switch self {
        case .midnight, .dusk: 0.14
        case .glacier: 0.35
        default: 0.22
        }
    }

    /// Start and end points for a linear gradient across `rect` (y-down), covering every corner.
    func endpoints(in rect: CGRect) -> (start: CGPoint, end: CGPoint) {
        let radians = angle * .pi / 180
        let dir = CGVector(dx: cos(radians), dy: sin(radians))
        // Half-length of the rect's projection onto the direction, so the gradient spans corner to corner.
        let half = (abs(dir.dx) * rect.width + abs(dir.dy) * rect.height) / 2
        let c = CGPoint(x: rect.midX, y: rect.midY)
        return (CGPoint(x: c.x - dir.dx * half, y: c.y - dir.dy * half), CGPoint(x: c.x + dir.dx * half, y: c.y + dir.dy * half))
    }
}

/// What fills the area around the screenshot.
public enum BackdropFill: Codable, Hashable, Sendable {
    /// Transparent (PNG/HEIC keep the alpha; JPEG flattens onto white).
    case none
    case solid(RGBAColor)
    case gradient(BackdropGradient)
}

/// The shape of the backdrop canvas: fitted to the screenshot, or a fixed aspect ratio.
public enum BackdropAspect: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case square
    case fourByThree
    case sixteenByNine

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .square: "1:1"
        case .fourByThree: "4:3"
        case .sixteenByNine: "16:9"
        }
    }

    public var accessibilityName: String {
        switch self {
        case .auto: "Automatic"
        case .square: "Square, 1 to 1"
        case .fourByThree: "4 to 3"
        case .sixteenByNine: "16 to 9"
        }
    }

    /// Width ÷ height, or nil for "fit the content".
    public var ratio: CGFloat? {
        switch self {
        case .auto: nil
        case .square: 1
        case .fourByThree: 4.0 / 3.0
        case .sixteenByNine: 16.0 / 9.0
        }
    }
}

/// Presentation settings: the (cropped, annotated) screenshot centred on a background.
public struct BackdropSettings: Codable, Hashable, Sendable {
    public static let paddingRange: ClosedRange<Double> = 0...200
    public static let cornerRadiusRange: ClosedRange<Double> = 0...40

    public var isEnabled: Bool
    public var fill: BackdropFill
    /// Space around the screenshot, in points.
    public var padding: Double
    /// Corner radius applied to the screenshot, in points.
    public var cornerRadius: Double
    public var shadow: Bool
    public var aspect: BackdropAspect

    public init(isEnabled: Bool = false, fill: BackdropFill = .gradient(.lagoon), padding: Double = 64,
                cornerRadius: Double = 12, shadow: Bool = true, aspect: BackdropAspect = .auto) {
        self.isEnabled = isEnabled
        self.fill = fill
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.aspect = aspect
    }

    var clampedPadding: CGFloat { CGFloat(min(max(padding, Self.paddingRange.lowerBound), Self.paddingRange.upperBound)) }
    var clampedCornerRadius: CGFloat {
        CGFloat(min(max(cornerRadius, Self.cornerRadiusRange.lowerBound), Self.cornerRadiusRange.upperBound))
    }
}

/// Where the screenshot sits on the backdrop canvas. All values in points, top-left origin.
public struct BackdropLayout: Equatable, Sendable {
    public var canvasSize: CGSize
    public var contentRect: CGRect
    public var cornerRadius: CGFloat

    /// Lays out `contentSize` on a backdrop. A disabled backdrop returns the content unchanged.
    public static func make(contentSize: CGSize, settings: BackdropSettings) -> BackdropLayout {
        guard settings.isEnabled else {
            return BackdropLayout(canvasSize: contentSize, contentRect: CGRect(origin: .zero, size: contentSize), cornerRadius: 0)
        }
        let pad = settings.clampedPadding
        var canvas = CGSize(width: contentSize.width + pad * 2, height: contentSize.height + pad * 2)
        if let ratio = settings.aspect.ratio, canvas.width > 0, canvas.height > 0 {
            // Grow (never shrink) the shorter side so the canvas matches the ratio exactly.
            if canvas.width / canvas.height < ratio {
                canvas.width = canvas.height * ratio
            } else {
                canvas.height = canvas.width / ratio
            }
        }
        let origin = CGPoint(x: (canvas.width - contentSize.width) / 2, y: (canvas.height - contentSize.height) / 2)
        let radius = min(settings.clampedCornerRadius, min(contentSize.width, contentSize.height) / 2)
        return BackdropLayout(canvasSize: canvas, contentRect: CGRect(origin: origin, size: contentSize), cornerRadius: max(radius, 0))
    }

    /// The same layout converted to whole pixels at `scale`.
    public func pixelAligned(scale: CGFloat) -> (canvas: CGSize, content: CGRect) {
        let k = max(scale, 1)
        let canvasPx = CGSize(width: max((canvasSize.width * k).rounded(), 1), height: max((canvasSize.height * k).rounded(), 1))
        let contentPx = CGRect(
            x: (contentRect.minX * k).rounded(), y: (contentRect.minY * k).rounded(),
            width: (contentRect.width * k).rounded(), height: (contentRect.height * k).rounded()
        )
        return (canvasPx, contentPx)
    }

    /// Shadow parameters (points) — softer and longer as the padding grows.
    static func shadow(for settings: BackdropSettings) -> (blur: CGFloat, offset: CGFloat, alpha: CGFloat) {
        let pad = settings.clampedPadding
        let blur = min(max(pad * 0.4, 6), 32)
        return (blur, blur * 0.4, 0.34)
    }
}
