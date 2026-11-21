import CoreGraphics
import Foundation

/// One piece of recognized text and where it sits in the image.
struct TextFragment: Equatable, Sendable {
    var text: String
    /// Normalized image coordinates (0…1) with a **top-left** origin: y grows downward.
    var box: CGRect
}

/// A visual line: fragments that share a horizontal band, ordered left to right.
struct TextLine: Equatable, Sendable {
    var fragments: [TextFragment]
    var minY: CGFloat
    var maxY: CGFloat

    var height: CGFloat { maxY - minY }
    var midY: CGFloat { (minY + maxY) / 2 }
    var text: String { fragments.map(\.text).joined(separator: " ") }
}

/// Lines read top to bottom without jumping to another column.
struct TextFlow: Equatable, Sendable {
    var lines: [TextLine]

    /// Horizontal extent of the flow's text.
    var minX: CGFloat { lines.map(\.minX).min() ?? 0 }
    var maxX: CGFloat { lines.map(\.maxX).max() ?? 0 }
}

extension TextLine {
    var minX: CGFloat { fragments.map(\.box.minX).min() ?? 0 }
    var maxX: CGFloat { fragments.map(\.box.maxX).max() ?? 0 }
}

/// Rebuilds natural reading order from unordered OCR observations.
///
/// Fragments are grouped into visual lines (top to bottom), each line is read left to right with
/// single spaces between fragments, lines are joined with `\n`, and a blank line is inserted where
/// the vertical gap is clearly larger than the document's usual line spacing (a new paragraph).
///
/// Side-by-side columns of prose (a two-column article or PDF) are read one column after the
/// other instead of line by line across the page. Everything else that shares a row — labels and
/// values, table cells, a line-number gutter — stays joined on one line.
///
/// Pure and deterministic, so it is unit-tested without Vision.
enum ReadingOrder {
    /// Two boxes belong to the same line when their vertical overlap covers at least this fraction
    /// of the shorter one.
    static let sameLineOverlap: CGFloat = 0.5
    /// A gap is a paragraph break when it exceeds this many typical line heights…
    static let paragraphGapInLineHeights: CGFloat = 0.8
    /// …and is also this much larger than the typical gap between lines.
    static let paragraphGapOverTypicalGap: CGFloat = 1.6

    // Column detection
    /// Narrowest empty vertical strip between two columns, in text heights.
    static let minGutterInLineHeights: CGFloat = 0.8
    /// Fewest lines with text on each side of a gutter, and…
    static let minColumnLines = 3
    /// …fewest lines with text on both sides of it, for a pair of columns.
    static let minSideBySideLines = 2
    /// A column of prose is at least this many text heights wide…
    static let minProseWidthInLineHeights: CGFloat = 8
    /// …at least this share of its lines reach this fraction of its width (wrapped text)…
    static let minFullLineShare: CGFloat = 0.5
    static let fullLineFraction: CGFloat = 0.75
    /// …and its lines are this many characters long (median).
    static let minProseCharacters = 20
    /// Columns inside columns are looked for this many levels deep.
    static let maxColumnDepth = 4

    /// Joins `fragments` into text in reading order.
    ///
    /// - Parameter aspectRatio: The image's width divided by its height, to compare the
    ///   normalized horizontal gaps between fragments with their normalized heights.
    static func compose(_ fragments: [TextFragment], aspectRatio: CGFloat = 1) -> String {
        let flows = arrange(fragments, aspectRatio: aspectRatio)
        let all = flows.flatMap(\.lines)
        guard !all.isEmpty else { return "" }
        let threshold = paragraphThreshold(lineHeights: all.map(\.height), gaps: flows.flatMap { gaps(in: $0.lines) })
        var out = ""
        var previous: (line: TextLine, flow: TextFlow)?
        for flow in flows {
            for (i, line) in flow.lines.enumerated() {
                if let previous {
                    if i == 0, line.midY <= previous.line.midY {
                        // Back up to the top of the next column: the text runs on unless the last
                        // line stopped short of its column's edge (the end of a paragraph).
                        let width = previous.flow.maxX - previous.flow.minX
                        let full = previous.line.maxX - previous.line.minX >= width * fullLineFraction
                        out += full ? "\n" : "\n\n"
                    } else {
                        out += isParagraphGap(line.minY - previous.line.maxY, threshold) ? "\n\n" : "\n"
                    }
                }
                out += line.text
                previous = (line, flow)
            }
        }
        return out
    }

