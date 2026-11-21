import AVFoundation
import CoreGraphics
import Foundation
import GustyCore
import ImageIO
import UniformTypeIdentifiers

/// Turns a recording into a looping animated GIF.
///
/// Frames are decoded with `AVAssetImageGenerator` at exact times and streamed into an ImageIO
/// GIF destination one by one, so memory stays flat even for long clips. Runs off the main thread.
public enum GIFExporter {
    /// Long videos sample fewer frames per second so a GIF never has more than this many frames.
    public static let maximumFrameCount = 600
    /// GIF delays are stored in hundredths of a second and browsers slow down anything faster
    /// than 2/100 s, so 50 fps is the practical ceiling.
    static let maximumFPS = 50
    /// Smallest output width accepted, to keep the GIF legible.
    static let minimumPixelWidth = 16

    /// Writes `<video name>.gif` next to the video (or into the temporary folder when that folder
    /// isn't writable) and returns its URL.
    ///
    /// - Parameters:
    ///   - fps: Target frames per second (1…50); lowered for long videos to stay under
    ///     `maximumFrameCount` frames.
    ///   - maxPixelWidth: Frames wider than this are scaled down (aspect ratio kept).
    @concurrent
    public static func export(videoURL: URL, fps: Int = 15, maxPixelWidth: Int = 960) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let duration: Double
        let track: AVAssetTrack
        let naturalSize: CGSize
        let transform: CGAffineTransform
        do {
            duration = try await asset.load(.duration).seconds
            guard let first = try await asset.loadTracks(withMediaType: .video).first else {
                throw GustyError.failed("This file has no video to turn into a GIF.")
            }
            track = first
            (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        } catch let error as GustyError {
            throw error
        } catch {
            throw GustyError.failed("The video couldn’t be opened to make a GIF.")
        }
        guard duration.isFinite, duration > 0 else {
            throw GustyError.failed("The video is empty, so there’s nothing to turn into a GIF.")
        }

        let sourceSize = orientedSize(naturalSize, transform: transform)
        let targetSize = scaledSize(sourceSize, maxPixelWidth: maxPixelWidth)
        let plan = framePlan(duration: duration, requestedFPS: fps)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if targetSize.width < sourceSize.width {
            // A bounding box: the generator fits frames inside it, keeping the aspect ratio.
            generator.maximumSize = CGSize(width: targetSize.width, height: targetSize.height.rounded(.up) + 1)
        }

        let outputURL = try reserveOutputURL(forVideo: videoURL)
        defer { generator.cancelAllCGImageGeneration() }
        do {
            try await writeGIF(
                to: outputURL,
                generator: generator,
                plan: plan,
                duration: duration,
                maxPixelWidth: Int(targetSize.width)
            )
            return outputURL
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            if error is CancellationError || error is GustyError { throw error }
            throw GustyError.failed("The GIF couldn’t be created.")
        }
    }

    // MARK: Frame plan (pure)

    struct FramePlan: Equatable {
        /// Effective frames per second after capping.
        var fps: Double
        /// Sample times in seconds, ascending, all within the video.
        var times: [Double]
    }

    /// Which instants to sample: every 1/fps seconds from 0, with fps clamped to 1…50 and lowered
    /// so that the GIF has at most `maxFrames` frames.
    static func framePlan(duration: Double, requestedFPS: Int, maxFrames: Int = maximumFrameCount) -> FramePlan {
        let capFrames = max(maxFrames, 1)
        var fps = Double(min(max(requestedFPS, 1), maximumFPS))
        guard duration.isFinite, duration > 0 else { return FramePlan(fps: fps, times: [0]) }
        if duration * fps > Double(capFrames) {
            fps = Double(capFrames) / duration
        }
        // A tiny epsilon keeps 1.0 s × 10 fps at exactly 10 frames despite floating-point error.
        let count = min(max(Int((duration * fps + 1e-9).rounded(.down)), 1), capFrames)
        let times = (0..<count).map { Double($0) / fps }
        return FramePlan(fps: fps, times: times)
    }

