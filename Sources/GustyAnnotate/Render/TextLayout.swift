import AppKit
import CoreText

/// Text measurement and drawing with CoreText, so text renders identically on screen, in exports
/// and off the main thread. Contexts passed in are y-down (top-left origin).
enum TextLayout {
    static func font(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: max(size, 1), weight: .semibold)
    }

    /// Inner padding of the text box (also the inline editor's text container inset).
    static func padding(fontSize: CGFloat) -> CGSize {
        CGSize(width: (fontSize * 0.45).rounded(.up), height: (fontSize * 0.22).rounded(.up))
    }

    static func cornerRadius(fontSize: CGFloat, boxHeight: CGFloat) -> CGFloat {
        min(fontSize * 0.42, boxHeight / 2)
    }

    static func attributed(_ text: String, fontSize: CGFloat, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: font(size: fontSize),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
    }

    /// Size of the laid-out text alone (no padding). Empty text measures as one empty line.
    static func textSize(text: String, fontSize: CGFloat) -> CGSize {
        let f = font(size: fontSize)
        let lineHeight = ceil(f.ascender - f.descender + f.leading)
        guard !text.isEmpty else { return CGSize(width: 0, height: lineHeight) }
        // A trailing newline starts an empty last line that CoreText would not count.
        let measured = text.hasSuffix("\n") ? text + " " : text
        let setter = CTFramesetterCreateWithAttributedString(attributed(measured, fontSize: fontSize, color: CGColor(gray: 0, alpha: 1)))
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(location: 0, length: 0), nil,
            CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), nil
        )
        return CGSize(width: ceil(size.width), height: max(ceil(size.height), lineHeight))
    }

    /// Size of the whole text box, padding included.
    static func boxSize(text: String, fontSize: CGFloat) -> CGSize {
        let t = textSize(text: text, fontSize: fontSize)
        let pad = padding(fontSize: fontSize)
        return CGSize(width: max(t.width, fontSize * 0.5) + pad.width * 2, height: t.height + pad.height * 2)
    }

    /// Draws a text annotation: optional rounded background in the style colour with contrasting
    /// text, otherwise text in the style colour with a faint shadow for legibility.
    static func draw(_ a: Annotation, in ctx: CGContext, drawText: Bool = true) {
        let fontSize = CGFloat(a.style.fontSize)
        let box = CGRect(origin: a.rect.origin, size: boxSize(text: a.text, fontSize: fontSize))
        let pad = padding(fontSize: fontSize)
        let textColor: RGBAColor
        if a.style.filled {
            ctx.saveGState()
            RenderShadow.apply(to: ctx, alpha: 0.22, blur: 3, offset: 1)
            let radius = cornerRadius(fontSize: fontSize, boxHeight: box.height)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(a.style.color.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            textColor = a.style.color.withAlpha(1).contrasting
        } else {
            textColor = a.style.color
        }
        guard drawText, !a.text.isEmpty else { return }
        ctx.saveGState()
        if !a.style.filled {
            RenderShadow.apply(to: ctx, alpha: 0.25, blur: 2.5, offset: 1)
        }
        let textRect = CGRect(x: box.minX + pad.width, y: box.minY + pad.height,
                              width: box.width - pad.width * 2, height: box.height - pad.height * 2)
        drawString(attributed(a.text, fontSize: fontSize, color: textColor.cgColor), topLeft: textRect.origin, width: textRect.width, ctx: ctx)
        ctx.restoreGState()
    }

    /// Lays out `string` from `topLeft` downwards in a y-down context.
    static func drawString(_ string: NSAttributedString, topLeft: CGPoint, width: CGFloat, ctx: CGContext) {
        let setter = CTFramesetterCreateWithAttributedString(string)
        // A generous frame: CoreText fills from the top, so extra height only adds room at the bottom.
        let frameSize = CGSize(width: width + 4, height: 100_000)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: topLeft.x, y: topLeft.y + frameSize.height)
        ctx.scaleBy(x: 1, y: -1)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(origin: .zero, size: frameSize), transform: nil), nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    /// Draws a single line optically centred on `center` (by glyph bounds) in a y-down context.
    static func drawCentered(_ string: NSAttributedString, at center: CGPoint, ctx: CGContext) {
        let line = CTLineCreateWithAttributedString(string)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    static func badgeFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: max(size, 1), weight: .bold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: max(size, 1)) ?? base
    }
}

/// Soft drop shadows expressed in user-space points, converted to the context's device space so
/// they look the same on screen (at any zoom) and in exports (at any scale).
enum RenderShadow {
    static func apply(to ctx: CGContext, alpha: CGFloat, blur: CGFloat, offset: CGFloat) {
        let t = ctx.userSpaceToDeviceSpaceTransform
        let k = max(hypot(t.a, t.b), 0.0001)
        // "Down" in user space (y-down), expressed in device space.
        let down = CGPoint(x: 0, y: offset).applying(CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: 0, ty: 0))
        ctx.setShadow(offset: CGSize(width: down.x, height: down.y), blur: blur * k,
                      color: CGColor(gray: 0, alpha: alpha))
    }
}
