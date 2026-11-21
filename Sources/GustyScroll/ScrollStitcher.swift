import CoreGraphics
import Foundation
import GustyCore

/// Stitches frames of a region that was scrolled downward into one tall image.
public enum ScrollStitcher {
    /// Stitches `frames` (in capture order, all the same size) into one image.
    ///
    /// Frames that show no movement, scrolled back up, or can't be matched with confidence are
    /// skipped. Blank background revealed by elastic overscroll past the end of the content is
    /// removed again when the content springs back. Returns the first frame alone when nothing
    /// could be stitched, and nil when `frames` is empty or unreadable.
    public static func stitch(_ frames: [CGImage]) -> CGImage? {
        let session = ScrollStitchSession()
        for frame in frames {
            if session.addFrame(frame) == .limitReached { break }
        }
        return session.result()
    }
}

/// Incremental stitching: feed frames one at a time as they're captured; only the rows that
/// scrolled into view are appended, so each frame costs the same no matter how tall the result is.
///
/// The output is the first frame's fixed header (e.g. a sticky toolbar) once, then the scrolled
/// body, then the *last* frame's fixed footer. Not thread-safe; use from one task at a time.
public final class ScrollStitchSession {
    public enum Outcome: Equatable, Sendable {
        /// The first frame; it becomes the starting point.
        case started
        /// The frame scrolled further down and the result grew by `rows` pixels.
        case appended(rows: Int)
        /// Nothing moved since the last kept frame.
        case noMovement
        /// The content moved up; the frame was skipped. Scroll down again to continue.
        case scrolledBack
        /// The content moved back up over blank rows at the bottom of the result — the background
        /// revealed by elastic overscroll at the end of a page, springing back. Those rows were
        /// removed again: the result shrank by `rows` pixels and this frame is the new reference.
        case trimmed(rows: Int)
        /// No confident match with the last kept frame (scrolled too far, or the content changed).
        case lostTrack
        /// The frame's size differs from the first frame's.
        case sizeMismatch
        /// The result reached the maximum height; no more frames are accepted.
        case limitReached
        /// The image couldn't be decoded into pixels.
        case unreadable

        /// True when the frame was kept (it is now the reference for the next one).
        public var keptFrame: Bool {
            switch self {
            case .started, .appended, .trimmed: true
            default: false
            }
        }
    }

    public static let defaultMaxHeight = 40_000
    /// Hard memory ceiling for the stitched pixels, whatever the width.
    static let maxBytes = 640 * 1024 * 1024

    public let maxHeight: Int
    public private(set) var width = 0
    public private(set) var frameHeight = 0
    /// Frames that were kept as the reference (the first frame plus every appended or trimmed one).
    public private(set) var keptFrameCount = 0

    private struct Frame {
        var pixels: PixelBuffer
        var signature: FrameSignature
    }

    private var last: Frame?
    private var tuning: MatchTuning?
    private var hasMatched = false
    private var header: [UInt8] = []
    private var headerRows = 0
    private var body: [UInt8] = []
    private var bodyRows = 0
    /// Row of `last` where the footer starts (everything above it is already in the output).
    private var bodyEnd = 0
    /// Height of the fixed top band in the match that made `last` the reference. Rows of `last`
    /// from here down to `bodyEnd` are the newest rows of `body`.
    private var lastTop = 0

    public init(maxHeight: Int = ScrollStitchSession.defaultMaxHeight) {
        self.maxHeight = max(maxHeight, 1)
    }

    /// Height in pixels of the stitched result so far.
    public var height: Int {
        guard last != nil else { return 0 }
        guard hasMatched else { return frameHeight }
        return headerRows + bodyRows + (frameHeight - bodyEnd)
    }

    /// The height limit actually enforced (lower than `maxHeight` for extremely wide frames).
    public var effectiveMaxHeight: Int {
        guard width > 0 else { return maxHeight }
        return min(maxHeight, max(frameHeight, ScrollStitchSession.maxBytes / (width * 4)))
    }

    /// True once the result has reached the height limit.
    public var isFull: Bool { last != nil && height >= effectiveMaxHeight }

    /// Adds a frame; returns true when it was kept (see `Outcome.keptFrame`).
    @discardableResult
    public func add(_ frame: CGImage) -> Bool {
        addFrame(frame).keptFrame
    }