    /// Delay for a frame shown from `start` until `end` (seconds). Computed from the rounded
    /// timeline so per-frame rounding to 1/100 s never accumulates drift (15 fps alternates
    /// 0.07 / 0.06 / 0.07 s). Never shorter than 0.02 s, which every viewer honours.
    static func gifDelay(from start: Double, to end: Double) -> Double {
        let centis = (end * 100).rounded() - (start * 100).rounded()
        return max(centis, 2) / 100
    }

    /// Display size of a track after its preferred transform (rotation swaps width and height).
    static func orientedSize(_ natural: CGSize, transform: CGAffineTransform) -> CGSize {
        let r = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(r.width).rounded(), height: abs(r.height).rounded())
    }

    /// Output size: `source` scaled down (never up) so its width is at most `maxPixelWidth`.
    static func scaledSize(_ source: CGSize, maxPixelWidth: Int) -> CGSize {
        let limit = CGFloat(max(maxPixelWidth, minimumPixelWidth))
        guard source.width > 0, source.height > 0 else { return CGSize(width: limit, height: limit) }
        guard source.width > limit else { return source }
        let k = limit / source.width
        return CGSize(width: limit, height: max((source.height * k).rounded(), 1))
    }

    // MARK: Output location

    /// Same folder and base name as the video, made unique; falls back to the temporary folder
    /// when the video's folder can't be written. The file is created empty to reserve the name.
    static func reserveOutputURL(forVideo videoURL: URL, fileManager: FileManager = .default) throws -> URL {
        let baseName = FileNamer.sanitize(videoURL.deletingPathExtension().lastPathComponent)
        var folders: [URL] = []
        let videoFolder = videoURL.deletingLastPathComponent()
        if fileManager.isWritableFile(atPath: videoFolder.path) { folders.append(videoFolder) }
        folders.append(CaptureExporter.temporaryDirectory())

        for folder in folders {
            let candidate = FileNamer.uniqueURL(in: folder, baseName: baseName, fileExtension: "gif", fileManager: fileManager)
            if fileManager.createFile(atPath: candidate.path, contents: nil) {
                return candidate
            }
        }
        throw GustyError.failed("There’s no folder GustyShot can save the GIF to.")
    }

    // MARK: Encoding

    private static func writeGIF(
        to url: URL,
        generator: AVAssetImageGenerator,
        plan: FramePlan,
        duration: Double,
        maxPixelWidth: Int
    ) async throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, plan.times.count, nil) else {
            throw GustyError.encodingFailed
        }
        // Per-frame colour tables: ImageIO then encodes each frame as it's added instead of holding
        // every decoded frame until it can build one global palette (gigabytes for long clips).
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
                kCGImagePropertyGIFHasGlobalColorMap: false,
            ] as [CFString: Any],
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        func add(_ image: CGImage, delay: Double) {
            let frameProperties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay,
                ] as [CFString: Any],
            ]
            CGImageDestinationAddImage(destination, image, frameProperties as CFDictionary)
        }

        // A frame's delay is only known once the next frame's time is, so hold one back.
        var pending: (image: CGImage, time: Double)?
        let times = plan.times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            guard case let .success(requested, image, _) = result else { continue }   // skip undecodable frames
            let time = requested.seconds
            if let previous = pending {
                guard time > previous.time else { continue }
                add(previous.image, delay: gifDelay(from: previous.time, to: time))
            }
            pending = (fitted(image, maxPixelWidth: maxPixelWidth), time)
        }
        try Task.checkCancellation()
        guard let last = pending else {
            throw GustyError.failed("No frames could be read from the video.")
        }
        add(last.image, delay: gifDelay(from: last.time, to: max(duration, last.time + 1 / plan.fps)))
        guard CGImageDestinationFinalize(destination) else { throw GustyError.encodingFailed }
    }

    /// Belt and braces: guarantees the width limit even if the generator returned a larger frame.
    private static func fitted(_ image: CGImage, maxPixelWidth: Int) -> CGImage {
        guard image.width > maxPixelWidth, maxPixelWidth > 0 else { return image }
        let k = CGFloat(maxPixelWidth) / CGFloat(image.width)
        let h = max(Int((CGFloat(image.height) * k).rounded()), 1)
        return ImageOps.resized(image, toPixelWidth: maxPixelWidth, height: h) ?? image
    }
}
