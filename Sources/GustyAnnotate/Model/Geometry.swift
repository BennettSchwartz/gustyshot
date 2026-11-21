import CoreGraphics
import Foundation

// MARK: - Shift constraints

/// Modifier-key constraints used while drawing. Pure maths, unit tested.
enum Constrain {
    private static let diagonal = CGFloat(0.5).squareRoot()
    /// The eight compass directions with exact components (so horizontal stays exactly horizontal).
    private static let directions: [CGVector] = [
        CGVector(dx: 1, dy: 0), CGVector(dx: diagonal, dy: diagonal), CGVector(dx: 0, dy: 1), CGVector(dx: -diagonal, dy: diagonal),
        CGVector(dx: -1, dy: 0), CGVector(dx: -diagonal, dy: -diagonal), CGVector(dx: 0, dy: -1), CGVector(dx: diagonal, dy: -diagonal),
    ]

    /// Snaps the segment `start → point` to the nearest multiple of 45°, projecting the pointer onto it.
    static func angle(from start: CGPoint, to point: CGPoint) -> CGPoint {
        let v = CGVector(dx: point.x - start.x, dy: point.y - start.y)
        guard v.dx != 0 || v.dy != 0 else { return point }
        var octant = Int((atan2(v.dy, v.dx) / (.pi / 4)).rounded())
        octant = ((octant % 8) + 8) % 8
        let dir = directions[octant]
        let length = max(v.dx * dir.dx + v.dy * dir.dy, 0)
        return CGPoint(x: start.x + dir.dx * length, y: start.y + dir.dy * length)
    }

    /// Moves `point` so the rect from `anchor` to it is a square (side = the larger extent).
    static func square(from anchor: CGPoint, to point: CGPoint) -> CGPoint {
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: anchor.x + (dx < 0 ? -side : side), y: anchor.y + (dy < 0 ? -side : side))
    }

    /// Keeps only the dominant axis of a move (Shift-drag moves straight across or straight down).
    static func axis(_ delta: CGVector) -> CGVector {
        abs(delta.dx) >= abs(delta.dy) ? CGVector(dx: delta.dx, dy: 0) : CGVector(dx: 0, dy: delta.dy)
    }

    /// The standardized rect spanned by two points.
    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

// MARK: - Arrow

/// Proportions of GustyShot's tapered arrow: a slim tail that swells towards a swept-back head.
struct ArrowMetrics: Equatable {
    var headLength: CGFloat
    var headHalfWidth: CGFloat
    var neckWidth: CGFloat
    var tailWidth: CGFloat
    /// How far the shaft joins forward of the barbs, giving the head its swept-back notch.
    var notch: CGFloat
}

enum ArrowGeometry {
    static func metrics(lineWidth: CGFloat, length: CGFloat) -> ArrowMetrics {
        let w = max(lineWidth, 0.5)
        var m = ArrowMetrics(
            headLength: 7 + w * 3.6,
            headHalfWidth: 4.5 + w * 1.9,
            neckWidth: w * 1.15,
            tailWidth: max(w * 0.4, 0.75),
            notch: 0
        )
        // Short arrows: shrink the head so it never takes more than ~60% of the arrow.
        let maxHead = max(length, 0) * 0.6
        if m.headLength > maxHead, m.headLength > 0 {
            let k = max(maxHead / m.headLength, 0.25)
            m.headLength *= k
            m.headHalfWidth *= k
            m.neckWidth = min(m.neckWidth, m.headHalfWidth * 1.2)
        }
        m.notch = m.headLength * 0.22
        return m
    }

    /// Outline polygon: tip, right barb, right neck, right tail, left tail, left neck, left barb.
    static func outline(from start: CGPoint, to end: CGPoint, lineWidth: CGFloat) -> [CGPoint] {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.01 else { return [] }
        let m = metrics(lineWidth: lineWidth, length: length)
        let u = CGVector(dx: dx / length, dy: dy / length)
        let n = CGVector(dx: -u.dy, dy: u.dx)
        func local(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: start.x + u.dx * x + n.dx * y, y: start.y + u.dy * x + n.dy * y)
        }
        let barbX = length - m.headLength
        let neckX = barbX + m.notch
        return [
            local(length, 0),
            local(barbX, m.headHalfWidth),
            local(neckX, m.neckWidth / 2),
            local(0, m.tailWidth / 2),
            local(0, -m.tailWidth / 2),
            local(neckX, -m.neckWidth / 2),
            local(barbX, -m.headHalfWidth),
        ]
    }

    static func path(from start: CGPoint, to end: CGPoint, lineWidth: CGFloat) -> CGPath {
        let pts = outline(from: start, to: end, lineWidth: lineWidth)
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        for p in pts.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }
}

// MARK: - Freehand strokes

