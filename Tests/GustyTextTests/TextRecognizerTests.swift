import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import Testing
@testable import GustyText

// MARK: - Fixtures

/// Renders `lines` in black ~32pt system font on a white background.
/// `lineGaps[i]` is extra space (pixels) inserted *before* line i (defaults to normal leading).
private func renderText(
    _ lines: [String],
    width: Int = 900,
    fontSize: CGFloat = 32,
    lineGaps: [CGFloat]? = nil,
    canvasHeight: Int? = nil
) throws -> CGImage {
    let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
        ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
    let lineHeight = (fontSize * 1.35).rounded()
    let margin: CGFloat = 40
    let gaps = lineGaps ?? Array(repeating: 0, count: lines.count)
    let contentHeight = margin * 2 + lineHeight * CGFloat(lines.count) + gaps.reduce(0, +)
    let height = canvasHeight ?? Int(contentHeight.rounded(.up))

    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let ctx = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    var baselineFromTop = margin
    for (i, line) in lines.enumerated() {
        baselineFromTop += gaps[i] + lineHeight
        let attributed = NSAttributedString(
            string: line,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        )
        let ctLine = CTLineCreateWithAttributedString(attributed)
        // CoreGraphics' origin is bottom-left; leave room for descenders.
        ctx.textPosition = CGPoint(x: 36, y: CGFloat(height) - baselineFromTop + fontSize * 0.3)
        CTLineDraw(ctLine, ctx)
    }
    return try #require(ctx.makeImage())
}

/// Renders two columns of text side by side (black ~28pt system font on white), lines aligned.
private func renderColumns(_ left: [String], _ right: [String], columnWidth: Int = 700, gutter: Int = 120) throws -> CGImage {
    let fontSize: CGFloat = 28
    let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
        ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
    let lineHeight = (fontSize * 1.4).rounded()
    let margin = 40
    let width = margin * 2 + columnWidth * 2 + gutter
    let height = margin * 2 + Int(lineHeight) * max(left.count, right.count)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let ctx = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (column, lines) in [left, right].enumerated() {
        let x = CGFloat(margin + column * (columnWidth + gutter))
        for (i, line) in lines.enumerated() {
            let attributed = NSAttributedString(
                string: line,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let baselineFromTop = CGFloat(margin) + lineHeight * CGFloat(i + 1)
            ctx.textPosition = CGPoint(x: x, y: CGFloat(height) - baselineFromTop + fontSize * 0.3)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
        }
    }
    return try #require(ctx.makeImage())
}

private func makeQRCode(_ message: String, modulePixels: CGFloat = 10, quietZone: Int = 60) throws -> CGImage {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(message.utf8)
    filter.correctionLevel = "M"
    let output = try #require(filter.outputImage)
        .transformed(by: CGAffineTransform(scaleX: modulePixels, y: modulePixels))
    let context = CIContext(options: [.useSoftwareRenderer: true])
    let code = try #require(context.createCGImage(output, from: output.extent))

    // Put it on a generous white canvas so the detector sees a proper quiet zone.
    let side = code.width + quietZone * 2
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let ctx = try #require(CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    ctx.interpolationQuality = .none
    ctx.draw(code, in: CGRect(x: quietZone, y: quietZone, width: code.width, height: code.height))
    return try #require(ctx.makeImage())
}

private func blankImage(width: Int, height: Int) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let ctx = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(ctx.makeImage())
}

