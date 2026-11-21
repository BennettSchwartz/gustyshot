import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

/// Full-image pixelated / blurred copies of the *base* capture. Redaction regions are drawn by
/// clipping to the region and copying from these, so the hidden pixels are recomputed from the
/// original and baked into the output — nothing underneath survives in the exported file. The
/// copies are opaque (see-through parts are flattened onto white first), so neither the original
/// pixels nor their transparency can show through a redaction.
struct RedactionSources: @unchecked Sendable {
    /// Pixelation block edge, in points (at least 12pt so text is unreadable).
    static let blockPoints: CGFloat = 14
    /// Gaussian blur radius (sigma), in points.
    static let blurSigmaPoints: CGFloat = 12

    var pixelated: CGImage?
    var blurred: CGImage?

    func image(for kind: AnnotationKind) -> CGImage? {
        switch kind {
        case .pixelate: pixelated
        case .blur: blurred
        default: nil
        }
    }

    /// Fills in whatever `annotations` need that `existing` doesn't have yet. Safe off the main thread.
    static func make(for annotations: [Annotation], base: CGImage, scale: CGFloat, reusing existing: RedactionSources? = nil) -> RedactionSources {
        var result = existing ?? RedactionSources()
        if result.pixelated == nil, annotations.contains(where: { $0.kind == .pixelate }) {
            result.pixelated = pixelate(base, scale: scale)
        }
        if result.blurred == nil, annotations.contains(where: { $0.kind == .blur }) {
            result.blurred = blur(base, scale: scale)
        }
        return result
    }

    static func pixelate(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        let filter = CIFilter.pixellate()
        filter.inputImage = input.clampedToExtent()
        filter.scale = Float(max(blockPoints * max(scale, 1), 2))
        // Anchor the block grid at the image's top-left corner (Core Image is y-up).
        filter.center = CGPoint(x: extent.minX, y: extent.maxY)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return render(output, extent: extent, like: image)
    }

    static func blur(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        // Clamp first so the edges don't fade to transparent.
        let output = input.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(blurSigmaPoints * max(scale, 1)))
            .cropped(to: extent)
        return render(output, extent: extent, like: image)
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    private static func render(_ image: CIImage, extent: CGRect, like original: CGImage) -> CGImage? {
        let space = AnnotationRenderer.workingColorSpace(for: original)
        let opaque = image.composited(over: CIImage(color: .white).cropped(to: extent))
        return context.createCGImage(opaque, from: extent, format: .RGBA8, colorSpace: space)
    }
}
