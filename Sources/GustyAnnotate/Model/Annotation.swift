import AppKit
import CoreGraphics
import GustyCore

// MARK: - Colour

/// An sRGB colour with alpha, stored as plain numbers so it can be persisted, compared and used
/// from any thread (unlike `NSColor`, whose dynamic system colours depend on the appearance).
public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.alpha = Self.clamp(alpha)
    }

    /// Converts any `NSColor` (resolving dynamic colours in the current appearance) to sRGB.
    public init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) ?? .black
        self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), alpha: Double(c.alphaComponent))
    }

    public init(white: Double, alpha: Double = 1) {
        self.init(red: white, green: white, blue: white, alpha: alpha)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public func withAlpha(_ a: Double) -> RGBAColor {
        RGBAColor(red: red, green: green, blue: blue, alpha: a)
    }

    /// WCAG relative luminance (0 = black, 1 = white), ignoring alpha.
    public var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.039_28 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// White or near-black text for use on top of this colour. Annotation text and step numbers
    /// are large and bold, so white is used whenever it reaches the 3:1 large-text contrast
    /// ratio (it reads better on saturated reds, blues and purples); otherwise near-black.
    public var contrasting: RGBAColor {
        let whiteContrast = 1.05 / (luminance + 0.05)
        return whiteContrast >= 3 ? .white : RGBAColor(white: 0.08)
    }

    /// True when two colours are visually the same (tolerant of float noise from colour panels).
    public func isClose(to other: RGBAColor, tolerance: Double = 0.01) -> Bool {
        abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance
            && abs(blue - other.blue) <= tolerance && abs(alpha - other.alpha) <= tolerance
    }

    public static let white = RGBAColor(white: 1)
    public static let black = RGBAColor(white: 0)

    private static func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
}

/// The eight quick colours offered in the style bar. Values match the light-appearance system
/// colours so exported images look the same no matter which appearance the editor was in.
public enum ColorSwatch: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, blue, purple, black, white

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .black: "Black"
        case .white: "White"
        }
    }

    public var color: RGBAColor {
        switch self {
        case .red: RGBAColor(red: 1.0, green: 0.231, blue: 0.188)
        case .orange: RGBAColor(red: 1.0, green: 0.584, blue: 0.0)
        case .yellow: RGBAColor(red: 1.0, green: 0.8, blue: 0.0)
        case .green: RGBAColor(red: 0.204, green: 0.78, blue: 0.349)
        case .blue: RGBAColor(red: 0.0, green: 0.478, blue: 1.0)
        case .purple: RGBAColor(red: 0.686, green: 0.322, blue: 0.871)
        case .black: RGBAColor(white: 0.0)
        case .white: RGBAColor(white: 1.0)
        }
    }

    /// The swatch matching `color`, if any (alpha is ignored so translucent variants still match).
    public static func matching(_ color: RGBAColor) -> ColorSwatch? {
        allCases.first { $0.color.isClose(to: color.withAlpha(1), tolerance: 0.02) }
    }
}

// MARK: - Style

/// Visual attributes shared by every annotation kind. Each kind reads the fields it needs:
/// shapes use `lineWidth` and `filled`; text uses `fontSize` and `filled` (= rounded background);
/// steps use `fontSize` for the badge size.
public struct AnnotationStyle: Codable, Hashable, Sendable {
    public var color: RGBAColor
    public var lineWidth: Double
    public var filled: Bool
    public var fontSize: Double

    public init(color: RGBAColor = ColorSwatch.red.color, lineWidth: Double = 4, filled: Bool = false, fontSize: Double = 20) {
        self.color = color
        self.lineWidth = lineWidth
        self.filled = filled
        self.fontSize = fontSize
    }
}

// MARK: - Annotation

/// The kinds of mark that can be placed on an image.
public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case arrow, line, rectangle, ellipse, pen, highlighter, text, step, pixelate, blur, spotlight

    /// Human-readable name used in undo action names and VoiceOver ("Move Arrow").
    public var displayName: String {
        switch self {
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .pen: "Drawing"
        case .highlighter: "Highlight"
        case .text: "Text"
        case .step: "Step"
        case .pixelate: "Pixelation"
        case .blur: "Blur"
        case .spotlight: "Spotlight"
        }
    }

    /// Geometry family, which decides how the annotation is stored, edited and hit-tested.
    enum Geometry { case segment, region, stroke, text, point }

    var geometry: Geometry {
        switch self {
        case .arrow, .line: .segment
        case .rectangle, .ellipse, .pixelate, .blur, .spotlight: .region
        case .pen, .highlighter: .stroke
        case .text: .text
        case .step: .point
        }
    }

    var isRedaction: Bool { self == .pixelate || self == .blur }
}