enum StrokeSmoothing {
    /// Light 1-2-1 smoothing that keeps both end points fixed. Removes mouse jitter without
    /// rounding off deliberate corners too much.
    static func smooth(_ points: [CGPoint], passes: Int = 2) -> [CGPoint] {
        guard points.count > 2, passes > 0 else { return points }
        var pts = points
        for _ in 0..<passes {
            var next = pts
            for i in 1..<(pts.count - 1) {
                next[i] = CGPoint(x: (pts[i - 1].x + 2 * pts[i].x + pts[i + 1].x) / 4,
                                  y: (pts[i - 1].y + 2 * pts[i].y + pts[i + 1].y) / 4)
            }
            pts = next
        }
        return pts
    }

    /// A smooth path through the samples using quadratic curves between midpoints.
    static func path(for points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: first)   // a dot (rendered by the round cap)
            return path
        }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}

// MARK: - Handles, bounds, hit-testing

/// A drag handle: the eight resize handles of a region, or the two end points of an arrow or line.
enum HandleKind: Hashable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case start, end
}

/// Where annotations are drawn relative to each other: redactions first, then spotlight dimming,
/// then highlighter ink (multiplied, so it never hides marks), then every other mark on top.
enum RenderLayer: Int, Comparable {
    case redaction, spotlight, highlight, markup
    static func < (a: RenderLayer, b: RenderLayer) -> Bool { a.rawValue < b.rawValue }
}

extension AnnotationKind {
    var renderLayer: RenderLayer {
        switch self {
        case .pixelate, .blur: .redaction
        case .spotlight: .spotlight
        case .highlighter: .highlight
        default: .markup
        }
    }
}

enum StepBadge {
    static func diameter(fontSize: Double) -> CGFloat { max(18, CGFloat(fontSize) * 1.75) }
}

enum SpotlightStyle {
    static let cornerRadius: CGFloat = 10
    static let dimAlpha: CGFloat = 0.55
}

/// How readily a click picks up an existing mark instead of starting a new one.
enum HitMode {
    /// The Select tool (or ⌘ held with any tool): anywhere on a mark, including the inside of
    /// spotlights, redactions and filled shapes, and anywhere on a highlight.
    case select
    /// A drawing tool: only a mark's own ink — arrows, lines, outlines, pen strokes, text, steps —
    /// and the edges of spotlights and redactions. Drags that start inside a spotlight, redaction,
    /// highlight or filled shape draw a new mark there instead of moving the old one.
    case draw
}

enum AnnotationGeometry {
    /// Extra room for the soft drop shadow drawn under marks.
    static let shadowPadding: CGFloat = 5

    /// The mark's logical frame: used for hover and selection outlines, VoiceOver frames and
    /// hit-testing text.
    static func frame(of a: Annotation) -> CGRect {
        let w = CGFloat(a.style.lineWidth)
        switch a.kind.geometry {
        case .segment:
            return Constrain.rect(from: a.start, to: a.end)
        case .region:
            return a.rect.standardized
        case .stroke:
            return boundingBox(a.points).insetBy(dx: -w / 2, dy: -w / 2)
        case .text:
            return CGRect(origin: a.rect.origin, size: TextLayout.boxSize(text: a.text, fontSize: CGFloat(a.style.fontSize)))
        case .point:
            let d = StepBadge.diameter(fontSize: a.style.fontSize)
            return CGRect(x: a.rect.minX - d / 2, y: a.rect.minY - d / 2, width: d, height: d)
        }
    }

    /// Everything the annotation may paint (stroke, arrow head, shadow) — for invalidation.
    static func bounds(of a: Annotation) -> CGRect {
        let w = CGFloat(a.style.lineWidth)
        let pad = shadowPadding + 1
        switch a.kind {
        case .arrow:
            let m = ArrowGeometry.metrics(lineWidth: w, length: hypot(a.end.x - a.start.x, a.end.y - a.start.y))
            let r = max(m.headHalfWidth, w)
            return frame(of: a).insetBy(dx: -(r + pad), dy: -(r + pad))
        case .line, .rectangle, .ellipse, .pen:
            return frame(of: a).insetBy(dx: -(w / 2 + pad), dy: -(w / 2 + pad))
        case .highlighter:
            return frame(of: a).insetBy(dx: -2, dy: -2)
        case .pixelate, .blur, .spotlight:
            return a.rect.standardized.insetBy(dx: -2, dy: -2)
        case .text, .step:
            return frame(of: a).insetBy(dx: -(pad + 2), dy: -(pad + 2))
        }
    }

    static func handles(for a: Annotation) -> [(kind: HandleKind, point: CGPoint)] {
        switch a.kind.geometry {
        case .segment: [(.start, a.start), (.end, a.end)]
        case .region: rectHandles(a.rect.standardized)
        case .stroke, .text, .point: []
        }
    }