    /// Groups fragments into lines sorted top to bottom; fragments inside a line sorted left to right.
    static func group(_ fragments: [TextFragment]) -> [TextLine] {
        let cleaned = fragments.compactMap { f -> TextFragment? in
            let text = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, f.box.height.isFinite, f.box.width.isFinite else { return nil }
            return TextFragment(text: text, box: f.box.standardized)
        }
        let sorted = cleaned.sorted { a, b in
            a.box.midY != b.box.midY ? a.box.midY < b.box.midY : a.box.minX < b.box.minX
        }

        var lines: [TextLine] = []
        for fragment in sorted {
            var bestIndex: Int?
            var bestOverlap: CGFloat = 0
            for (i, line) in lines.enumerated() {
                let overlap = min(line.maxY, fragment.box.maxY) - max(line.minY, fragment.box.minY)
                let shorter = max(min(line.height, fragment.box.height), .ulpOfOne)
                let ratio = overlap / shorter
                if ratio >= sameLineOverlap, ratio > bestOverlap {
                    bestOverlap = ratio
                    bestIndex = i
                }
            }
            if let i = bestIndex {
                lines[i].fragments.append(fragment)
                // Track the line's band as the mean of its members so one tall fragment can't
                // stretch it over the neighbouring line.
                let n = CGFloat(lines[i].fragments.count)
                lines[i].minY += (fragment.box.minY - lines[i].minY) / n
                lines[i].maxY += (fragment.box.maxY - lines[i].maxY) / n
            } else {
                lines.append(TextLine(fragments: [fragment], minY: fragment.box.minY, maxY: fragment.box.maxY))
            }
        }

        for i in lines.indices {
            lines[i].fragments.sort { $0.box.minX < $1.box.minX }
        }
        lines.sort { $0.midY < $1.midY }
        return lines
    }

    /// Vertical gaps between consecutive lines.
    static func gaps(in lines: [TextLine]) -> [CGFloat] {
        lines.count < 2 ? [] : (1..<lines.count).map { lines[$0].minY - lines[$0 - 1].maxY }
    }

    /// The gap above which a new paragraph starts, or nil when lines have no height.
    static func paragraphThreshold(lineHeights: [CGFloat], gaps: [CGFloat]) -> CGFloat? {
        let lineHeight = median(lineHeights)
        guard lineHeight > 0 else { return nil }
        // With only one or two gaps there is no "usual" spacing to compare against, so assume
        // ordinary single spacing.
        let typicalGap = gaps.count >= 3 ? max(median(gaps), 0) : lineHeight * 0.4
        return max(lineHeight * paragraphGapInLineHeights, typicalGap * paragraphGapOverTypicalGap)
    }

    static func isParagraphGap(_ gap: CGFloat, _ threshold: CGFloat?) -> Bool {
        threshold.map { gap > $0 } ?? false
    }

    // MARK: Columns

    /// An empty vertical strip between columns, in normalized x.
    struct Gutter: Equatable {
        var lowerBound: CGFloat
        var upperBound: CGFloat

        var width: CGFloat { upperBound - lowerBound }
        var mid: CGFloat { (lowerBound + upperBound) / 2 }

        /// The part of the gutter `line` leaves clear, or nil when the line crosses it or leaves
        /// less than `minWidth`.
        func narrowed(by line: TextLine, minWidth: CGFloat) -> Gutter? {
            var g = self
            for box in line.fragments.map(\.box) where box.maxX > g.lowerBound && box.minX < g.upperBound {
                if box.minX <= g.lowerBound {
                    g.lowerBound = box.maxX          // reaches in from the left
                } else if box.maxX >= g.upperBound {
                    g.upperBound = box.minX          // reaches in from the right
                } else {
                    return nil                       // sits inside it
                }
                if g.width < minWidth { return nil }
            }
            return g.width >= minWidth ? g : nil
        }
    }

