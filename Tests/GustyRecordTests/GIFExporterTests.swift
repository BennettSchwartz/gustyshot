import AVFoundation
import CoreVideo
import Foundation
import GustyCore
import ImageIO
import Testing
import VideoToolbox
@testable import GustyRecord

/// Writes tiny H.264 or HEVC movies from generated pixel buffers, so GIF export can be tested end
/// to end without recording the screen.
enum SyntheticVideo {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GustyRecordTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// True when this Mac has an HEVC encoder (hardware or software).
    static let canEncodeHEVC: Bool = {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr, let encoders = list as? [[String: Any]] else { return false }
        let key = kVTVideoEncoderList_CodecType as String
        return encoders.contains { ($0[key] as? NSNumber)?.uint32Value == kCMVideoCodecType_HEVC }
    }()

    /// A `frames`-frame clip at `fps`: a white square sliding across a colour that changes per frame.
    static func make(
        in folder: URL,
        name: String = "Clip",
        width: Int = 64,
        height: Int = 48,
        fps: Int32 = 10,
        frames: Int = 10,
        codec: AVVideoCodecType = .h264
    ) async throws -> URL {
        let url = folder.appendingPathComponent(name).appendingPathExtension("mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw Failure(description: "writer can't add input") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure(description: "startWriting failed: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)

        for index in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            let buffer = try pixelBuffer(width: width, height: height, frame: index, of: frames)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps)) else {
                throw Failure(description: "append failed: \(String(describing: writer.error))")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: fps))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw Failure(description: "finishWriting failed: \(String(describing: writer.error))")
        }
        return url
    }

    private static func pixelBuffer(width: Int, height: Int, frame: Int, of total: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw Failure(description: "CVPixelBufferCreate \(status)") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure(description: "no base address") }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let progress = Double(frame) / Double(max(total - 1, 1))
        let squareX = Int(progress * Double(width - 16))
        for y in 0..<height {
            for x in 0..<width {
                let p = pixels + y * rowBytes + x * 4
                let inSquare = x >= squareX && x < squareX + 16 && y >= 16 && y < 32
                p[0] = inSquare ? 255 : UInt8(40 + 150 * progress)    // B
                p[1] = inSquare ? 255 : 60                            // G
                p[2] = inSquare ? 255 : UInt8(200 - 150 * progress)   // R
                p[3] = 255                                            // A
            }
        }
        return buffer
    }
}

private func gifInfo(_ url: URL) throws -> (count: Int, width: Int, height: Int, loopCount: Int?, delays: [Double]) {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let count = CGImageSourceGetCount(source)
    let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let fileProps = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
    let gif = fileProps?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    var delays: [Double] = []
    for i in 0..<count {
        let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
        let frameGIF = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        delays.append((frameGIF?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? 0)
    }
    return (count, first.width, first.height, gif?[kCGImagePropertyGIFLoopCount] as? Int, delays)
}

@Suite("GIF export")
struct GIFExportTests {
    @Test func exportsAnimatedGIFNextToVideo() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await SyntheticVideo.make(in: folder)

        let gif = try await GIFExporter.export(videoURL: video, fps: 10, maxPixelWidth: 32)

        #expect(FileManager.default.fileExists(atPath: gif.path))
        #expect(gif.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(gif.lastPathComponent == "Clip.gif")
        let info = try gifInfo(gif)
        #expect(info.count > 1)
        #expect(info.width <= 32)
        #expect(info.height == 24)          // 64×48 scaled to 32 wide keeps 4:3
        #expect(info.loopCount == 0)
        let total = info.delays.reduce(0, +)
        #expect(abs(total - 1.0) < 0.051)   // the GIF plays for as long as the video
    }

    @Test func keepsNativeWidthWhenSmallerThanLimit() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await SyntheticVideo.make(in: folder)

        let gif = try await GIFExporter.export(videoURL: video)   // defaults: 15 fps, 960 px

        let info = try gifInfo(gif)
        #expect(info.width == 64)
        #expect(info.height == 48)
        #expect(info.count > 1)
    }

    @Test func neverOverwritesAnExistingGIF() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await SyntheticVideo.make(in: folder)

        let first = try await GIFExporter.export(videoURL: video, fps: 5, maxPixelWidth: 64)
        let second = try await GIFExporter.export(videoURL: video, fps: 5, maxPixelWidth: 64)

        #expect(first != second)
        #expect(second.lastPathComponent == "Clip 2.gif")
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func missingVideoThrowsAndLeavesNoFile() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("Nothing.mp4")

        await #expect(throws: (any Error).self) {
            _ = try await GIFExporter.export(videoURL: missing)
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(leftovers.isEmpty)
    }

    @Test func recordingResultDescribesSyntheticVideo() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await SyntheticVideo.make(in: folder)

        let result = try await RecordingMedia.makeResult(url: video, date: Date(), fallbackPixelSize: .zero)

        #expect(result.pixelSize == CGSize(width: 64, height: 48))
        #expect(abs(result.duration - 1.0) < 0.05)
        let thumbnail = try #require(result.thumbnail)
        #expect(thumbnail.width == 64)
    }

    /// Recordings above 60 fps are HEVC; GIF export samples them at its own rate.
    @Test(.enabled(if: SyntheticVideo.canEncodeHEVC))
    func exportsHighFrameRateHEVC() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await SyntheticVideo.make(in: folder, width: 128, height: 96, fps: 120, frames: 120, codec: .hevc)

        let asset = AVURLAsset(url: video)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let descriptions = try await track.load(.formatDescriptions)
        let subtype = try #require(descriptions.first).mediaSubType
        #expect(subtype == .hevc)
        let rate = try await track.load(.nominalFrameRate)
        #expect(abs(Double(rate) - 120) < 1)

        let gif = try await GIFExporter.export(videoURL: video, fps: 15, maxPixelWidth: 64)
        let info = try gifInfo(gif)
        #expect(info.count == 15)
        #expect(info.width == 64)
        #expect(info.height == 48)
        let total = info.delays.reduce(0, +)
        #expect(abs(total - 1.0) < 0.051)

        let result = try await RecordingMedia.makeResult(url: video, date: Date(), fallbackPixelSize: .zero)
        #expect(result.pixelSize == CGSize(width: 128, height: 96))
        #expect(abs(result.duration - 1.0) < 0.05)
        #expect(result.thumbnail != nil)
    }

    @Test func emptyRecordingFileIsRejected() async throws {
        let folder = try SyntheticVideo.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = folder.appendingPathComponent("Empty.mp4")
        FileManager.default.createFile(atPath: empty.path, contents: Data())

        await #expect(throws: GustyError.self) {
            _ = try await RecordingMedia.makeResult(url: empty, date: Date(), fallbackPixelSize: .zero)
        }
    }
}

