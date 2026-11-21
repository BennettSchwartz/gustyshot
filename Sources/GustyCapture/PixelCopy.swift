import CoreGraphics
import GustyCore

/// Cropping that doesn't keep the source alive.
///
/// `CGImage.cropping(to:)` returns an image that still references the full source buffer, so an area
/// capture cropped from a frozen 5K snapshot would quietly hold ~60 MB for as long as Quick Access or
/// the editor keeps it. These helpers copy just the cropped pixels into a new bitmap. They are pure and
/// thread-safe; call them off the main thread for large crops.
enum PixelCopy {
    /// Crops `image` to `rect` (pixels, top-left origin) into a compact, standalone image.
    /// - Parameter opaque: drop the alpha channel (screen pixels are always opaque).
    static func crop(_ image: CGImage, toPixelRect rect: CGRect, opaque: Bool) -> CGImage? {
        guard let cropped = ImageOps.crop(image, toPixelRect: rect) else { return nil }
        return compactCopy(cropped, opaque: opaque) ?? cropped
    }

    /// Redraws `image` into a tightly sized 8-bit RGB(A) bitmap in its own colour space (sRGB when that
    /// isn't an RGB space).
    static func compactCopy(_ image: CGImage, opaque: Bool) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var space = ImageOps.sRGB
        if let own = image.colorSpace, own.model == .rgb { space = own }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: alpha.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