/// Lower-cases and collapses whitespace inside each line so tests don't depend on Vision's casing
/// or spacing choices, while still checking words and line structure.
private func normalizedLines(_ text: String) -> [String] {
    text.components(separatedBy: "\n").map { line in
        line.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// MARK: - Vision integration

@Suite("TextRecognizer (Vision)", .serialized)
struct TextRecognizerVisionTests {
    @Test func recognizesLinesInReadingOrder() async throws {
        let lines = ["The quick brown fox", "jumps over the lazy dog", "Pack my box with five dozen jugs"]
        let image = try renderText(lines)
        let result = try await TextRecognizer.recognize(in: image)
        #expect(normalizedLines(result.text) == lines.map { $0.lowercased() })
        #expect(result.barcodes.isEmpty)
    }

    @Test func separatesParagraphsWithABlankLine() async throws {
        let lines = ["Morning meeting notes", "Ship the release today", "Lunch is at noon"]
        // A large gap before the third line makes it a new paragraph.
        let image = try renderText(lines, lineGaps: [0, 0, 120])
        let result = try await TextRecognizer.recognize(in: image)
        #expect(normalizedLines(result.text) == [
            "morning meeting notes", "ship the release today", "", "lunch is at noon",
        ])
    }

    @Test func decodesQRCode() async throws {
        let payload = "GustyShot test payload 42"
        let image = try makeQRCode(payload)
        let result = try await TextRecognizer.recognize(in: image)
        #expect(result.barcodes == [payload])
    }

    @Test func blankImageGivesEmptyResult() async throws {
        let result = try await TextRecognizer.recognize(in: try blankImage(width: 400, height: 300))
        #expect(result.isEmpty)
        #expect(result == TextRecognizer.Result())
    }

    @Test func tinyImageGivesEmptyResultWithoutCallingVision() async throws {
        let result = try await TextRecognizer.recognize(in: try blankImage(width: 2, height: 2))
        #expect(result.isEmpty)
    }

    @Test func readsSideBySideColumnsOneAfterTheOther() async throws {
        let left = [
            "Screenshots stay on this Mac and never",
            "travel anywhere else unless you choose",
            "to share them yourself with a friend or",
            "a colleague through any app you like.",
        ]
        let right = [
            "Recordings work the same way as images",
            "and are kept in the folder you picked in",
            "Settings, next to the history of every",
            "capture that you made on this computer.",
        ]
        let image = try renderColumns(left, right)
        let result = try await TextRecognizer.recognize(in: image)
        #expect(normalizedLines(result.text) == (left + right).map { $0.lowercased() })
    }

    @Test func tallImagesAreTiledWithoutDuplicates() async throws {
        // 600 x ~2600 px: two tiles. The middle line sits inside the tiles' overlap.
        let lines = ["First line at the top", "Second line near the seam", "Third line at the bottom"]
        let image = try renderText(lines, width: 600, lineGaps: [0, 1_800, 600], canvasHeight: nil)
        #expect(TileLayout(width: image.width, height: image.height).bands.count >= 2)
        let result = try await TextRecognizer.recognize(in: image)
        #expect(normalizedLines(result.text) == [
            "first line at the top", "", "second line near the seam", "", "third line at the bottom",
        ])
    }
}

// MARK: - Pure logic

@Suite struct ReadingOrderTests {
    private func frag(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat = 0.1, h: CGFloat = 0.04) -> TextFragment {
        TextFragment(text: text, box: CGRect(x: x, y: y, width: w, height: h))
    }

    @Test func emptyInputGivesEmptyText() {
        #expect(ReadingOrder.compose([]) == "")
        #expect(ReadingOrder.compose([frag("   ", x: 0, y: 0)]) == "")
    }

    @Test func wordsOnALineAreJoinedLeftToRight() {
        let fragments = [
            frag("world", x: 0.4, y: 0.101),
            frag("Hello", x: 0.1, y: 0.1),
            frag("again", x: 0.7, y: 0.098),
        ]
        #expect(ReadingOrder.compose(fragments) == "Hello world again")
    }

    @Test func linesAreOrderedTopToBottomDespiteInputOrder() {
        let fragments = [
            frag("third", x: 0.1, y: 0.20),
            frag("first", x: 0.1, y: 0.10),
            frag("second", x: 0.1, y: 0.15),
            frag("line", x: 0.3, y: 0.152),
        ]
        #expect(ReadingOrder.compose(fragments) == "first\nsecond line\nthird")
    }

    @Test func largeGapStartsANewParagraph() {
        let fragments = [
            frag("a", x: 0.1, y: 0.10),
            frag("b", x: 0.1, y: 0.15),
            frag("c", x: 0.1, y: 0.20),
            frag("d", x: 0.1, y: 0.40),
            frag("e", x: 0.1, y: 0.45),
        ]
        #expect(ReadingOrder.compose(fragments) == "a\nb\nc\n\nd\ne")
    }

