import CoreGraphics
import Foundation
import GustyCore
import Testing
@testable import GustyScroll

// MARK: - Synthetic content

/// Deterministic PRNG so every run builds the same pages.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
}

/// An opaque RGBA image held as bytes (top row first) with helpers to cut and compose it.
struct Bitmap: Equatable {
    var width: Int
    var height: Int
    var bytes: [UInt8]

    init(width: Int, height: Int, fill: UInt8 = 255) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: fill, count: width * height * 4)
    }

    init(width: Int, rows: [UInt8]) {
        self.width = width
        height = rows.count / (width * 4)
        bytes = rows
    }

    init?(_ image: CGImage) {
        guard let raw = ImageOps.rgbaBytes(image) else { return nil }
        self.init(width: raw.width, rows: raw.bytes)
    }

    mutating func set(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        let i = (y * width + x) * 4
        bytes[i] = r; bytes[i + 1] = g; bytes[i + 2] = b; bytes[i + 3] = 255
    }

    mutating func fill(x: Range<Int>, y: Range<Int>, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        for yy in y.clamped(to: 0..<height) {
            for xx in x.clamped(to: 0..<width) { set(xx, yy, r, g, b) }
        }
    }

    func rows(_ range: Range<Int>) -> [UInt8] {
        Array(bytes[(range.lowerBound * width * 4)..<(range.upperBound * width * 4)])
    }

    /// Only the given columns of every row (to ignore an overlay strip).
    func columns(_ range: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(height * range.count * 4)
        for y in 0..<height {
            let start = (y * width + range.lowerBound) * 4
            out.append(contentsOf: bytes[start..<(start + range.count * 4)])
        }
        return out
    }

    func image() -> CGImage? { ImageOps.image(fromRGBA: bytes, width: width, height: height) }
}

enum Synthetic {
    /// A tall "document" with noise-like rows, text-like glyph lines, blank gaps, solid bands and
    /// gradients, so both exact and repeated rows occur.
    static func page(width: Int, height: Int, seed: UInt64) -> Bitmap {
        var rng = SplitMix64(state: seed)
        var bmp = Bitmap(width: width, height: height)
        var y = 0
        while y < height {
            let kind = rng.int(0..<5)
            let blockHeight: Int
            switch kind {
            case 0: // noise-like rows
                blockHeight = rng.int(16..<64)
                for yy in y..<min(height, y + blockHeight) {
                    for x in 0..<width { bmp.set(x, yy, rng.byte(), rng.byte(), rng.byte()) }
                }
            case 1: // text-like block: lines of "glyphs" with ragged tops and bottoms
                blockHeight = rng.int(60..<200)
                var lineTop = y + 4
                while lineTop + 16 < min(height, y + blockHeight) {
                    var x = 8 + rng.int(0..<10)
                    let lineEnd = width - 8 - rng.int(0..<max(width / 3, 1))
                    while x < lineEnd {
                        let glyphWidth = rng.int(3..<10)
                        let shade = UInt8(20 + rng.int(0..<60))
                        bmp.fill(
                            x: x..<min(x + glyphWidth, lineEnd),
                            y: (lineTop + rng.int(0..<4))..<(lineTop + 10 + rng.int(0..<5)),
                            shade, shade, UInt8(min(255, Int(shade) + 30))
                        )
                        x += glyphWidth + 1 + rng.int(0..<3) + (rng.int(0..<6) == 0 ? 7 : 0)
                    }
                    lineTop += 19
                }
            case 2: // blank gap
                blockHeight = rng.int(8..<48)
            case 3: // solid colour band
                blockHeight = rng.int(4..<28)
                bmp.fill(x: 0..<width, y: y..<(y + blockHeight), rng.byte(), rng.byte(), rng.byte())
            default: // vertical gradient (every row distinct but smooth)
                blockHeight = rng.int(30..<90)
                let (r, g, b) = (Int(rng.byte() / 2), Int(rng.byte() / 2), Int(rng.byte() / 2))
                for (k, yy) in (y..<min(height, y + blockHeight)).enumerated() {
                    bmp.fill(x: 0..<width, y: yy..<(yy + 1), UInt8(r + k), UInt8(g + k / 2), UInt8(b + k))
                }
            }
            y += blockHeight
        }
        return bmp
    }

