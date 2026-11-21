import AVFoundation
import Foundation
import GustyCore

/// The camera's capture session. Starting and reconfiguring it block, so all session work runs on
/// the feed's own serial queue (in order, so a stop always lands after an earlier start). The
/// preview layer that shows it belongs to the main thread.
///
/// Holds no state of its own besides the session, which is only touched on `queue`.
final class CameraFeed: @unchecked Sendable {
    enum StartResult: Equatable, Sendable {
        /// Running, showing the camera with this `uniqueID`.
        case started(deviceID: String)
        case noDevice
        case failed
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "GustyShot.camera", qos: .userInitiated)
    private let log = Log.make("camera")

    /// Starts (or switches) the session to the camera chosen in the capture toolbar, falling back
    /// to the default camera. Only call once camera access is granted: opening a camera without it
    /// would make macOS ask.
    func start(preferredID: String?) async -> StartResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.startOnQueue(preferredID: preferredID))
            }
        }
    }

    /// Stops the session and lets go of the camera (its light goes off).
    func stop() {
        queue.async {
            self.stopOnQueue()
        }
    }

    private func startOnQueue(preferredID: String?) -> StartResult {
        guard let device = CameraDevices.resolve(preferredID: preferredID) else {
            stopOnQueue()
            return .noDevice
        }
        let currentIDs = session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device.uniqueID }
        if session.isRunning, currentIDs == [device.uniqueID] {
            return .started(deviceID: device.uniqueID)
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            log.error("Couldn’t open the camera: \(error.localizedDescription, privacy: .public)")
            stopOnQueue()
            return .failed
        }
        session.beginConfiguration()
        for old in session.inputs {
            session.removeInput(old)
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            stopOnQueue()
            return .failed
        }
        session.addInput(input)
        // The bubble is at most a few hundred points across: 720p is plenty and easy on power.
        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        session.commitConfiguration()

        if !session.isRunning {
            session.startRunning()   // blocks until running or failed
        }
        guard session.isRunning else {
            stopOnQueue()
            return .failed
        }
        return .started(deviceID: device.uniqueID)
    }

    private func stopOnQueue() {
        if session.isRunning {
            session.stopRunning()
        }
        guard !session.inputs.isEmpty else { return }
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        session.commitConfiguration()
    }
}
