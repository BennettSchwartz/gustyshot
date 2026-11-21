import AppKit
import CoreGraphics
import GustyCore

/// Pure CoreGraphics renderer shared by the editor canvas and every export.
///
/// Pipeline: base image → pixelate/blur regions (from base pixels, via Core Image) → spotlight
/// dimming → highlighter (multiply) → shapes, strokes, text and steps in creation order → crop →
/// backdrop. Thread-safe: call it from a background task.
public enum AnnotationRenderer {
    /// Renders the document to a new image at the capture's pixel scale.
    public static func render(_ document: AnnotationDocument) -> CGImage? {
        render(document, sources: nil)
    }

    /// Pixel size `render(_:)` will produce (after crop and backdrop).
    public static func outputPixelSize(of document: AnnotationDocument) -> CGSize {
        let scale = document.capture.scale
        let crop = document.effectiveCropRect
        let layout = BackdropLayout.make(contentSize: crop.size, settings: document.backdrop)
        if !document.backdrop.isEnabled {
            return CGSize(width: (crop.width * scale).rounded(), height: (crop.height * scale).rounded())
        }
        return layout.pixelAligned(scale: scale).canvas
    }

    static func render(_ document: AnnotationDocument, sources: RedactionSources?) -> CGImage? {
        let scale = document.capture.scale
        let crop = document.effectiveCropRect
        let isCropped = crop != document.imageBounds

        var image: CGImage
        if document.annotations.isEmpty, !isCropped {
            image = document.capture.image
        } else {
            // A crop is drawn straight into a crop-sized bitmap. `CGImage.cropping(to:)` would keep
            // the whole full-size buffer alive for as long as the result lives (e.g. in a pin).
            guard let annotated = renderAnnotated(document, sources: sources, area: isCropped ? crop : nil) else { return nil }
            image = annotated
        }
        if document.backdrop.isEnabled {
            guard let framed = applyBackdrop(image, scale: scale, settings: document.backdrop) else { return nil }
            image = framed
        }
        return image
    }

    /// The image with every annotation applied (no backdrop), as a standalone bitmap of `area`
    /// (image points, pixel-aligned — e.g. the effective crop) or of the whole image.
    static func renderAnnotated(_ document: AnnotationDocument, sources: RedactionSources?, area: CGRect? = nil) -> CGImage? {
        let base = document.capture.image
        let scale = document.capture.scale
        let bounds = document.imageBounds
        let region = area ?? bounds
        let width = area == nil ? base.width : Int((region.width * scale).rounded())
        let height = area == nil ? base.height : Int((region.height * scale).rounded())
        guard width > 0, height > 0, let ctx = makeContext(width: width, height: height, like: base) else { return nil }
        ctx.interpolationQuality = .high
        // Work in image points with a top-left origin, like the canvas; `region` maps to the bitmap.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -region.minX, y: -region.minY)
        drawImage(base, in: bounds, ctx: ctx)

        let annotations = document.annotations
        let redactions = annotations.filter { $0.kind.isRedaction }
        if !redactions.isEmpty {
            let src = RedactionSources.make(for: redactions, base: base, scale: scale, reusing: sources)
            drawRedactions(redactions, in: ctx, imageBounds: bounds, sources: src, scale: scale)
        }
        drawSpotlights(annotations, in: ctx, imageBounds: bounds)
        drawHighlights(annotations, in: ctx, multiply: true)
        drawMarkup(annotations, in: ctx, numbers: AnnotationGeometry.stepNumbers(annotations))
        return ctx.makeImage()
    }

    // MARK: Layers (shared with the canvas; contexts are y-down in image points)

    /// Paints each pixelate/blur region from the matching full-image source. When a source isn't
    /// ready yet (canvas only) a neutral placeholder is drawn so nothing sensitive flashes.
    ///
    /// The region's pixels are *replaced* (copy blending, opaque sources), never painted over:
    /// where a capture is translucent — a see-through terminal window, a pasted image with a
    /// transparent background — ordinary blending would let the hidden text show through.
    static func drawRedactions(_ annotations: [Annotation], in ctx: CGContext, imageBounds: CGRect, sources: RedactionSources, scale: CGFloat) {
        for a in annotations where a.kind.isRedaction {
            let region = snapToPixels(a.rect.standardized, scale: scale).intersection(imageBounds)
            guard !region.isNull, region.width > 0, region.height > 0 else { continue }
            ctx.saveGState()
            ctx.clip(to: region)
            ctx.setBlendMode(.copy)
            if let source = sources.image(for: a.kind) {
                drawImage(source, in: imageBounds, ctx: ctx)
            } else {
                ctx.setFillColor(CGColor(gray: 0.55, alpha: 1))
                ctx.fill(region)
            }
            ctx.restoreGState()
        }
    }