    /// A fixed toolbar-like bar.
    static func bar(width: Int, height: Int, seed: UInt64, dark: Bool) -> Bitmap {
        var rng = SplitMix64(state: seed)
        let base: UInt8 = dark ? 38 : 232
        var bmp = Bitmap(width: width, height: height, fill: base)
        bmp.fill(x: 0..<width, y: 0..<height, base, base, base &+ 6)
        bmp.fill(x: 0..<width, y: (dark ? height - 1 : 0)..<(dark ? height : 1), 120, 120, 120)
        var x = 10
        while x < width - 30 {
            let w = rng.int(12..<40)
            let ink: UInt8 = dark ? 220 : 60
            bmp.fill(x: x..<(x + w), y: (height / 2 - 5)..<(height / 2 + 5), ink, ink, ink)
            x += w + rng.int(8..<24)
        }
        return bmp
    }

    /// A viewport: optional header, `page` rows starting at `scroll`, optional footer.
    static func frame(page: Bitmap, scroll: Int, bodyHeight: Int, header: Bitmap? = nil, footer: Bitmap? = nil) -> Bitmap {
        var rows: [UInt8] = []
        if let header { rows += header.bytes }
        rows += page.rows(scroll..<(scroll + bodyHeight))
        if let footer { rows += footer.bytes }
        return Bitmap(width: page.width, rows: rows)
    }

    /// A viewport pulled `overscroll` rows past the end of `page` (elastic overscroll): the page's
    /// last rows pushed up, flat background below them, and optionally an overlay scroll bar
    /// thumb squashed against the bottom of the track.
    static func overscrolled(
        page: Bitmap, bodyHeight: Int, by overscroll: Int, header: Bitmap? = nil, footer: Bitmap? = nil, thumb: Bool = false
    ) -> Bitmap {
        var body = Bitmap(width: page.width, rows: page.rows((page.height - bodyHeight + overscroll)..<page.height))
        var background = Bitmap(width: page.width, height: overscroll)
        background.fill(x: 0..<page.width, y: 0..<overscroll, 214, 216, 220)
        body.bytes += background.bytes
        body.height += overscroll
        if thumb {
            body.fill(x: (page.width - 9)..<(page.width - 2), y: (bodyHeight - 30)..<(bodyHeight - 4), 90, 90, 96)
        }
        var rows: [UInt8] = []
        if let header { rows += header.bytes }
        rows += body.bytes
        if let footer { rows += footer.bytes }
        return Bitmap(width: page.width, rows: rows)
    }

    /// A page of noise: no two rows alike and none of them blank.
    static func noise(width: Int, height: Int, seed: UInt64) -> Bitmap {
        var rng = SplitMix64(state: seed)
        var bmp = Bitmap(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width { bmp.set(x, y, rng.byte(), rng.byte(), rng.byte()) }
        }
        return bmp
    }

    /// The image a perfect stitch of frames reaching `lastScroll` should produce.
    static func expected(page: Bitmap, lastScroll: Int, bodyHeight: Int, header: Bitmap? = nil, footer: Bitmap? = nil) -> Bitmap {
        var rows: [UInt8] = []
        if let header { rows += header.bytes }
        rows += page.rows(0..<(lastScroll + bodyHeight))
        if let footer { rows += footer.bytes }
        return Bitmap(width: page.width, rows: rows)
    }
}