@Suite("GIF frame plan")
struct GIFFramePlanTests {
    @Test func samplesEveryFrameForShortClips() {
        let plan = GIFExporter.framePlan(duration: 1.0, requestedFPS: 10)
        #expect(plan.fps == 10)
        #expect(plan.times.count == 10)
        #expect(plan.times.first == 0)
        #expect(plan.times.allSatisfy { $0 < 1.0 })
    }

    @Test func capsFrameCountForLongVideos() {
        let plan = GIFExporter.framePlan(duration: 300, requestedFPS: 15)
        #expect(plan.times.count <= GIFExporter.maximumFrameCount)
        #expect(plan.times.count >= GIFExporter.maximumFrameCount - 1)
        #expect(plan.fps < 15)
        #expect(plan.times.allSatisfy { $0 < 300 })
    }

    @Test func clampsRequestedFPS() {
        #expect(GIFExporter.framePlan(duration: 1, requestedFPS: 120).fps == 50)
        #expect(GIFExporter.framePlan(duration: 1, requestedFPS: 0).fps == 1)
    }

    @Test func degenerateDurationsStillYieldOneFrame() {
        #expect(GIFExporter.framePlan(duration: 0, requestedFPS: 15).times == [0])
        #expect(GIFExporter.framePlan(duration: .nan, requestedFPS: 15).times == [0])
        #expect(GIFExporter.framePlan(duration: 0.01, requestedFPS: 15).times == [0])
    }

    @Test func delaysDoNotDriftAt15FPS() {
        let plan = GIFExporter.framePlan(duration: 2, requestedFPS: 15)
        var total = 0.0
        for (i, t) in plan.times.enumerated() {
            let next = i + 1 < plan.times.count ? plan.times[i + 1] : 2
            let delay = GIFExporter.gifDelay(from: t, to: next)
            #expect(delay == 0.06 || delay == 0.07)
            total += delay
        }
        #expect(abs(total - 2) < 0.001)
    }

    @Test func delayHasAFloor() {
        #expect(GIFExporter.gifDelay(from: 1.0, to: 1.001) == 0.02)
    }

    @Test func scaledSizeNeverUpscales() {
        #expect(GIFExporter.scaledSize(CGSize(width: 1920, height: 1080), maxPixelWidth: 960) == CGSize(width: 960, height: 540))
        #expect(GIFExporter.scaledSize(CGSize(width: 400, height: 300), maxPixelWidth: 960) == CGSize(width: 400, height: 300))
        #expect(GIFExporter.scaledSize(CGSize(width: 400, height: 300), maxPixelWidth: 1).width == CGFloat(GIFExporter.minimumPixelWidth))
    }

    @Test func orientedSizeSwapsForRotation() {
        let rotated = GIFExporter.orientedSize(CGSize(width: 640, height: 480), transform: CGAffineTransform(rotationAngle: .pi / 2))
        #expect(rotated == CGSize(width: 480, height: 640))
        #expect(GIFExporter.orientedSize(CGSize(width: 640, height: 480), transform: .identity) == CGSize(width: 640, height: 480))
    }

    @Test func unwritableFolderFallsBackToTemporaryDirectory() throws {
        let video = URL(fileURLWithPath: "/System/Library/Clip.mp4")
        let url = try GIFExporter.reserveOutputURL(forVideo: video)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.deletingLastPathComponent().standardizedFileURL == CaptureExporter.temporaryDirectory().standardizedFileURL)
        #expect(url.pathExtension == "gif")
        #expect(url.deletingPathExtension().lastPathComponent.hasPrefix("Clip"))
    }
}