    @Test func evenlyDoubleSpacedTextHasNoParagraphBreaks() {
        let fragments = (0..<5).map { frag("line\($0)", x: 0.1, y: 0.1 + CGFloat($0) * 0.08) }
        #expect(ReadingOrder.compose(fragments) == "line0\nline1\nline2\nline3\nline4")
    }

    @Test func twoLinesFarApartAreParagraphs() {
        let fragments = [frag("Title", x: 0.1, y: 0.1), frag("Footer", x: 0.1, y: 0.8)]
        #expect(ReadingOrder.compose(fragments) == "Title\n\nFooter")
    }

    @Test func tallFragmentDoesNotSwallowNeighbouringLines() {
        // A big heading next to two small lines must stay its own line.
        let fragments = [
            frag("Heading", x: 0.1, y: 0.10, h: 0.10),
            frag("small one", x: 0.1, y: 0.205, h: 0.03),
            frag("small two", x: 0.1, y: 0.24, h: 0.03),
        ]
        let lines = ReadingOrder.group(fragments)
        #expect(lines.map(\.text) == ["Heading", "small one", "small two"])
    }

    @Test func whitespaceInsideFragmentsIsTrimmed() {
        #expect(ReadingOrder.compose([frag("  padded \n", x: 0.1, y: 0.1)]) == "padded")
    }

    // MARK: Columns

    /// One column of prose: a fragment per line, all full width except where `widths` says.
    private func column(_ lines: [String], x: CGFloat, width: CGFloat = 0.42, top: CGFloat = 0.2, widths: [Int: CGFloat] = [:]) -> [TextFragment] {
        lines.enumerated().map { i, text in
            frag(text, x: x, y: top + CGFloat(i) * 0.045, w: widths[i] ?? width, h: 0.03)
        }
    }

    private let leftProse = [
        "Liquid Glass panels float above the",
        "content and bend the light that sits",
        "beneath them, so the controls stay",
        "legible without hiding the page that",
    ]
    private let rightProse = [
        "they sit on. Use them only for things",
        "that float, such as the capture HUDs,",
        "the recording bar and the thumbnails",
        "that appear after every screenshot.",
    ]

    @Test func sideBySideColumnsAreReadOneAfterTheOther() {
        let fragments = column(leftProse, x: 0.05) + column(rightProse, x: 0.53, widths: [3: 0.3])
        // The left column ends mid-sentence, so the text simply continues in the right one.
        #expect(ReadingOrder.compose(fragments.shuffled()) == (leftProse + rightProse).joined(separator: "\n"))
    }

    @Test func aColumnEndingAParagraphIsFollowedByABlankLine() {
        let fragments = column(leftProse, x: 0.05, widths: [3: 0.2]) + column(rightProse, x: 0.53)
        let text = ReadingOrder.compose(fragments)
        #expect(text == leftProse.joined(separator: "\n") + "\n\n" + rightProse.joined(separator: "\n"))
    }