private func stitched(_ frames: [Bitmap]) throws -> Bitmap {
    let images = try frames.map { try #require($0.image()) }
    let result = try #require(ScrollStitcher.stitch(images))
    return try #require(Bitmap(result))
}

// MARK: - Stitching

@Suite struct ScrollStitcherTests {
    static let width = 320
    static let page = Synthetic.page(width: width, height: 3_200, seed: 7)
    static let header = Synthetic.bar(width: width, height: 40, seed: 1, dark: true)
    static let footer = Synthetic.bar(width: width, height: 24, seed: 2, dark: false)

    /// 1 px steps, a duplicate frame, large jumps, scrolling back up, then down again.
    static let scrolls = [0, 1, 2, 2, 150, 120, 330, 331, 520, 700, 690, 650, 880, 1_060, 1_250, 1_251, 1_430, 1_600]

    @Test func reproducesPageWithFixedHeaderPixelExactly() throws {
        let body = 260
        let frames = Self.scrolls.map { Synthetic.frame(page: Self.page, scroll: $0, bodyHeight: body, header: Self.header) }
        let result = try stitched(frames)
        let expected = Synthetic.expected(page: Self.page, lastScroll: 1_600, bodyHeight: body, header: Self.header)
        #expect(result.height == expected.height)
        #expect(result == expected)
    }

    @Test func reproducesPageWithHeaderAndFooterPixelExactly() throws {
        let body = 300
        let frames = Self.scrolls.map {
            Synthetic.frame(page: Self.page, scroll: $0, bodyHeight: body, header: Self.header, footer: Self.footer)
        }
        let result = try stitched(frames)
        let expected = Synthetic.expected(page: Self.page, lastScroll: 1_600, bodyHeight: body, header: Self.header, footer: Self.footer)
        #expect(result.height == expected.height)
        #expect(result == expected)
    }

    @Test func reproducesPageWithoutFixedBars() throws {
        let body = 240
        let frames = [0, 60, 61, 200, 200, 380, 300, 520, 700].map { Synthetic.frame(page: Self.page, scroll: $0, bodyHeight: body) }
        let result = try stitched(frames)
        #expect(result == Synthetic.expected(page: Self.page, lastScroll: 700, bodyHeight: body))
    }

    @Test func toleratesMovingOverlayScrollBarThumb() throws {
        let body = 280
        let thumbColumns = (Self.width - 9)..<(Self.width - 2)
        let scrolls = [0, 40, 41, 160, 300, 470, 600]
        let frames = scrolls.map { scroll -> Bitmap in
            var f = Synthetic.frame(page: Self.page, scroll: scroll, bodyHeight: body, header: Self.header)
            let top = 44 + scroll / 6
            f.fill(x: thumbColumns, y: top..<(top + 60), 90, 90, 96)
            return f
        }
        let result = try stitched(frames)
        let expected = Synthetic.expected(page: Self.page, lastScroll: 600, bodyHeight: body, header: Self.header)
        #expect(result.height == expected.height)
        #expect(result.columns(0..<thumbColumns.lowerBound) == expected.columns(0..<thumbColumns.lowerBound))
    }

    @Test func fallsBackWhenNoRowIsPixelIdentical() throws {
        // A thin strip at the right edge changes colour every frame, so every row's exact hash
        // differs between frames and only the tolerant comparison can line them up.
        let body = 260
        let strip = (Self.width - 3)..<Self.width
        let scrolls = [0, 50, 170, 260, 400]
        let frames = scrolls.enumerated().map { index, scroll -> Bitmap in
            var f = Synthetic.frame(page: Self.page, scroll: scroll, bodyHeight: body, header: Self.header)
            let shade = UInt8(100 + index * 25)
            f.fill(x: strip, y: 0..<f.height, shade, shade, shade)
            return f
        }
        let result = try stitched(frames)
        let expected = Synthetic.expected(page: Self.page, lastScroll: 400, bodyHeight: body, header: Self.header)
        #expect(result.height == expected.height)
        #expect(result.columns(0..<strip.lowerBound) == expected.columns(0..<strip.lowerBound))
    }

    @Test func singleFrameIsReturnedUnchanged() throws {
        let frame = Synthetic.frame(page: Self.page, scroll: 100, bodyHeight: 200, header: Self.header)
        #expect(try stitched([frame]) == frame)
        #expect(try stitched([frame, frame, frame]) == frame)
    }

    @Test func emptyInputGivesNil() {
        #expect(ScrollStitcher.stitch([]) == nil)
    }

    @Test func framesOfAnotherSizeAreSkipped() throws {
        let a = Synthetic.frame(page: Self.page, scroll: 0, bodyHeight: 200)
        let odd = Bitmap(width: 100, rows: Synthetic.page(width: 100, height: 120, seed: 3).bytes)
        let b = Synthetic.frame(page: Self.page, scroll: 90, bodyHeight: 200)
        #expect(try stitched([a, odd, b]) == Synthetic.expected(page: Self.page, lastScroll: 90, bodyHeight: 200))
    }
}

// MARK: - Session behaviour

@Suite struct ScrollStitchSessionTests {
    let page = Synthetic.page(width: 240, height: 2_400, seed: 11)

    private func pixels(_ bmp: Bitmap) -> PixelBuffer {
        PixelBuffer(bytes: bmp.bytes, width: bmp.width, height: bmp.height)
    }

    @Test func reportsWhatHappenedToEachFrame() {
        let session = ScrollStitchSession()
        let body = 200
        func add(_ scroll: Int) -> ScrollStitchSession.Outcome {
            session.add(pixels(Synthetic.frame(page: page, scroll: scroll, bodyHeight: body)))
        }
        #expect(add(0) == .started)
        #expect(add(0) == .noMovement)
        #expect(add(30) == .appended(rows: 30))
        #expect(add(10) == .scrolledBack)
        #expect(add(30) == .noMovement)
        #expect(add(600) == .lostTrack)            // no overlap at all with the last kept frame
        #expect(add(140) == .appended(rows: 110))
        #expect(session.keptFrameCount == 3)
        #expect(session.height == 140 + body)
        #expect(session.width == 240)
    }

    @Test func boolAddMatchesKeptFrames() throws {
        let session = ScrollStitchSession()
        let a = try #require(Synthetic.frame(page: page, scroll: 0, bodyHeight: 200).image())
        let b = try #require(Synthetic.frame(page: page, scroll: 80, bodyHeight: 200).image())
        #expect(session.add(a))
        #expect(!session.add(a))
        #expect(session.add(b))
        #expect(session.result()?.height == 280)
    }

    @Test func stopsAtTheHeightLimit() {
        let session = ScrollStitchSession(maxHeight: 500)
        var scroll = 0
        var outcome = session.add(pixels(Synthetic.frame(page: page, scroll: 0, bodyHeight: 200)))
        while !session.isFull, scroll < 1_000 {
            scroll += 100
            outcome = session.add(pixels(Synthetic.frame(page: page, scroll: scroll, bodyHeight: 200)))
        }
        #expect(session.isFull)
        #expect(outcome == .appended(rows: 100))
        #expect(session.height >= 500 && session.height < 500 + 200)
        #expect(session.add(pixels(Synthetic.frame(page: page, scroll: scroll + 100, bodyHeight: 200))) == .limitReached)
    }

    @Test func resultBeforeAnyFrameIsNil() {
        let session = ScrollStitchSession()
        #expect(session.result() == nil)
        #expect(session.preview(maxPixelWidth: 100, maxPixelHeight: 100) == nil)
        #expect(session.height == 0)
        #expect(!session.isFull)
    }

    // MARK: Elastic overscroll

    /// Scrolls to the end of a page, overscrolls into flat background (as a trackpad or Magic
    /// Mouse does), then springs back. The background must not end up in the result.
    @Test func overscrollAtTheEndIsRemovedWhenTheContentSpringsBack() throws {
        let page = Synthetic.page(width: 240, height: 2_000, seed: 31)
        let body = 600
        let session = ScrollStitchSession()
        func add(_ bmp: Bitmap) -> ScrollStitchSession.Outcome { session.add(pixels(bmp)) }

        for scroll in stride(from: 0, through: 1_350, by: 90) {
            #expect(add(Synthetic.frame(page: page, scroll: scroll, bodyHeight: body)).keptFrame)
        }
        #expect(add(Synthetic.frame(page: page, scroll: 1_400, bodyHeight: body)) == .appended(rows: 50))
        #expect(add(Synthetic.overscrolled(page: page, bodyHeight: body, by: 40)) == .appended(rows: 40))
        #expect(add(Synthetic.overscrolled(page: page, bodyHeight: body, by: 80)) == .appended(rows: 40))
        #expect(session.height == 2_080)
        #expect(add(Synthetic.overscrolled(page: page, bodyHeight: body, by: 50)) == .trimmed(rows: 30))
        #expect(add(Synthetic.frame(page: page, scroll: 1_400, bodyHeight: body)) == .trimmed(rows: 50))
        #expect(add(Synthetic.frame(page: page, scroll: 1_400, bodyHeight: body)) == .noMovement)

        let result = try #require(session.result().flatMap(Bitmap.init))
        #expect(result.height == 2_000)
        #expect(result == page)
    }

    @Test func overscrollWithFixedBarsAndAScrollBarIsRemovedInOneBounce() throws {
        let page = Synthetic.page(width: 240, height: 1_500, seed: 32)
        let header = Synthetic.bar(width: 240, height: 36, seed: 3, dark: true)
        let footer = Synthetic.bar(width: 240, height: 22, seed: 4, dark: false)
        let body = 400
        let session = ScrollStitchSession()
        for scroll in [0, 120, 240, 360, 480, 600, 720, 840, 960, 1_080, 1_100] {
            session.add(pixels(Synthetic.frame(page: page, scroll: scroll, bodyHeight: body, header: header, footer: footer)))
        }
        for overscroll in [30, 70, 95] {
            let frame = Synthetic.overscrolled(page: page, bodyHeight: body, by: overscroll, header: header, footer: footer, thumb: true)
            #expect(session.add(pixels(frame)).keptFrame)
        }
        // Springs straight back to the end in one frame.
        let end = Synthetic.frame(page: page, scroll: 1_100, bodyHeight: body, header: header, footer: footer)
        #expect(session.add(pixels(end)) == .trimmed(rows: 95))

        let result = try #require(session.result().flatMap(Bitmap.init))
        #expect(result == Synthetic.expected(page: page, lastScroll: 1_100, bodyHeight: body, header: header, footer: footer))
    }

    /// Scrolling back up over real content is skipped: the result keeps everything scrolled past.
    @Test func scrollingBackOverContentKeepsTheFurthestRows() throws {
        let page = Synthetic.noise(width: 200, height: 1_200, seed: 33)
        let session = ScrollStitchSession()
        for scroll in [0, 100, 200] {
            session.add(pixels(Synthetic.frame(page: page, scroll: scroll, bodyHeight: 300)))
        }
        #expect(session.add(pixels(Synthetic.frame(page: page, scroll: 150, bodyHeight: 300))) == .scrolledBack)
        #expect(session.height == 500)
        let result = try #require(session.result().flatMap(Bitmap.init))
        #expect(result == Synthetic.expected(page: page, lastScroll: 200, bodyHeight: 300))
    }

    /// Scrolling back over blank rows trims them; scrolling on brings them back, pixel exact.
    @Test func scrollingBackOverBlankRowsThenOnStaysExact() throws {
        var page = Synthetic.noise(width: 200, height: 1_500, seed: 34)
        page.fill(x: 0..<200, y: 500..<700, 255, 255, 255)
        let session = ScrollStitchSession()
        func add(_ scroll: Int) -> ScrollStitchSession.Outcome {
            session.add(pixels(Synthetic.frame(page: page, scroll: scroll, bodyHeight: 300)))
        }
        #expect(add(0) == .started)
        #expect(add(100) == .appended(rows: 100))
        #expect(add(250) == .appended(rows: 150))
        #expect(add(210) == .trimmed(rows: 40))
        #expect(session.height == 510)
        #expect(add(330) == .appended(rows: 120))
        #expect(add(450) == .appended(rows: 120))
        #expect(add(600) == .appended(rows: 150))
        let result = try #require(session.result().flatMap(Bitmap.init))
        #expect(result == Synthetic.expected(page: page, lastScroll: 600, bodyHeight: 300))
    }

    /// Random walks (mostly down, sometimes back up, through blank gaps and solid bands) that end
    /// with a run down past every earlier position must reproduce the page exactly.
    @Test(arguments: [41, 42, 43, 44, 45] as [UInt64])
    func randomScrollingWithBouncesIsPixelExact(seed: UInt64) throws {
        let page = Synthetic.page(width: 240, height: 3_000, seed: seed)
        let header = Synthetic.bar(width: 240, height: 30, seed: seed, dark: true)
        let footer = Synthetic.bar(width: 240, height: 20, seed: seed + 1, dark: false)
        let body = 320
        var rng = SplitMix64(state: seed)
        var scroll = 0
        var furthest = 0
        var scrolls = [0]
        while furthest < 2_200 {
            scroll = max(0, scroll + (rng.int(0..<4) == 0 ? -rng.int(1..<90) : rng.int(0..<140)))
            furthest = max(furthest, scroll)
            scrolls.append(scroll)
        }
        // Finish below every earlier frame.
        scrolls += [furthest + 60, furthest + 160]
        let session = ScrollStitchSession()
        for s in scrolls {
            let outcome = session.add(pixels(Synthetic.frame(page: page, scroll: s, bodyHeight: body, header: header, footer: footer)))
            #expect(outcome != .lostTrack, "lost track at scroll \(s)")
        }
        let result = try #require(session.result().flatMap(Bitmap.init))
        let expected = Synthetic.expected(page: page, lastScroll: furthest + 160, bodyHeight: body, header: header, footer: footer)
        #expect(result.height == expected.height)
        #expect(result == expected)
    }

    @Test func previewShowsTheBottomAtTheRequestedSize() throws {
        let session = ScrollStitchSession()
        for scroll in stride(from: 0, through: 1_200, by: 120) {
            session.add(pixels(Synthetic.frame(page: page, scroll: scroll, bodyHeight: 200)))
        }
        let preview = try #require(session.preview(maxPixelWidth: 120, maxPixelHeight: 300))
        #expect(preview.width == 120)
        #expect(preview.height == 300)

        // A short result fits entirely and is never upscaled.
        let small = ScrollStitchSession()
        small.add(pixels(Synthetic.frame(page: page, scroll: 0, bodyHeight: 100)))
        let whole = try #require(small.preview(maxPixelWidth: 480, maxPixelHeight: 600))
        #expect(whole.width == 240 && whole.height == 100)
    }
}

// MARK: - Matching internals

@Suite struct FrameMatcherTests {
    let page = Synthetic.page(width: 200, height: 1_600, seed: 5)

    private func signature(_ bmp: Bitmap) -> FrameSignature {
        FrameSignature(PixelBuffer(bytes: bmp.bytes, width: bmp.width, height: bmp.height))
    }

    @Test(arguments: [1, 2, 17, 90, 160])
    func findsTheScrollOffset(offset: Int) {
        let header = Synthetic.bar(width: 200, height: 30, seed: 9, dark: true)
        let a = signature(Synthetic.frame(page: page, scroll: 300, bodyHeight: 220, header: header))
        let b = signature(Synthetic.frame(page: page, scroll: 300 + offset, bodyHeight: 220, header: header))
        let tuning = MatchTuning(width: 200, height: 250)
        guard case let .shifted(found, top, _) = FrameMatcher.match(a, b, tuning) else {
            Issue.record("no match for offset \(offset)")
            return
        }
        #expect(found == offset)
        #expect(top >= 30)
    }

    @Test func detectsUpwardScroll() {
        let a = signature(Synthetic.frame(page: page, scroll: 400, bodyHeight: 220))
        let b = signature(Synthetic.frame(page: page, scroll: 340, bodyHeight: 220))
        guard case let .shifted(found, _, _) = FrameMatcher.match(a, b, MatchTuning(width: 200, height: 220)) else {
            Issue.record("upward scroll not recognised")
            return
        }
        #expect(found == -60)
    }

    @Test func identicalFramesAreIdentical() {
        let a = signature(Synthetic.frame(page: page, scroll: 100, bodyHeight: 220))
        #expect(FrameMatcher.match(a, a, MatchTuning(width: 200, height: 220)) == .identical)
    }

    @Test func unrelatedFramesDoNotMatch() {
        let other = Synthetic.page(width: 200, height: 400, seed: 99)
        let a = signature(Synthetic.frame(page: page, scroll: 100, bodyHeight: 220))
        let b = signature(Synthetic.frame(page: other, scroll: 0, bodyHeight: 220))
        #expect(FrameMatcher.match(a, b, MatchTuning(width: 200, height: 220)) == .noMatch)
    }

    @Test func fixedBandsFindHeaderAndFooter() {
        let header = Synthetic.bar(width: 200, height: 30, seed: 9, dark: true)
        let footer = Synthetic.bar(width: 200, height: 20, seed: 4, dark: false)
        let a = signature(Synthetic.frame(page: page, scroll: 0, bodyHeight: 200, header: header, footer: footer))
        let b = signature(Synthetic.frame(page: page, scroll: 70, bodyHeight: 200, header: header, footer: footer))
        let bands = FrameMatcher.fixedBands(a, b, MatchTuning(width: 200, height: 250))
        #expect(bands.top >= 30)
        #expect(bands.bottom >= 20)
        #expect(bands.top + bands.bottom < 250)
    }

    @Test func blankBandsAllowANarrowScrollBarButNoContent() {
        var bmp = Bitmap(width: 200, height: 120)
        bmp.fill(x: 0..<200, y: 0..<120, 214, 216, 220)
        bmp.fill(x: 191..<198, y: 20..<60, 90, 90, 96)            // overlay scroll bar thumb
        bmp.fill(x: 0..<200, y: 100..<120, 30, 30, 30)            // a dark band below
        bmp.fill(x: 20..<120, y: 80..<88, 40, 40, 40)             // a line of "text"
        let s = signature(bmp)
        let tuning = MatchTuning(width: 200, height: 120)
        #expect(FrameMatcher.isBlank(s, rows: 0..<80, tuning))
        #expect(FrameMatcher.isBlank(s, rows: 100..<120, tuning))
        #expect(!FrameMatcher.isBlank(s, rows: 60..<90, tuning))   // includes the text
        #expect(!FrameMatcher.isBlank(s, rows: 90..<110, tuning))  // two different colours
        #expect(!FrameMatcher.isBlank(s, rows: 0..<0, tuning))
    }

    @Test func tuningScalesWithFrameSize() {
        let narrow = MatchTuning(width: 200, height: 400)
        let wide = MatchTuning(width: 2_000, height: 1_600)
        #expect(narrow.maxBadBins >= 2 && narrow.maxBadBins <= 12)
        #expect(wide.maxBadBins >= 2 && wide.maxBadBins <= 16)
        #expect(narrow.minOverlap == 10 && wide.minOverlap == 40)
    }

    @Test func previewGeometryPinsToTheBottom() {
        let g = PreviewGeometry(sourceWidth: 1_000, sourceHeight: 10_000, maxWidth: 200, maxHeight: 400)
        #expect(g.outputWidth == 200)
        #expect(g.visibleRows == 2_000)
        #expect(g.outputHeight == 400)
        #expect(g.firstVisibleRow == 8_000)
        let short = PreviewGeometry(sourceWidth: 100, sourceHeight: 50, maxWidth: 200, maxHeight: 400)
        #expect(short.outputWidth == 100 && short.outputHeight == 50 && short.firstVisibleRow == 0)
    }
}

// MARK: - Performance

@Suite struct ScrollStitcherPerformanceTests {
    @Test func twentyLargeFramesStitchQuickly() throws {
        let width = 800, body = 600
        let page = Synthetic.page(width: width, height: body + 19 * 97, seed: 42)
        let frames = try (0..<20).map { try #require(Synthetic.frame(page: page, scroll: $0 * 97, bodyHeight: body).image()) }

        let clock = ContinuousClock()
        var result: CGImage?
        let elapsed = clock.measure { result = ScrollStitcher.stitch(frames) }
        let image = try #require(result)
        #expect(image.height == body + 19 * 97)
        // Generous bound so it also holds for unoptimized debug builds on slower machines.
        #expect(elapsed < .seconds(4), "stitching 20 frames of 800x600 took \(elapsed)")
    }
}