    /// Dims everything outside the spotlight regions (all spotlights share one dimming layer).
    static func drawSpotlights(_ annotations: [Annotation], in ctx: CGContext, imageBounds: CGRect) {
        let spots = annotations.filter { $0.kind == .spotlight }
        guard !spots.isEmpty else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(gray: 0, alpha: SpotlightStyle.dimAlpha))
        ctx.fill(imageBounds)
        ctx.setBlendMode(.clear)
        for s in spots {
            let r = s.rect.standardized
            let radius = min(SpotlightStyle.cornerRadius, min(r.width, r.height) / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Highlighter ink. Exports multiply it onto the image; the canvas draws it plainly into a
    /// layer that is itself composited with a multiply filter.
    static func drawHighlights(_ annotations: [Annotation], in ctx: CGContext, multiply: Bool, dirty: CGRect? = nil) {
        for a in annotations where a.kind == .highlighter {
            if let dirty, !AnnotationGeometry.bounds(of: a).intersects(dirty) { continue }
            ctx.saveGState()
            if multiply { ctx.setBlendMode(.multiply) }
            ctx.addPath(StrokeSmoothing.path(for: a.points))
            ctx.setLineWidth(CGFloat(a.style.lineWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(a.style.color.withAlpha(a.style.color.alpha * HighlighterStyle.opacity).cgColor)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// Arrows, lines, shapes, pen strokes, text and steps, in creation order. The text annotation
    /// `textOnlyBackground` gets only its background, since the inline editor draws its text.
    static func drawMarkup(_ annotations: [Annotation], in ctx: CGContext, numbers: [UUID: Int], dirty: CGRect? = nil,
                           textOnlyBackground: UUID? = nil) {
        for a in annotations where a.kind.renderLayer == .markup {
            if let dirty, !AnnotationGeometry.bounds(of: a).intersects(dirty) { continue }
            draw(a, in: ctx, number: numbers[a.id] ?? 1, drawText: a.id != textOnlyBackground)
        }
    }

    static func draw(_ a: Annotation, in ctx: CGContext, number: Int, drawText: Bool = true) {
        let w = CGFloat(a.style.lineWidth)
        let color = a.style.color.cgColor
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch a.kind {
        case .arrow:
            let path = ArrowGeometry.path(from: a.start, to: a.end, lineWidth: w)
            guard !path.isEmpty else { return }
            RenderShadow.apply(to: ctx, alpha: 0.28, blur: 3, offset: 1)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(color)
            ctx.setStrokeColor(color)
            ctx.addPath(path)
            ctx.fillPath()
            // A thin stroke of the same colour softens the tip and barbs.
            ctx.addPath(path)
            ctx.setLineWidth(max(w * 0.28, 1))
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.endTransparencyLayer()
        case .line:
            RenderShadow.apply(to: ctx, alpha: 0.28, blur: 3, offset: 1)
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.setLineWidth(w)
            ctx.setLineCap(.round)
            ctx.setStrokeColor(color)
            ctx.strokePath()
        case .rectangle, .ellipse:
            let r = a.rect.standardized
            guard r.width > 0 || r.height > 0 else { return }
            let path: CGPath
            if a.kind == .rectangle {
                let radius = min(max(w * 0.75, 2), min(r.width, r.height) / 2)
                path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
            } else {
                path = CGPath(ellipseIn: r, transform: nil)
            }
            RenderShadow.apply(to: ctx, alpha: 0.28, blur: 3, offset: 1)
            ctx.addPath(path)
            if a.style.filled {
                ctx.setFillColor(color)
                ctx.fillPath()
            } else {
                ctx.setLineWidth(w)
                ctx.setLineJoin(.round)
                ctx.setStrokeColor(color)
                ctx.strokePath()
            }
        case .pen:
            RenderShadow.apply(to: ctx, alpha: 0.25, blur: 2.5, offset: 1)
            ctx.addPath(StrokeSmoothing.path(for: a.points))
            ctx.setLineWidth(w)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(color)
            ctx.strokePath()
        case .text:
            TextLayout.draw(a, in: ctx, drawText: drawText)
        case .step:
            drawStep(a, number: number, in: ctx)
        case .highlighter, .pixelate, .blur, .spotlight:
            break   // drawn by their own layers
        }
    }

    static func drawStep(_ a: Annotation, number: Int, in ctx: CGContext) {
        let d = StepBadge.diameter(fontSize: a.style.fontSize)
        let c = a.rect.origin
        let circle = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        let fill = a.style.color.withAlpha(1)
        let ink = fill.contrasting
        ctx.saveGState()
        RenderShadow.apply(to: ctx, alpha: 0.3, blur: 3, offset: 1)
        ctx.setFillColor(fill.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()
        // A crisp ring in the text colour separates the badge from busy backgrounds.
        let ring = max(1.5, d * 0.07)
        ctx.setStrokeColor(ink.withAlpha(0.9).cgColor)
        ctx.setLineWidth(ring)
        ctx.strokeEllipse(in: circle.insetBy(dx: ring / 2, dy: ring / 2))

        let label = String(number)
        let factor: CGFloat = label.count == 1 ? 0.52 : (label.count == 2 ? 0.44 : 0.36)
        let string = NSAttributedString(string: label, attributes: [
            .font: TextLayout.badgeFont(size: d * factor),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.cgColor,
        ])
        TextLayout.drawCentered(string, at: c, ctx: ctx)
    }

    // MARK: Backdrop

    /// Centres `image` (pixels at `scale`) on the backdrop described by `settings`.
    static func applyBackdrop(_ image: CGImage, scale: CGFloat, settings: BackdropSettings) -> CGImage? {
        let k = max(scale, 1)
        let contentSize = CGSize(width: CGFloat(image.width) / k, height: CGFloat(image.height) / k)
        let layout = BackdropLayout.make(contentSize: contentSize, settings: settings)
        let px = layout.pixelAligned(scale: k)
        guard let ctx = makeContext(width: Int(px.canvas.width), height: Int(px.canvas.height), like: image) else { return nil }
        ctx.interpolationQuality = .high
        // Pixel units, y-down.
        ctx.translateBy(x: 0, y: px.canvas.height)
        ctx.scaleBy(x: 1, y: -1)
        let canvas = CGRect(origin: .zero, size: px.canvas)
        let content = CGRect(origin: px.content.origin, size: CGSize(width: image.width, height: image.height))
        let radius = layout.cornerRadius * k
        drawBackdropBackground(settings, canvas: canvas, content: content, cornerRadius: radius, unitsPerPoint: k, in: ctx)
        ctx.saveGState()
        if radius > 0 {
            ctx.addPath(CGPath(roundedRect: content, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
        }
        drawImage(image, in: content, ctx: ctx)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// Background fill plus the screenshot's drop shadow (cast only outside the screenshot, so
    /// transparent parts of a window capture show the backdrop, not a grey smudge).
    static func drawBackdropBackground(_ settings: BackdropSettings, canvas: CGRect, content: CGRect, cornerRadius: CGFloat,
                                       unitsPerPoint u: CGFloat, in ctx: CGContext) {
        switch settings.fill {
        case .none:
            break
        case .solid(let color):
            ctx.setFillColor(color.cgColor)
            ctx.fill(canvas)
        case .gradient(let preset):
            drawGradient(preset, in: canvas, ctx: ctx)
        }
        guard settings.shadow, content.width > 0, content.height > 0 else { return }
        let shadow = BackdropLayout.shadow(for: settings)
        let card = CGPath(roundedRect: content, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        RenderShadow.apply(to: ctx, alpha: shadow.alpha, blur: shadow.blur * u, offset: shadow.offset * u)
        ctx.addPath(card)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setBlendMode(.clear)
        ctx.addPath(card)
        ctx.fillPath()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    static func drawGradient(_ preset: BackdropGradient, in rect: CGRect, ctx: CGContext) {
        let colors = preset.colors.map(\.cgColor) as CFArray
        let n = preset.colors.count
        let locations: [CGFloat] = (0..<n).map { n > 1 ? CGFloat($0) / CGFloat(n - 1) : 0 }
        guard let gradient = CGGradient(colorsSpace: ImageOps.sRGB, colors: colors, locations: locations) else { return }
        let ends = preset.endpoints(in: rect)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(gradient, start: ends.start, end: ends.end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // A soft bloom of light from the top-leading corner gives the flat gradient some depth.
        let bloomColors = [CGColor(gray: 1, alpha: preset.bloom), CGColor(gray: 1, alpha: 0)] as CFArray
        if let bloom = CGGradient(colorsSpace: ImageOps.sRGB, colors: bloomColors, locations: [0, 1]) {
            let center = CGPoint(x: rect.minX + rect.width * 0.2, y: rect.minY + rect.height * 0.08)
            ctx.drawRadialGradient(bloom, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: max(rect.width, rect.height) * 0.8, options: [])
        }
        ctx.restoreGState()
    }

    // MARK: Helpers

    /// Draws a `CGImage` upright into `rect` of a y-down context.
    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    static func snapToPixels(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let k = max(scale, 1)
        let px = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k).integral
        return CGRect(x: px.minX / k, y: px.minY / k, width: px.width / k, height: px.height / k)
    }

    /// The colour space renders use: the capture's own RGB space (keeps Display P3 captures wide),
    /// falling back to sRGB.
    static func workingColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb, space.supportsOutput { return space }
        return ImageOps.sRGB
    }

    static func makeContext(width: Int, height: Int, like image: CGImage) -> CGContext? {
        ImageOps.makeContext(width: width, height: height, colorSpace: workingColorSpace(for: image))
            ?? ImageOps.makeContext(width: width, height: height)
    }
}

enum HighlighterStyle {
    /// Multiplier on the chosen colour's alpha so highlighter ink stays see-through.
    static let opacity: Double = 0.7
}
