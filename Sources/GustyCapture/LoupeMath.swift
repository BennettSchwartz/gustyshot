import CoreGraphics

/// Pure sampling maths for the magnifier loupe.
///
/// The loupe shows a `cells × cells` block of *image pixels* (top-left origin) around the pixel under the
/// pointer, each pixel drawn as one square cell. `cells` is odd so there is a single centre pixel.
enum LoupeMath {
    /// Pixels shown across the loupe.
    static let cells = 15
    /// On-screen size of one magnified pixel, in points (≈8× zoom).
    static let cellSize: CGFloat = 8

    struct PixelPoint: Equatable, Sendable {
        var x: Int
        var y: Int
    }

    /// The image pixel under a pointer at `local` (display-local points, top-left origin), clamped to the image.
    static func centerPixel(displayLocal local: CGPoint, scale: CGFloat, imageWidth: Int, imageHeight: Int) -> PixelPoint {
        let k = scale > 0 && scale.isFinite ? scale : 1
        let x = Int((local.x * k).rounded(.down))
        let y = Int((local.y * k).rounded(.down))
        return PixelPoint(x: min(max(x, 0), max(imageWidth - 1, 0)), y: min(max(y, 0), max(imageHeight - 1, 0)))
    }

    /// Converts an overlay-view-local point (bottom-left origin) to display-local (top-left origin) points.
    static func displayLocal(fromView p: CGPoint, viewHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: viewHeight - p.y)
    }

    /// The pixel rect (top-left origin) sampled around `center`; may extend past the image edges.
    static func sampleRect(center: PixelPoint, cells n: Int = cells) -> CGRect {
        let half = n / 2
        return CGRect(x: center.x - half, y: center.y - half, width: n, height: n)
    }

    /// The part of a sample that lies inside the image.
    struct Visible: Equatable, Sendable {
        /// Pixel rect to crop from the image (top-left origin).
        var crop: CGRect
        /// Where that crop goes inside the loupe, in cells from the loupe's top-left.
        var column: Int
        var row: Int
        var columns: Int
        var rows: Int
    }

    static func visiblePortion(of sample: CGRect, imageWidth: Int, imageHeight: Int) -> Visible? {
        let bounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let crop = sample.intersection(bounds)
        guard !crop.isNull, crop.width >= 1, crop.height >= 1 else { return nil }
        return Visible(
            crop: crop,
            column: Int(crop.minX - sample.minX),
            row: Int(crop.minY - sample.minY),
            columns: Int(crop.width),
            rows: Int(crop.height)
        )
    }

    /// Frame (loupe-local, bottom-left origin, points) for the visible cells of a `cells`-wide loupe.
    static func frame(for v: Visible, cells n: Int = cells, cellSize s: CGFloat = cellSize) -> CGRect {
        let side = CGFloat(n) * s
        let x = CGFloat(v.column) * s
        let h = CGFloat(v.rows) * s
        let yTop = CGFloat(v.row) * s
        return CGRect(x: x, y: side - yTop - h, width: CGFloat(v.columns) * s, height: h)
    }

    /// Frame (loupe-local, bottom-left origin) of the centre cell.
    static func centerCellFrame(cells n: Int = cells, cellSize s: CGFloat = cellSize) -> CGRect {
        let i = CGFloat(n / 2)
        return CGRect(x: i * s, y: i * s, width: s, height: s)
    }

    /// Positions of the interior grid lines (same for both axes), in points from the loupe's edge.
    static func gridLineOffsets(cells n: Int = cells, cellSize s: CGFloat = cellSize) -> [CGFloat] {
        guard n > 1 else { return [] }
        return (1..<n).map { CGFloat($0) * s }
    }

    /// "812, 344" — the pointer's display-local position in whole points.
    static func coordinateLabel(displayLocal p: CGPoint) -> String {
        "\(Int(p.x.rounded(.down))), \(Int(p.y.rounded(.down)))"
    }
}