    /// Text size and image shape, to measure horizontal distances in text heights.
    struct ColumnMetrics {
        var lineHeight: CGFloat
        var aspectRatio: CGFloat

        var minGutter: CGFloat { minGutterInLineHeights * lineHeight / aspectRatio }
        func widthInLineHeights(_ width: CGFloat) -> CGFloat { width * aspectRatio / lineHeight }
    }

    /// Splits fragments into flows in reading order: single-column stretches as they are, and
    /// each run of side-by-side prose columns as its left column, then its right one (each
    /// searched for further columns in turn).
    static func arrange(_ fragments: [TextFragment], aspectRatio: CGFloat, depth: Int = 0) -> [TextFlow] {
        let lines = group(fragments)
        guard !lines.isEmpty else { return [] }
        let lineHeight = median(lines.map(\.height))
        guard depth < maxColumnDepth, lines.count >= minColumnLines, lineHeight > 0,
              aspectRatio.isFinite, aspectRatio > 0 else { return [TextFlow(lines: lines)] }
        let metrics = ColumnMetrics(lineHeight: lineHeight, aspectRatio: aspectRatio)

        var flows: [TextFlow] = []
        var pending: [TextLine] = []
        var i = 0
        while i < lines.count {
            guard var run = columnRun(at: i, in: lines, metrics) else {
                pending.append(lines[i])
                i += 1
                continue
            }
            // Lines just above that stay clear of the gutter (a heading over the first column, a
            // column that starts higher than its neighbour) belong to the run too.
            var start = i
            while let above = pending.last, let gutter = run.gutter.narrowed(by: above, minWidth: metrics.minGutter) {
                run.gutter = gutter
                pending.removeLast()
                start -= 1
            }
            if !pending.isEmpty {
                flows.append(TextFlow(lines: pending))
                pending = []
            }
            let members = lines[start..<run.end].flatMap(\.fragments)
            let mid = run.gutter.mid
            flows += arrange(members.filter { $0.box.midX < mid }, aspectRatio: aspectRatio, depth: depth + 1)
            flows += arrange(members.filter { $0.box.midX >= mid }, aspectRatio: aspectRatio, depth: depth + 1)
            i = run.end
        }
        if !pending.isEmpty { flows.append(TextFlow(lines: pending)) }
        return flows
    }

    /// Lines `i..<end` and the gutter that splits them into two columns of prose, if a wide
    /// enough gap on line `i` stays clear on the following lines.
    static func columnRun(at i: Int, in lines: [TextLine], _ metrics: ColumnMetrics) -> (gutter: Gutter, end: Int)? {
        let line = lines[i]
        let candidates = zip(line.fragments, line.fragments.dropFirst())
            .map { Gutter(lowerBound: $0.box.maxX, upperBound: $1.box.minX) }
            .filter { $0.width >= metrics.minGutter }
            .sorted { $0.width > $1.width }
        for candidate in candidates {
            guard var gutter = candidate.narrowed(by: line, minWidth: metrics.minGutter) else { continue }
            var end = i + 1
            while end < lines.count, let narrower = gutter.narrowed(by: lines[end], minWidth: metrics.minGutter) {
                gutter = narrower
                end += 1
            }
            if isColumnPair(lines[i..<end], split: gutter.mid, metrics) { return (gutter, end) }
        }
        return nil
    }

