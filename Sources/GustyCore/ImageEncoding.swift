import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// File formats GustyShot can write still images in.
public enum ImageFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case png
    case jpeg
    case heic

    public var id: String { rawValue }

    public var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        }
    }

    public var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        }
    }

    /// Whether the format can store transparency.
    public var supportsAlpha: Bool { self != .jpeg }
}

/// Encodes `CGImage`s with ImageIO. Sets DPI metadata so Retina captures open at their point size.
public enum ImageEncoder {
    public static func encode(_ image: CGImage, format: ImageFormat, quality: Double = 0.9, scale: CGFloat = 1) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else {
            throw GustyError.encodingFailed
        }
        var source = image
        if !format.supportsAlpha, image.hasAlpha, let flattened = ImageOps.flattened(image) {
            source = flattened
        }
        let dpi = 72.0 * Double(max(scale, 1))
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        if format != .png {
            props[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0.1), 1.0)
        }
        CGImageDestinationAddImage(dest, source, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw GustyError.encodingFailed }
        return data as Data
    }

    public static func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double = 0.9, scale: CGFloat = 1) throws {
        let data = try encode(image, format: format, quality: quality, scale: scale)
        try data.write(to: url, options: .atomic)
    }

    /// Decodes an image file into a `CGImage` plus its pixels-per-point scale (from DPI metadata).
    public static func load(_ url: URL) -> (image: CGImage, scale: CGFloat)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var scale: CGFloat = 1
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let dpi = props[kCGImagePropertyDPIWidth] as? Double, dpi > 72 {
            scale = CGFloat((dpi / 72).rounded())
        }
        return (image, max(scale, 1))
    }
}

public extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }
}
