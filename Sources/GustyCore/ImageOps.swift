import CoreGraphics
import Foundation

/// Small, dependency-free CoreGraphics helpers shared by several modules.
public enum ImageOps {
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// An 8-bit premultiplied RGBA bitmap context in sRGB.
    public static func makeContext(width: Int, height: Int, colorSpace: CGColorSpace? = nil) -> CGContext? {
        CGContext(
            data: nil,
            width: max(width, 1),
            height: max(height, 1),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace ?? sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// Crops `image` to `rect` given in *pixel* coordinates with a top-left origin.
    public static func crop(_ image: CGImage, toPixelRect rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let r = rect.integral.intersection(bounds)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        return image.cropping(to: r)
    }

    /// Resamples by a factor (e.g. 0.5 halves each dimension) with high-quality interpolation.
    public static func resized(_ image: CGImage, by factor: CGFloat) -> CGImage? {
        let w = max(Int((CGFloat(image.width) * factor).rounded()), 1)
        let h = max(Int((CGFloat(image.height) * factor).rounded()), 1)
        return resized(image, toPixelWidth: w, height: h)
    }

    public static func resized(_ image: CGImage, toPixelWidth w: Int, height h: Int) -> CGImage? {
        guard let ctx = makeContext(width: w, height: h, colorSpace: image.colorSpace) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// A thumbnail whose longest side is at most `maxPixel` pixels (never upscales).
    public static func thumbnail(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxPixel else { return image }
        return resized(image, by: CGFloat(maxPixel) / CGFloat(longest))
    }

    /// Composites the image over an opaque background (white by default) — for formats without alpha.
    public static func flattened(_ image: CGImage, background: CGColor = CGColor(gray: 1, alpha: 1)) -> CGImage? {
        guard let ctx = makeContext(width: image.width, height: image.height, colorSpace: image.colorSpace) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(background)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    /// Redraws any image into a known RGBA8 sRGB layout. Handy before reading raw bytes.
    public static func normalizedRGBA(_ image: CGImage) -> CGImage? {
        guard let ctx = makeContext(width: image.width, height: image.height) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// Returns a tightly packed RGBA8 byte buffer (top row first) for pixel analysis.
    public static func rgbaBytes(_ image: CGImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (bytes, w, h) : nil
    }

    /// Builds an image from a tightly packed RGBA8 buffer (top row first).
    public static func image(fromRGBA bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard bytes.count == width * height * 4,
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