    @Test func titleAndFooterAcrossBothColumnsStayInPlace() {
        let fragments = [frag("A Short Guide To Glass", x: 0.3, y: 0.05, w: 0.4, h: 0.04)]
            + column(leftProse, x: 0.05)
            + column(rightProse, x: 0.53, widths: [3: 0.3])
            + [frag("Page 3 of 12, printed from the help viewer", x: 0.25, y: 0.5, w: 0.5, h: 0.03)]
        let text = ReadingOrder.compose(fragments)
        #expect(text == "A Short Guide To Glass\n\n"
            + (leftProse + rightProse).joined(separator: "\n")
            + "\n\nPage 3 of 12, printed from the help viewer")
    }

    @Test func aHeadingOverTheFirstColumnStartsIt() {
        let fragments = [frag("Introduction", x: 0.05, y: 0.15, w: 0.15, h: 0.03)]
            + column(leftProse, x: 0.05)
            + column(rightProse, x: 0.53, widths: [3: 0.3])
        let lines = ReadingOrder.compose(fragments).components(separatedBy: "\n")
        #expect(lines == ["Introduction"] + leftProse + rightProse)
    }

    @Test func threeColumnsAreReadLeftToRight() {
        let a = ["First column words that keep going", "on and on until the edge is near", "and then it wraps onto the next"]
        let b = ["Second column words that keep on", "going until they reach the edge and", "then wrap again onto the line below"]
        let c = ["Third column words that read on and", "on until the far edge of the page is", "reached and the line wraps once more"]
        let fragments = column(a, x: 0.03, width: 0.28) + column(b, x: 0.36, width: 0.28) + column(c, x: 0.69, width: 0.28)
        #expect(ReadingOrder.compose(fragments).components(separatedBy: "\n") == a + b + c)
    }

    @Test func labelsAndValuesStayOnTheirRows() {
        let rows = [("Name:", "John Appleseed"), ("Email:", "john@example.com"), ("Phone:", "555-0100"),
                    ("Address:", "1 Infinite Loop, Cupertino"), ("Notes:", "Prefers email")]
        let fragments = rows.enumerated().flatMap { i, row in
            [frag(row.0, x: 0.05, y: 0.1 + CGFloat(i) * 0.05, w: 0.1, h: 0.03),
             frag(row.1, x: 0.3, y: 0.1 + CGFloat(i) * 0.05, w: 0.4, h: 0.03)]
        }
        #expect(ReadingOrder.compose(fragments) == rows.map { "\($0.0) \($0.1)" }.joined(separator: "\n"))
    }

    @Test func lineNumbersStayBesideTheirCode() {
        let code = ["import Foundation and every other module", "let value = computeSomethingRatherLong()",
                    "print(value, separator: \", \", terminator: \"\")", "return value * 2 + offset - correction"]
        let fragments = code.enumerated().flatMap { i, line in
            [frag("\(i + 1)", x: 0.02, y: 0.1 + CGFloat(i) * 0.045, w: 0.02, h: 0.03),
             frag(line, x: 0.1, y: 0.1 + CGFloat(i) * 0.045, w: 0.6, h: 0.03)]
        }
        #expect(ReadingOrder.compose(fragments).components(separatedBy: "\n") == code.enumerated().map { "\($0 + 1) \($1)" })
    }

    @Test func tablesOfShortCellsStayRowByRow() {
        let rows = [["Report.pdf", "2.1 MB", "PDF document"], ["Notes.txt", "4 KB", "Plain text"],
                    ["Photo.png", "1.4 MB", "PNG image"], ["Archive.zip", "88 MB", "ZIP archive"]]
        let fragments = rows.enumerated().flatMap { i, row in
            row.enumerated().map { k, cell in frag(cell, x: 0.05 + CGFloat(k) * 0.3, y: 0.1 + CGFloat(i) * 0.05, w: 0.15, h: 0.03) }
        }
        #expect(ReadingOrder.compose(fragments) == rows.map { $0.joined(separator: " ") }.joined(separator: "\n"))
    }

    @Test func gutterWidthIsMeasuredInPixelsNotNormalizedUnits() {
        // In a tall, narrow image the same normalized gap is only a sliver of a few pixels.
        let fragments = column(leftProse, x: 0.05) + column(rightProse, x: 0.53)
        let interleaved = zip(leftProse, rightProse).map { "\($0) \($1)" }.joined(separator: "\n")
        #expect(ReadingOrder.compose(fragments, aspectRatio: 0.1) == interleaved)
    }

    @Test func gutterNarrowsToFitEveryLine() {
        // Binary fractions, so the bounds compare exactly.
        let line = TextLine(fragments: [frag("left", x: 0.125, y: 0, w: 0.375), frag("right", x: 0.625, y: 0, w: 0.25)], minY: 0, maxY: 0.04)
        let gutter = ReadingOrder.Gutter(lowerBound: 0.375, upperBound: 0.75)
        #expect(gutter.narrowed(by: line, minWidth: 0.0625) == ReadingOrder.Gutter(lowerBound: 0.5, upperBound: 0.625))
        #expect(gutter.narrowed(by: line, minWidth: 0.25) == nil)
        let crossing = TextLine(fragments: [frag("wide", x: 0.2, y: 0, w: 0.6)], minY: 0, maxY: 0.04)
        #expect(gutter.narrowed(by: crossing, minWidth: 0.01) == nil)
        let inside = TextLine(fragments: [frag("3", x: 0.5, y: 0, w: 0.02)], minY: 0, maxY: 0.04)
        #expect(gutter.narrowed(by: inside, minWidth: 0.01) == nil)
    }
}

