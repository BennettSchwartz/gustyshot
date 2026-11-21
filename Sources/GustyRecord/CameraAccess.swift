import AVFoundation
import Foundation
import GustyCore

/// Camera permission for the recording bubble. Access is only ever requested when a recording
/// starts (after the capture overlays are gone), never while choosing what to record.
enum CameraAccess {
    enum Status: Equatable {
        case authorized
        case notDetermined
        /// Denied, or restricted by the system.
        case denied
    }

    enum Outcome: Equatable {
        case granted
        case denied
        case noDevice
    }

    static func status(for status: AVAuthorizationStatus) -> Status {
        switch status {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    static var status: Status {
        status(for: AVCaptureDevice.authorizationStatus(for: .video))
    }

    /// Resolves access for a recording that's starting, asking macOS when it hasn't been asked yet.
    static func resolve() async -> Outcome {
        guard CameraDevices.current() != nil else { return .noDevice }
        switch status {
        case .authorized:
            return .granted
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        case .denied:
            return .denied
        }
    }

    /// The short note shown when a recording starts without the camera.
    static func note(for outcome: Outcome) -> String? {
        switch outcome {
        case .granted: nil
        case .denied: "Recording without the camera. Allow GustyShot in System Settings › Privacy & Security › Camera."
        case .noDevice: "Recording without the camera because none is connected."
        }
    }
}

/// Which camera the bubble uses.
enum CameraDevices {
    /// The camera chosen in the capture toolbar when it's connected, otherwise the system's default
    /// camera.
    static func resolve(preferredID: String?) -> AVCaptureDevice? {
        if let preferredID, let device = AVCaptureDevice(uniqueID: preferredID), device.isConnected,
           device.hasMediaType(.video) {
            return device
        }
        return AVCaptureDevice.default(for: .video)
    }

    static func current() -> AVCaptureDevice? {
        resolve(preferredID: Prefs.recordCameraDevice)
    }
}

/// The toast shown when a recording starts without a source the user asked for.
struct RecordingStartNote: Equatable {
    let message: String
    let symbol: String

    static func make(microphone: MicrophoneAccess.Outcome?, camera: CameraAccess.Outcome?) -> RecordingStartNote? {
        let microphoneNote = microphone.flatMap { MicrophoneAccess.note(for: $0) }
        let cameraNote = camera.flatMap { CameraAccess.note(for: $0) }
        switch (microphoneNote, cameraNote) {
        case (nil, nil):
            return nil
        case (let message?, nil):
            return RecordingStartNote(message: message, symbol: "mic.slash")
        case (nil, let message?):
            return RecordingStartNote(message: message, symbol: "video.slash")
        case (.some, .some):
            return RecordingStartNote(message: "Recording without the microphone and camera.", symbol: "exclamationmark.triangle.fill")
        }
    }
}
