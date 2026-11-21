import AppKit
import CoreGraphics

/// How a capture was produced. Used for file names (the `{kind}` token), history labels and icons.
public enum CaptureKind: String, Codable, Sendable, CaseIterable {
    case area
    case window
    case fullscreen
    case previousArea
    case scrolling
    case timer
    case text
    case recording
    case edited
    case pasted

    public var displayName: String {
        switch self {
        case .area: "Area"
        case .window: "Window"
        case .fullscreen: "Full Screen"
        case .previousArea: "Previous Area"
        case .scrolling: "Scrolling"
        case .timer: "Timer"
        case .text: "Text"
        case .recording: "Recording"
        case .edited: "Edited"
        case .pasted: "Pasted"
        }
    }

    public var symbolName: String {
        switch self {
        case .area, .previousArea: "rectangle.dashed"
        case .window: "macwindow"
        case .fullscreen: "display"
        case .scrolling: "arrow.up.and.down.text.horizontal"
        case .timer: "timer"
        case .text: "text.viewfinder"
        case .recording: "record.circle"
        case .edited: "pencil.and.outline"
        case .pasted: "doc.on.clipboard"
        }
    }
}

/// A finished still capture: pixels plus the context needed to display and save them correctly.
///
/// `image` is always in *pixels*; `scale` is pixels-per-point (2 on Retina). Show the image at
/// `pointSize` so it appears at its real on-screen size.
public struct Capture: Identifiable, @unchecked Sendable {
    public let id: UUID
    public var image: CGImage
    public var scale: CGFloat
    public var kind: CaptureKind
    public var date: Date
    /// The rect the pixels came from, in global AppKit coordinates (points, origin at the
    /// bottom-left of the primary display), when known.
    public var sourceRect: CGRect?
    /// For window captures: the owning application's name (used by the `{app}` file-name token).
    public var appName: String?

    public init(
        image: CGImage,
        scale: CGFloat,
        kind: CaptureKind,
        date: Date = Date(),
        sourceRect: CGRect? = nil,
        appName: String? = nil,
        id: UUID = UUID()
    ) {
        self.id = id
        self.image = image
        self.scale = max(scale, 1)
        self.kind = kind
        self.date = date
        self.sourceRect = sourceRect
        self.appName = appName
    }

    public var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    public var pointSize: CGSize {
        CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    }

    /// An `NSImage` sized in points, so it renders at the correct physical size.
    public func makeNSImage() -> NSImage {
        NSImage(cgImage: image, size: pointSize)
    }

    /// A copy with new pixels (e.g. after annotation), keeping scale and metadata, with a fresh id.
    /// `sourceRect` survives only when the new image is the same size: after a crop or a backdrop
    /// the pixels no longer line up with the rect they came from on screen.
    public func replacingImage(_ newImage: CGImage, kind newKind: CaptureKind? = nil) -> Capture {
        let sameSize = newImage.width == image.width && newImage.height == image.height
        return Capture(image: newImage, scale: scale, kind: newKind ?? kind, date: date,
                       sourceRect: sameSize ? sourceRect : nil, appName: appName)
    }

    /// Applies output preferences that affect pixels (currently: "Save Retina captures at 1x").
    public func applyingOutputPreferences() -> Capture {
        guard Prefs.downscaleRetina, scale > 1, let small = ImageOps.resized(image, by: 1 / scale) else { return self }
        var copy = self
        copy.image = small
        copy.scale = 1
        return copy
    }
}

/// A finished screen recording on disk.
public struct RecordingResult: Identifiable, @unchecked Sendable {
    public let id: UUID
    public var url: URL
    public var duration: TimeInterval
    public var pixelSize: CGSize
    public var date: Date
    /// A representative frame (first frame) for thumbnails, if available.
    public var thumbnail: CGImage?

    public init(url: URL, duration: TimeInterval, pixelSize: CGSize, date: Date = Date(), thumbnail: CGImage? = nil, id: UUID = UUID()) {
        self.id = id
        self.url = url
        self.duration = duration
        self.pixelSize = pixelSize
        self.date = date
        self.thumbnail = thumbnail
    }
}

public enum GustyError: LocalizedError {
    case permissionDenied
    case noDisplay
    case windowNotFound
    case encodingFailed
    case cancelled
    case unavailable(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "GustyShot needs Screen Recording permission. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording."
        case .noDisplay: "No display is available to capture."
        case .windowNotFound: "That window is no longer available."
        case .encodingFailed: "The image couldn’t be prepared. Try again."
        case .cancelled: "Cancelled."
        case .unavailable(let what): "\(what) isn’t available."
        case .failed(let why): why
        }
    }
}