@Suite struct TileLayoutTests {
    @Test func shortImagesUseOneBand() {
        let layout = TileLayout(width: 1200, height: 2000)
        #expect(layout.bands == [TileLayout.Band(rows: 0..<2000, owned: 0..<2000)])
    }

    @Test(arguments: [(600, 2600), (800, 10_000), (300, 40_000), (2000, 9_000)])
    func bandsCoverAndOwnEveryRowExactlyOnce(width: Int, height: Int) {
        let bands = TileLayout(width: width, height: height).bands
        #expect(bands.count > 1)
        #expect(bands.first?.rows.lowerBound == 0)
        #expect(bands.last?.rows.upperBound == height)
        #expect(bands.first?.owned.lowerBound == 0)
        #expect(bands.last?.owned.upperBound == height)
        for (a, b) in zip(bands, bands.dropFirst()) {
            #expect(a.owned.upperBound == b.owned.lowerBound)          // owned ranges partition the image
            #expect(a.rows.upperBound - b.rows.lowerBound >= TileLayout.overlap)  // real overlap
            // A line centred in the owned zone has at least half the overlap of margin in its tile.
            #expect(a.rows.upperBound - a.owned.upperBound >= TileLayout.overlap / 2)
            #expect(b.owned.lowerBound - b.rows.lowerBound >= TileLayout.overlap / 2)
        }
    }

    @Test func boxesMapBackToImageCoordinates() {
        let band = TileLayout.Band(rows: 1000..<3000, owned: 1100..<2900)
        let mapped = TileLayout.mapToImage(CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.1), band: band, imageHeight: 4000)
        #expect(abs(mapped.minY - 0.5) < 1e-9)       // (1000 + 0.5*2000) / 4000
        #expect(abs(mapped.height - 0.05) < 1e-9)    // 0.1*2000 / 4000
        #expect(mapped.minX == 0.2 && mapped.width == 0.3)
        #expect(TileLayout.owns(band, box: mapped, imageHeight: 4000))
    }
}

@Suite struct TextRecognizerHelperTests {
    @Test func visionRectsAreFlippedToTopLeft() {
        let flipped = TextRecognizer.topLeftBox(CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.1))
        #expect(abs(flipped.minY - 0.2) < 1e-9)
        #expect(flipped.minX == 0.1)
    }

    @Test func barcodesAreDedupedAndOrderedTopToBottom() {
        let codes = [
            TextRecognizer.PositionedCode(payload: "B", box: CGRect(x: 0.1, y: 0.6, width: 0.1, height: 0.1)),
            TextRecognizer.PositionedCode(payload: "A", box: CGRect(x: 0.5, y: 0.1, width: 0.1, height: 0.1)),
            TextRecognizer.PositionedCode(payload: "B", box: CGRect(x: 0.6, y: 0.9, width: 0.1, height: 0.1)),
            TextRecognizer.PositionedCode(payload: "", box: .zero),
        ]
        #expect(TextRecognizer.orderedPayloads(codes) == ["A", "B"])
    }

    @Test func onlySmallImagesAreUpscaled() {
        #expect(TextRecognizer.upscaleFactor(width: 1000, height: 800) == 1)
        #expect(TextRecognizer.upscaleFactor(width: 300, height: 30) == 4)
        #expect(TextRecognizer.upscaleFactor(width: 300, height: 48) == 2)
        #expect(TextRecognizer.upscaleFactor(width: 300, height: 10) == 4)
    }
}
