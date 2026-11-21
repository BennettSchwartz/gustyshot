import CoreGraphics
import Foundation
import GustyCore

/// Tightly packed 8-bit premultiplied RGBA pixels, top row first.
///
/// Frames are decoded in their *own* RGB colour space when possible, so stitched output keeps the
/// display's colours exactly (no round trip through sRGB). Everything else falls back to sRGB via
/// `ImageOps.rgbaBytes`.
struct PixelBuffer {
    var bytes: [UInt8]
    let width: Int
    let height: Int
    let colorSpace: CGColorSpace

    init(bytes: [UInt8], width: Int, height: Int, colorSpace: CGColorSpace = ImageOps.sRGB) {
        precondition(bytes.count == width * height * 4, "PixelBuffer size mismatch")
        self.bytes = bytes
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
    }

    init?(image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        // CGContext rejects colour spaces it can't render 8-bit RGBA into; those use sRGB.
        if let space = image.colorSpace, space.model == .rgb, let native = PixelBuffer.draw(image, in: space) {
            self = native
            return
        }
        guard let fallback = ImageOps.rgbaBytes(image) else { return nil }
        self.init(bytes: fallback.bytes, width: fallback.width, height: fallback.height)
    }

    private static func draw(_ image: CGImage, in space: CGColorSpace) -> PixelBuffer? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? PixelBuffer(bytes: bytes, width: w, height: h, colorSpace: space) : nil
    }

    func makeImage() -> CGImage? {
        PixelBuffer.makeImage(bytes: bytes, width: width, height: height, colorSpace: colorSpace)
    }

    static func makeImage(bytes: [UInt8], width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard width > 0, height > 0, bytes.count == width * height * 4,
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