    /// Adds a frame and reports exactly what happened.
    public func addFrame(_ frame: CGImage) -> Outcome {
        if last != nil, frame.width != width || frame.height != frameHeight { return .sizeMismatch }
        if isFull { return .limitReached }
        guard let pixels = PixelBuffer(image: frame) else { return .unreadable }
        return add(pixels)
    }

    @discardableResult
    func add(_ pixels: PixelBuffer) -> Outcome {
        guard let last else {
            guard pixels.width > 0, pixels.height > 0 else { return .unreadable }
            width = pixels.width
            frameHeight = pixels.height
            tuning = MatchTuning(width: width, height: frameHeight)
            self.last = Frame(pixels: pixels, signature: FrameSignature(pixels))
            keptFrameCount = 1
            return .started
        }
        guard pixels.width == width, pixels.height == frameHeight else { return .sizeMismatch }
        guard !isFull else { return .limitReached }
        let tuning = self.tuning ?? MatchTuning(width: width, height: frameHeight)

        let signature = FrameSignature(pixels)
        switch FrameMatcher.match(last.signature, signature, tuning) {
        case .identical:
            return .noMovement
        case .noMatch:
            return .lostTrack
        case .shifted(let offset, let top, let bottom):
            let next = Frame(pixels: pixels, signature: signature)
            if offset < 0 {
                return rewind(to: next, from: last, by: -offset, top: top, bottom: bottom, tuning) ?? .scrolledBack
            }
            append(next, after: last, offset: offset, top: top, bottom: bottom)
            return .appended(rows: offset)
        }
    }

    /// Undoes elastic overscroll. Pulling past the end of a page reveals blank background below
    /// the content, which `append` stitches like any other new rows. When the content springs
    /// back, the next frame is scrolled up by `k`, and the `k` rows that just left the bottom of
    /// the view are that background: they're removed again and `next` becomes the reference, so
    /// the result ends where the page does.
    ///
    /// Returns nil (the frame is skipped as a scroll back) when the rows that left the view hold
    /// anything but one flat colour, so scrolling back up over real content never shortens the
    /// result. Removing flat rows is always safe: scrolling down again appends them once more.
    private func rewind(to next: Frame, from prev: Frame, by k: Int, top: Int, bottom: Int, _ tuning: MatchTuning) -> Outcome? {
        let newEnd = frameHeight - bottom
        // Rows cut..<newEnd of `prev` scrolled out of view below `next`'s moving region.
        let cut = newEnd - k
        guard hasMatched, k > 0, cut >= lastTop, cut < newEnd else { return nil }
        // Rows of `body` that showed them (negative: `prev`'s footer rows above the cut, which
        // stay in the output, move into the body instead).
        let removed = bodyEnd - cut
        guard removed <= bodyRows, FrameMatcher.isBlank(prev.signature, rows: cut..<newEnd, tuning) else { return nil }
        let rowBytes = width * 4
        if removed > 0 {
            body.removeLast(removed * rowBytes)
        } else if removed < 0 {
            body.append(contentsOf: prev.pixels.bytes[(bodyEnd * rowBytes)..<(cut * rowBytes)])
        }
        // The output loses exactly the k blank rows: header + body + `next`'s fixed footer.
        bodyRows -= removed
        bodyEnd = newEnd
        lastTop = top
        last = next
        keptFrameCount += 1
        return .trimmed(rows: k)
    }

    /// Appends the rows of `next` that lie below what's already stitched. The result always grows
    /// by exactly `d` rows: rows held back above a fixed footer are still shown via the footer.
    private func append(_ next: Frame, after prev: Frame, offset d: Int, top: Int, bottom: Int) {
        let h = frameHeight
        let rowBytes = width * 4
        if !hasMatched {
            // First movement: the band that stayed put at the top is the header; everything below
            // it in the first frame is body (the cursor starts there).
            headerRows = top
            header = Array(prev.pixels.bytes[0..<(top * rowBytes)])
            bodyEnd = top
            hasMatched = true
        }

        // Rows of `prev` below the cursor that scroll out of `next`'s moving region come from `prev`.
        let cursor = bodyEnd
        let fromPrevEnd = max(cursor, min(top + d, h - bottom))
        var added = 0
        if fromPrevEnd > cursor {
            body.append(contentsOf: prev.pixels.bytes[(cursor * rowBytes)..<(fromPrevEnd * rowBytes)])
            added += fromPrevEnd - cursor
        }
        // The rest continues in `next`, down to its fixed footer.
        let start = fromPrevEnd - d
        let end = max(start, h - bottom)
        if end > start {
            body.append(contentsOf: next.pixels.bytes[(start * rowBytes)..<(end * rowBytes)])
            added += end - start
        }
        bodyRows += added
        bodyEnd = end
        lastTop = top
        last = next
        keptFrameCount += 1
    }

