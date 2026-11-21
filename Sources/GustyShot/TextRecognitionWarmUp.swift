import CoreGraphics
import CoreText
import Foundation
import GustyCore
import GustyText

/// The first text recognition by a newly installed (or rebuilt) copy of GustyShot takes ~40 s while
/// Vision prepares its models; later ones, even after relaunching, take a fraction of a second.
/// Recognizing a tiny synthetic image in the background shortly after launch moves that one-time
/// cost away from the user's first "Capture Text" (and costs ~0.2 s once the models are ready).
enum TextRecognitionWarmUp {
    static func schedule(after delay: Duration = .seconds(8)) {
        Task.detached(priority: .background) {
            try? await Task.sleep(for: delay)
            guard let image = SampleImages.text(["GustyShot"], width: 360, height: 120) else { return }
            _ = try? await TextRecognizer.recognize(in: image)
        }
    }
}

/// Synthetic images for the warm-up and the self-test (never user content).
enum SampleImages {
    /// Black system-font text on white, one line per entry, top to bottom.
    static func text(_ lines: [String], width: Int, height: Int, fontSize: CGFloat = 44) -> CGImage? {
        guard let ctx = ImageOps.makeContext(width: width, height: height) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        let lineHeight = fontSize * 1.8
        for (index, line) in lines.enumerated() {
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
            ctx.textPosition = CGPoint(x: fontSize, y: CGFloat(height) - lineHeight - CGFloat(index) * lineHeight + fontSize * 0.6)
            CTLineDraw(ctLine, ctx)
        }
        return ctx.makeImage()
    }
}