    /// Whether the text left and right of `split` reads as two columns of prose, rather than
    /// a label/value list, a table, or a line-number gutter.
    static func isColumnPair(_ lines: ArraySlice<TextLine>, split: CGFloat, _ metrics: ColumnMetrics) -> Bool {
        var left: [[TextFragment]] = []
        var right: [[TextFragment]] = []
        var sideBySide = 0
        for line in lines {
            let l = line.fragments.filter { $0.box.midX < split }
            let r = line.fragments.filter { $0.box.midX >= split }
            if !l.isEmpty { left.append(l) }
            if !r.isEmpty { right.append(r) }
            if !l.isEmpty, !r.isEmpty { sideBySide += 1 }
        }
        return sideBySide >= minSideBySideLines && isProse(left, metrics) && isProse(right, metrics)
    }

    /// Whether line pieces look like wrapped prose: enough lines in a wide column, most of them
    /// long and reaching (nearly) across it.
    static func isProse(_ pieces: [[TextFragment]], _ metrics: ColumnMetrics) -> Bool {
        guard pieces.count >= minColumnLines else { return false }
        let extents = pieces.map { piece in
            (minX: piece.map(\.box.minX).min() ?? 0, maxX: piece.map(\.box.maxX).max() ?? 0)
        }
        let width = (extents.map(\.maxX).max() ?? 0) - (extents.map(\.minX).min() ?? 0)
        guard width > 0, metrics.widthInLineHeights(width) >= minProseWidthInLineHeights else { return false }
        let full = extents.filter { $0.maxX - $0.minX >= width * fullLineFraction }.count
        guard CGFloat(full) >= CGFloat(pieces.count) * minFullLineShare else { return false }
        let lengths = pieces.map { piece in CGFloat(piece.map(\.text.count).reduce(piece.count - 1, +)) }
        return median(lengths) >= CGFloat(minProseCharacters)
    }

    static func median(_ values: [CGFloat]) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count.isMultiple(of: 2) ? (s[mid - 1] + s[mid]) / 2 : s[mid]
    }
}

/// Splits very tall images into overlapping horizontal bands so Vision sees text at a legible
/// relative size (it scales each request's input down to a fixed working resolution).
struct TileLayout: Equatable, Sendable {
    struct Band: Equatable, Sendable {
        /// Rows of the image this band covers (top-left origin).
        var rows: Range<Int>
        /// The rows this band is responsible for; results centred elsewhere belong to a neighbour.
        var owned: Range<Int>
    }

    var bands: [Band]

    static let minimumTileHeight = 2048
    static let overlap = 256

    init(width: Int, height: Int) {
        let tile = max(width * 2, TileLayout.minimumTileHeight)
        guard height > tile + tile / 4 else {
            bands = [Band(rows: 0..<max(height, 0), owned: 0..<max(height, 0))]
            return
        }
        let step = tile - TileLayout.overlap
        var starts: [Int] = []
        var start = 0
        while true {
            starts.append(start)
            if start + tile >= height { break }
            start = min(start + step, height - tile)
        }
        var result: [Band] = []
        for (i, s) in starts.enumerated() {
            let rows = s..<min(s + tile, height)
            let ownStart = i == 0 ? 0 : (s + min(starts[i - 1] + tile, height)) / 2
            let ownEnd = i == starts.count - 1 ? height : (starts[i + 1] + rows.upperBound) / 2
            result.append(Band(rows: rows, owned: ownStart..<ownEnd))
        }
        bands = result
    }

    /// Converts a box that is normalized (top-left origin) within `band` into one normalized
    /// within the whole image.
    static func mapToImage(_ box: CGRect, band: Band, imageHeight: Int) -> CGRect {
        let h = CGFloat(max(imageHeight, 1))
        let bandHeight = CGFloat(band.rows.count)
        return CGRect(
            x: box.minX,
            y: (CGFloat(band.rows.lowerBound) + box.minY * bandHeight) / h,
            width: box.width,
            height: box.height * bandHeight / h
        )
    }

    /// Whether a box (normalized within the whole image, top-left origin) belongs to `band`.
    static func owns(_ band: Band, box: CGRect, imageHeight: Int) -> Bool {
        let centreRow = box.midY * CGFloat(imageHeight)
        return centreRow >= CGFloat(band.owned.lowerBound) && centreRow < CGFloat(band.owned.upperBound)
    }
}