    /// The stitched image so far, or nil before the first frame.
    public func result() -> CGImage? {
        guard let last else { return nil }
        guard hasMatched else { return last.pixels.makeImage() }
        let rowBytes = width * 4
        var data = Data(capacity: height * rowBytes)
        data.append(contentsOf: header)
        data.append(contentsOf: body)
        data.append(contentsOf: last.pixels.bytes[(bodyEnd * rowBytes)..<(frameHeight * rowBytes)])
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
            space: last.pixels.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// A small image of the bottom of the result, fitted to `maxPixelWidth` × `maxPixelHeight`
    /// (never upscaled). Cheap: it samples only the rows it needs.
    public func preview(maxPixelWidth: Int, maxPixelHeight: Int) -> CGImage? {
        guard let last, maxPixelWidth > 0, maxPixelHeight > 0 else { return nil }
        let total = height
        guard total > 0 else { return nil }
        let geometry = PreviewGeometry(sourceWidth: width, sourceHeight: total, maxWidth: maxPixelWidth, maxHeight: maxPixelHeight)
        let rowBytes = width * 4

        // Sample about two source rows per output row so text stays legible after filtering.
        let samples = min(geometry.visibleRows, geometry.outputHeight * 2)
        var bytes = [UInt8](repeating: 0, count: samples * rowBytes)
        bytes.withUnsafeMutableBytes { out in
            guard let dst = out.baseAddress else { return }
            for i in 0..<samples {
                let row = geometry.firstVisibleRow + i * geometry.visibleRows / samples
                copyRow(row, of: last, into: dst + i * rowBytes, rowBytes: rowBytes)
            }
        }
        guard let strip = PixelBuffer.makeImage(bytes: bytes, width: width, height: samples, colorSpace: last.pixels.colorSpace) else { return nil }
        if strip.width == geometry.outputWidth, strip.height == geometry.outputHeight { return strip }
        return ImageOps.resized(strip, toPixelWidth: geometry.outputWidth, height: geometry.outputHeight)
    }

    private func copyRow(_ row: Int, of last: Frame, into dst: UnsafeMutableRawPointer, rowBytes: Int) {
        func copy(_ source: [UInt8], row r: Int) {
            source.withUnsafeBytes { src in
                guard let base = src.baseAddress, (r + 1) * rowBytes <= src.count else { return }
                dst.copyMemory(from: base + r * rowBytes, byteCount: rowBytes)
            }
        }
        guard hasMatched else { return copy(last.pixels.bytes, row: row) }
        if row < headerRows { return copy(header, row: row) }
        if row < headerRows + bodyRows { return copy(body, row: row - headerRows) }
        copy(last.pixels.bytes, row: bodyEnd + row - headerRows - bodyRows)
    }
}

/// Which part of a tall image a fixed-size, width-fitted preview shows (the bottom).
struct PreviewGeometry: Equatable {
    var outputWidth: Int
    var outputHeight: Int
    /// Source rows shown, counted from the bottom.
    var visibleRows: Int
    var firstVisibleRow: Int

    init(sourceWidth: Int, sourceHeight: Int, maxWidth: Int, maxHeight: Int) {
        let scale = min(1, Double(maxWidth) / Double(max(sourceWidth, 1)))
        outputWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
        visibleRows = max(1, min(sourceHeight, Int(Double(maxHeight) / scale)))
        outputHeight = max(1, min(maxHeight, Int((Double(visibleRows) * scale).rounded())))
        firstVisibleRow = sourceHeight - visibleRows
    }
}