    static func rectHandles(_ r: CGRect) -> [(kind: HandleKind, point: CGPoint)] {
        [
            (.topLeft, CGPoint(x: r.minX, y: r.minY)), (.top, CGPoint(x: r.midX, y: r.minY)),
            (.topRight, CGPoint(x: r.maxX, y: r.minY)), (.right, CGPoint(x: r.maxX, y: r.midY)),
            (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)), (.bottom, CGPoint(x: r.midX, y: r.maxY)),
            (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)), (.left, CGPoint(x: r.minX, y: r.midY)),
        ]
    }

    /// Drags one handle of `rect` to `point`. Corners keep the opposite corner fixed (Shift makes
    /// a square); edges move one side. The result is standardized, so dragging past flips it.
    static func resize(_ rect: CGRect, handle: HandleKind, to point: CGPoint, square: Bool) -> CGRect {
        let r = rect.standardized
        func corner(anchor: CGPoint) -> CGRect {
            Constrain.rect(from: anchor, to: square ? Constrain.square(from: anchor, to: point) : point)
        }
        switch handle {
        case .topLeft: return corner(anchor: CGPoint(x: r.maxX, y: r.maxY))
        case .topRight: return corner(anchor: CGPoint(x: r.minX, y: r.maxY))
        case .bottomRight: return corner(anchor: CGPoint(x: r.minX, y: r.minY))
        case .bottomLeft: return corner(anchor: CGPoint(x: r.maxX, y: r.minY))
        case .top: return Constrain.rect(from: CGPoint(x: r.minX, y: point.y), to: CGPoint(x: r.maxX, y: r.maxY))
        case .bottom: return Constrain.rect(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.maxX, y: point.y))
        case .left: return Constrain.rect(from: CGPoint(x: point.x, y: r.minY), to: CGPoint(x: r.maxX, y: r.maxY))
        case .right: return Constrain.rect(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: point.x, y: r.maxY))
        case .start, .end: return r
        }
    }

    /// True when `point` touches the annotation. `tolerance` is in image points.
    static func hitTest(_ a: Annotation, at p: CGPoint, tolerance: CGFloat, mode: HitMode = .select) -> Bool {
        let w = CGFloat(a.style.lineWidth)
        switch a.kind {
        case .arrow:
            if distance(from: p, toSegment: a.start, a.end) <= max(w * 0.6, 1) + tolerance { return true }
            return ArrowGeometry.path(from: a.start, to: a.end, lineWidth: w).contains(p)
        case .line:
            return distance(from: p, toSegment: a.start, a.end) <= w / 2 + tolerance
        case .rectangle, .ellipse:
            let r = a.rect.standardized
            let shape = a.kind == .rectangle ? CGPath(rect: r, transform: nil) : CGPath(ellipseIn: r, transform: nil)
            if a.style.filled, mode == .select {
                if shape.contains(p) { return true }
            }
            let ring = shape.copy(strokingWithWidth: w + tolerance * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
            return ring.contains(p)
        case .pen:
            return distance(from: p, toPolyline: a.points) <= w / 2 + tolerance
        case .highlighter:
            // Wide, see-through ink that usually sits right next to more text to mark.
            guard mode == .select else { return false }
            return distance(from: p, toPolyline: a.points) <= w / 2 + tolerance
        case .pixelate, .blur, .spotlight:
            let r = a.rect.standardized
            guard r.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return false }
            // Drawing tools only pick a region up by its edge; inside it they draw.
            return mode == .select || !r.insetBy(dx: tolerance, dy: tolerance).contains(p)
        case .text:
            return frame(of: a).insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .step:
            let radius = StepBadge.diameter(fontSize: a.style.fontSize) / 2
            return hypot(p.x - a.rect.minX, p.y - a.rect.minY) <= radius + tolerance
        }
    }

    /// The annotation drawn on top at `point`, respecting render layers and creation order.
    static func topmost(in annotations: [Annotation], at point: CGPoint, tolerance: CGFloat, excluding excluded: UUID? = nil,
                        mode: HitMode = .select) -> Annotation? {
        let ordered = annotations.enumerated().sorted { lhs, rhs in
            let l = lhs.element.kind.renderLayer, r = rhs.element.kind.renderLayer
            return l != r ? l > r : lhs.offset > rhs.offset
        }
        return ordered.first { $0.element.id != excluded && hitTest($0.element, at: point, tolerance: tolerance, mode: mode) }?.element
    }

    /// Step numbers by annotation id: 1, 2, 3… in creation order, so deleting one renumbers the rest.
    static func stepNumbers(_ annotations: [Annotation]) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        var n = 0
        for a in annotations where a.kind == .step {
            n += 1
            result[a.id] = n
        }
        return result
    }

    static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func distance(from p: CGPoint, toPolyline points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        guard points.count > 1 else { return hypot(p.x - first.x, p.y - first.y) }
        var best = CGFloat.infinity
        for i in 1..<points.count {
            best = min(best, distance(from: p, toSegment: points[i - 1], points[i]))
        }
        return best
    }
}