/// One mark on the image. A value type; geometry is in image *points* with a top-left origin
/// (pixel = point × `Capture.scale`).
///
/// Storage by kind:
/// * arrow / line — `points == [start, end]`
/// * pen / highlighter — `points` are the stroke samples
/// * rectangle / ellipse / pixelate / blur / spotlight — `rect` (standardized)
/// * text — `rect.origin` is the top-left of the text box (its size is measured from `text`)
/// * step — `rect.origin` is the badge centre
public struct Annotation: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: AnnotationKind
    public var style: AnnotationStyle
    public var points: [CGPoint]
    public var rect: CGRect
    public var text: String

    public init(id: UUID = UUID(), kind: AnnotationKind, style: AnnotationStyle, points: [CGPoint] = [], rect: CGRect = .zero, text: String = "") {
        self.id = id
        self.kind = kind
        self.style = style
        self.points = points
        self.rect = rect
        self.text = text
    }

    public static func arrow(from start: CGPoint, to end: CGPoint, style: AnnotationStyle) -> Annotation {
        Annotation(kind: .arrow, style: style, points: [start, end])
    }

    public static func line(from start: CGPoint, to end: CGPoint, style: AnnotationStyle) -> Annotation {
        Annotation(kind: .line, style: style, points: [start, end])
    }

    public static func region(_ kind: AnnotationKind, _ rect: CGRect, style: AnnotationStyle = AnnotationStyle()) -> Annotation {
        Annotation(kind: kind, style: style, rect: rect.standardized)
    }

    public static func stroke(_ kind: AnnotationKind, points: [CGPoint], style: AnnotationStyle) -> Annotation {
        Annotation(kind: kind, style: style, points: points)
    }

    public static func text(_ string: String, at origin: CGPoint, style: AnnotationStyle) -> Annotation {
        Annotation(kind: .text, style: style, rect: CGRect(origin: origin, size: .zero), text: string)
    }

    public static func step(at center: CGPoint, style: AnnotationStyle) -> Annotation {
        Annotation(kind: .step, style: style, rect: CGRect(origin: center, size: .zero))
    }

    /// Start / end of an arrow or line (falls back to zero for other kinds).
    public var start: CGPoint {
        get { points.first ?? .zero }
        set { if points.isEmpty { points = [newValue, newValue] } else { points[0] = newValue } }
    }

    public var end: CGPoint {
        get { points.count > 1 ? points[points.count - 1] : start }
        set {
            if points.count < 2 { points = [points.first ?? newValue, newValue] } else { points[points.count - 1] = newValue }
        }
    }

    /// A copy moved by `delta`.
    public func translated(by delta: CGVector) -> Annotation {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + delta.dx, y: $0.y + delta.dy) }
        copy.rect = rect.offsetBy(dx: delta.dx, dy: delta.dy)
        return copy
    }
}

// MARK: - Document

/// Everything needed to produce the final image: the untouched capture plus non-destructive edits.
public struct AnnotationDocument: Sendable {
    public var capture: Capture
    /// In creation order (which is also drawing order within a render layer).
    public var annotations: [Annotation]
    /// Non-destructive crop in image points (top-left origin). `nil` keeps the whole image.
    public var cropRect: CGRect?
    public var backdrop: BackdropSettings

    public init(capture: Capture, annotations: [Annotation] = [], cropRect: CGRect? = nil, backdrop: BackdropSettings = BackdropSettings()) {
        self.capture = capture
        self.annotations = annotations
        self.cropRect = cropRect
        self.backdrop = backdrop
    }

    /// The whole image in points.
    public var imageBounds: CGRect { CGRect(origin: .zero, size: capture.pointSize) }

    /// The crop snapped to whole pixels and clamped to the image, or the whole image.
    public var effectiveCropRect: CGRect {
        CropMath.snapped(cropRect, imageBounds: imageBounds, scale: capture.scale)
    }
}

/// The editable part of a document — what undo snapshots and "unsaved changes" compare.
struct EditorContent: Equatable, Sendable {
    var annotations: [Annotation] = []
    var cropRect: CGRect?
    var backdrop = BackdropSettings()

    func annotation(_ id: UUID?) -> Annotation? {
        guard let id else { return nil }
        return annotations.first { $0.id == id }
    }

    func index(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return annotations.firstIndex { $0.id == id }
    }
}

enum CropMath {
    /// Snaps a crop rect to the pixel grid and clamps it to the image; `nil`/empty → whole image.
    static func snapped(_ rect: CGRect?, imageBounds: CGRect, scale: CGFloat) -> CGRect {
        guard let rect, !rect.isNull, !rect.isEmpty else { return imageBounds }
        let k = max(scale, 1)
        let px = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
        let bounds = CGRect(x: 0, y: 0, width: (imageBounds.width * k).rounded(), height: (imageBounds.height * k).rounded())
        let r = CGRect(
            x: px.minX.rounded(), y: px.minY.rounded(),
            width: (px.maxX.rounded() - px.minX.rounded()), height: (px.maxY.rounded() - px.minY.rounded())
        ).intersection(bounds)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return imageBounds }
        return CGRect(x: r.minX / k, y: r.minY / k, width: r.width / k, height: r.height / k)
    }
}
