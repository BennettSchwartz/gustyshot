import CoreGraphics
import Foundation
import GustyCore
import Vision

/// On-device text recognition (OCR) and barcode / QR code decoding, powered by Vision.
///
/// Nothing leaves the Mac: Vision runs its models locally, and this module never touches the
/// network. All work happens off the main thread.
public enum TextRecognizer {
    public struct Result: Sendable, Equatable {
        /// Recognized text in reading order: words on a line separated by spaces, lines by `\n`,
        /// paragraphs by a blank line. Empty when no text was found.
        public var text: String
        /// Decoded barcode / QR code payloads, top to bottom, without duplicates.
        public var barcodes: [String]

        public init(text: String = "", barcodes: [String] = []) {
            self.text = text
            self.barcodes = barcodes
        }

        /// True when neither text nor codes were found.
        public var isEmpty: Bool { text.isEmpty && barcodes.isEmpty }
    }

    /// Recognizes text and decodes barcodes in `image`.
    ///
    /// Returns an empty `Result` when nothing is found. Throws when text recognition fails and no
    /// barcode was found either (or when the task is cancelled). Always runs on a background
    /// executor, whatever actor calls it.
    @concurrent
    public static func recognize(in image: CGImage) async throws -> Result {
        guard image.width >= minimumSide, image.height >= minimumSide else { return Result() }
        let source = prepared(image)

        let layout = TileLayout(width: source.width, height: source.height)
        var fragments: [TextFragment] = []
        var codes: [PositionedCode] = []
        var textFailure: Error?
        var textSucceeded = false

        for band in layout.bands {
            try Task.checkCancellation()
            let tile: CGImage
            if band.rows.count == source.height {
                tile = source
            } else {
                let rect = CGRect(x: 0, y: band.rows.lowerBound, width: source.width, height: band.rows.count)
                guard let cropped = source.cropping(to: rect) else { continue }
                tile = cropped
            }

            async let textOutcome = capture { try await recognizeTextRetryingOnce(in: tile) }
            async let codeOutcome = capture { try await detectCodes(in: tile) }
            let (textResult, codeResult) = await (textOutcome, codeOutcome)

            switch textResult {
            case .success(let found):
                textSucceeded = true
                for f in found {
                    let mapped = TileLayout.mapToImage(f.box, band: band, imageHeight: source.height)
                    if TileLayout.owns(band, box: mapped, imageHeight: source.height) {
                        fragments.append(TextFragment(text: f.text, box: mapped))
                    }
                }
            case .failure(let error):
                if error is CancellationError { throw error }
                textFailure = textFailure ?? error
            }

            switch codeResult {
            case .success(let found):
                for c in found {
                    let mapped = TileLayout.mapToImage(c.box, band: band, imageHeight: source.height)
                    codes.append(PositionedCode(payload: c.payload, box: mapped))
                }
            case .failure(let error):
                if error is CancellationError { throw error }
                // Codes are a bonus: a failure here never hides recognized text.
                log.error("Barcode detection failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Don't report "no text" when recognition actually failed, unless codes were found.
        if !textSucceeded, codes.isEmpty, let textFailure {
            log.error("Text recognition failed: \(textFailure.localizedDescription, privacy: .public)")
            throw GustyError.failed("Couldn’t recognize text in this image. Please try again.")
        }
        let aspectRatio = CGFloat(source.width) / CGFloat(max(source.height, 1))
        return Result(text: ReadingOrder.compose(fragments, aspectRatio: aspectRatio), barcodes: orderedPayloads(codes))
    }

    // MARK: - Internals

    /// Images smaller than this (in either dimension) can't hold legible text.
    static let minimumSide = 4
    /// Small selections are enlarged so short words reach Vision's minimum glyph size.
    static let upscaleTarget = 96

    static let log = Log.make("text")

    struct PositionedCode: Equatable, Sendable {
        var payload: String
        var box: CGRect
    }

    /// Upscales tiny images (by an integer factor up to 4) so their text is large enough to read.
    static func prepared(_ image: CGImage) -> CGImage {
        let factor = upscaleFactor(width: image.width, height: image.height)
        guard factor > 1,
              let ctx = ImageOps.makeContext(width: image.width * factor, height: image.height * factor) else {
            return image
        }
        let rect = CGRect(x: 0, y: 0, width: image.width * factor, height: image.height * factor)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }

    static func upscaleFactor(width: Int, height: Int) -> Int {
        let shortest = min(width, height)
        guard shortest > 0, shortest < upscaleTarget else { return 1 }
        return min(4, Int((Double(upscaleTarget) / Double(shortest)).rounded(.up)))
    }

    /// Unique payloads, ordered top to bottom then left to right.
    static func orderedPayloads(_ codes: [PositionedCode]) -> [String] {
        let sorted = codes.sorted { a, b in
            abs(a.box.midY - b.box.midY) > 0.01 ? a.box.midY < b.box.midY : a.box.minX < b.box.minX
        }
        var seen = Set<String>()
        var out: [String] = []
        for code in sorted where !code.payload.isEmpty && seen.insert(code.payload).inserted {
            out.append(code.payload)
        }
        return out
    }

    private static func capture<T: Sendable>(_ body: () async throws -> T) async -> Swift.Result<T, Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    /// The first accurate request after boot loads Vision's models and can fail while they warm
    /// up (observed as a reader error after a long wait); a second attempt then succeeds.
    private static func recognizeTextRetryingOnce(in image: CGImage) async throws -> [TextFragment] {
        do {
            return try await recognizeText(in: image)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.error("Text recognition failed, retrying once: \(error.localizedDescription, privacy: .public)")
            try Task.checkCancellation()
            return try await recognizeText(in: image)
        }
    }

    /// Text observations, with boxes normalized to the tile and flipped to a top-left origin.
    private static func recognizeText(in image: CGImage) async throws -> [TextFragment] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let observations = try await request.perform(on: image)
        return observations.compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            return TextFragment(text: best.string, box: topLeftBox(observation.boundingBox.cgRect))
        }
    }

    private static func detectCodes(in image: CGImage) async throws -> [PositionedCode] {
        let request = DetectBarcodesRequest()
        let observations = try await request.perform(on: image)
        return observations.compactMap { observation in
            guard let payload = observation.payloadString?.trimmingCharacters(in: .controlCharacters),
                  !payload.isEmpty else { return nil }
            return PositionedCode(payload: payload, box: topLeftBox(observation.boundingBox.cgRect))
        }
    }

    /// Vision's normalized rects have a bottom-left origin; the rest of this module reads top-down.
    static func topLeftBox(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }
}
