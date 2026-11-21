import AVFoundation
import CoreGraphics
import Foundation
import GustyCore
import ScreenCaptureKit

/// Reads a finished recording back from disk to describe it (duration, size, first frame).
enum RecordingMedia {
    /// Longest side of the thumbnail frame; plenty for Quick Access and history previews.
    static let thumbnailMaxPixel: CGFloat = 1600

    static func fileSize(at url: URL) -> Int64 {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return Int64(size)
    }

    /// Builds the `RecordingResult` for a finished file. Throws when the file is missing, empty or
    /// has no playable video. All loading uses AVFoundation's async APIs, off the main thread.
    @concurrent
    static func makeResult(url: URL, date: Date, fallbackPixelSize: CGSize) async throws -> RecordingResult {
        guard FileManager.default.fileExists(atPath: url.path), fileSize(at: url) > 0 else {
            throw GustyError.failed("The recording couldn’t be saved because no video was written.")
        }
        let asset = AVURLAsset(url: url)
        let duration: Double
        var pixelSize = fallbackPixelSize
        do {
            duration = try await asset.load(.duration).seconds
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
                let oriented = GIFExporter.orientedSize(natural, transform: transform)
                if oriented.width > 0, oriented.height > 0 { pixelSize = oriented }
            } else {
                throw GustyError.failed("The recording doesn’t contain any video.")
            }
        } catch let error as GustyError {
            throw error
        } catch {
            throw GustyError.failed("The recording couldn’t be read back after it finished.")
        }
        guard duration.isFinite, duration > 0 else {
            throw GustyError.failed("The recording is empty. Try recording for a little longer.")
        }
        let thumbnail = await firstFrame(of: asset)
        return RecordingResult(url: url, duration: duration, pixelSize: pixelSize, date: date, thumbnail: thumbnail)
    }

    /// The first frame, oriented like the video plays, or nil if it can't be decoded.
    static func firstFrame(of asset: AVAsset) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: thumbnailMaxPixel, height: thumbnailMaxPixel)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        return try? await generator.image(at: .zero).image
    }
}

/// Microphone permission, asked only at the moment a recording with the microphone starts.
enum MicrophoneAccess {
    enum Outcome: Equatable {
        case granted
        case denied
        case noDevice
    }

    static func resolve() async -> Outcome {
        guard AVCaptureDevice.default(for: .audio) != nil else { return .noDevice }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio) ? .granted : .denied
        default:
            return .denied
        }
    }

    /// The short note shown when recording continues without the microphone.
    static func note(for outcome: Outcome) -> String? {
        switch outcome {
        case .granted: nil
        case .denied: "Recording without the microphone. Allow GustyShot in System Settings › Privacy & Security › Microphone."
        case .noDevice: "Recording without the microphone because none is connected."
        }
    }
}

/// Which microphone a recording uses.
enum MicrophoneDevices {
    /// `preferred` (an `AVCaptureDevice.uniqueID`, which `SCStreamConfiguration.microphoneCaptureDeviceID`
    /// takes) while it's connected; nil otherwise, which records the system default microphone.
    static func captureDeviceID(preferred: String?, isConnected: (String) -> Bool) -> String? {
        guard let preferred, !preferred.isEmpty, isConnected(preferred) else { return nil }
        return preferred
    }

    /// The microphone chosen in the capture toolbar while it's connected, otherwise nil (the system
    /// default).
    static func current() -> String? {
        captureDeviceID(preferred: Prefs.recordMicrophoneDevice) { id in
            guard let device = AVCaptureDevice(uniqueID: id) else { return false }
            return device.isConnected && device.hasMediaType(.audio)
        }
    }
}

/// Turns ScreenCaptureKit errors into messages a person can act on.
enum RecordingErrors {
    /// ScreenCaptureKit's "insufficient storage" code. The SDK only names it
    /// (`SCStreamError.Code.insufficientStorage`) from macOS 27, so it's spelled out for macOS 26.
    static let insufficientStorageCode = -3822

    /// The movie file ended on its own while still recording.
    static var outputEndedEarly: GustyError {
        .failed("The screen recording stopped unexpectedly.")
    }

    static func isUserStopped(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userStopped.rawValue
    }

    static func userFacing(_ error: Error, whileStarting: Bool = false) -> Error {
        if error is GustyError { return error }
        let ns = error as NSError
        guard ns.domain == SCStreamErrorDomain else {
            let what = whileStarting ? "couldn’t start" : "couldn’t continue"
            return GustyError.failed("The screen recording \(what): \(ns.localizedDescription)")
        }
        return userFacing(streamErrorCode: ns.code, whileStarting: whileStarting)
    }

    static func userFacing(streamErrorCode code: Int, whileStarting: Bool = false) -> GustyError {
        switch code {
        case SCStreamError.Code.userDeclined.rawValue, SCStreamError.Code.missingEntitlements.rawValue:
            .permissionDenied
        case SCStreamError.Code.noCaptureSource.rawValue, SCStreamError.Code.noDisplayList.rawValue:
            .noDisplay
        case SCStreamError.Code.failedToStartMicrophoneCapture.rawValue:
            .failed("The microphone couldn’t be started. Try recording without it.")
        case SCStreamError.Code.failedToStartAudioCapture.rawValue:
            .failed("System audio couldn’t be recorded. Try recording without it.")
        case SCStreamError.Code.systemStoppedStream.rawValue:
            .failed("macOS stopped the screen recording.")
        case insufficientStorageCode:
            .failed("Recording stopped because your Mac is running out of storage space.")
        case SCStreamError.Code.userStopped.rawValue:
            .failed("The screen recording was stopped.")
        default:
            .failed(whileStarting ? "The screen recording couldn’t start." : "The screen recording stopped unexpectedly.")
        }
    }
}
