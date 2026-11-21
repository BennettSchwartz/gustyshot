import AppKit
import AVFoundation
import CoreMedia
import GustyCore
import ScreenCaptureKit

/// Everything ScreenCaptureKit reports about a running recording, forwarded from its queues.
enum RecordingEvent: Sendable {
    case streamStopped(Error)
    case outputStarted
    case outputFinished
    case outputFailed(Error)
}

/// One recording from start to finished file: the stream, the file output, the temporary URL and
/// the on-screen controls. `ScreenRecorder` drives its lifecycle.
@MainActor
final class RecordingSession {
    enum State: Equatable {
        case starting
        case recording
        case finishing
        case cancelled
    }

    /// How long to wait for the file to be finalised after the stream stops.
    static let finishTimeout: Duration = .seconds(8)
    /// Shorter wait when the file output never reported starting (nothing much to finalise).
    static let unstartedFinishTimeout: Duration = .seconds(2)

    var state: State = .starting
    let rect: CGRect
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    /// Codec, frame rate and frame size, settled when the recording is set up.
    let format: RecordingFormat
    let pixelSize: CGSize
    let outputURL: URL
    let ui: RecordingUI

    var startDate: Date?
    private(set) var usesMicrophone = false
    /// Set while this recording owns the camera bubble (see `CameraOverlay.beginRecording`).
    var cameraToken: Int?
    /// A stream or file error that arrived while starting; `start` rethrows it.
    var startFailure: Error?

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var relay: StreamEventRelay?
    /// `startCapture` succeeded at some point (so a file may exist to finalise).
    private var captureStarted = false
    /// Capture is running and hasn't been stopped by us or by the system.
    private var captureRunning = false
    private var outputStarted = false
    private var fileFinished = false
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    /// GustyShot windows the current filter actually excludes.
    private var excludedIDs: Set<CGWindowID> = []
    /// Filter updates tried for each excluded window that isn't in the filter yet, so a window
    /// that never shows up in the shareable content (or an update that keeps failing) isn't
    /// retried on every tick.
    private var exclusionAttempts: [CGWindowID: Int] = [:]
    private var isUpdatingFilter = false
    static let maxExclusionAttempts = 3
    private let log = Log.make("record")

    init(rect: CGRect, screen: NSScreen) {
        self.rect = rect
        self.screen = screen
        self.displayID = screen.displayID
        let format = RecordingLayout.format(
            pointSize: rect.size,
            scale: screen.backingScaleFactor,
            requestedFPS: Prefs.recordFPS,
            displayMaximumFPS: screen.maximumFramesPerSecond,
            hevcAvailable: Self.canRecordHEVC(),
            maxShortSide: Prefs.recordResolution.maxShortSide
        )
        self.format = format
        self.pixelSize = CGSize(width: format.width, height: format.height)
        self.outputURL = CaptureExporter.temporaryDirectory()
            .appendingPathComponent("Recording-\(UUID().uuidString)")
            .appendingPathExtension("mp4")
        let fullScreen = RecordingLayout.isFullScreen(rect, screenFrame: screen.frame)
        self.ui = RecordingUI(recordRect: rect, screen: screen, fullScreen: fullScreen)
    }

    /// True when ScreenCaptureKit can write HEVC on this Mac.
    static func canRecordHEVC() -> Bool {
        SCRecordingOutputConfiguration().availableVideoCodecTypes.contains(.hevc)
    }

    /// Throws if the recording was cancelled or failed while an `await` was in flight.
    func checkStillStarting() throws {
        if state == .cancelled { throw GustyError.cancelled }
        if let startFailure { throw startFailure }
    }

    // MARK: Start

    /// Builds the filter and configuration, attaches the file output and starts capturing.
    /// Call after the recording UI is on screen so its windows can be excluded.
    func startCapture(microphone: Bool, onEvent: @escaping @Sendable (RecordingEvent) -> Void) async throws {
        usesMicrophone = microphone
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try checkStillStarting()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw GustyError.noDisplay
        }
        let (filter, ids) = makeFilter(display: display, windows: content.windows)
        let configuration = makeConfiguration(microphone: microphone)

        let relay = StreamEventRelay(handler: onEvent)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: relay)
        // The file output does the real work; these no-op sample outputs keep ScreenCaptureKit
        // from logging dropped frames and make sure it produces every media type we record.
        try stream.addStreamOutput(relay, type: .screen, sampleHandlerQueue: relay.queue)
        if configuration.capturesAudio {
            try stream.addStreamOutput(relay, type: .audio, sampleHandlerQueue: relay.queue)
        }
        if microphone {
            try stream.addStreamOutput(relay, type: .microphone, sampleHandlerQueue: relay.queue)
        }

        let outputConfiguration = SCRecordingOutputConfiguration()
        outputConfiguration.outputURL = outputURL
        outputConfiguration.outputFileType = .mp4
        outputConfiguration.videoCodecType = format.codec.codecType
        let output = SCRecordingOutput(configuration: outputConfiguration, delegate: relay)
        try stream.addRecordingOutput(output)

        self.stream = stream
        self.recordingOutput = output
        self.relay = relay
        excludedIDs = ids
        log.info("Recording \(self.format.width, privacy: .public)×\(self.format.height, privacy: .public) at \(self.format.fps, privacy: .public) fps with \(self.format.codec.codecType.rawValue, privacy: .public)")
        try await stream.startCapture()
        captureStarted = true
        captureRunning = true
    }

    /// The filter for `display` without GustyShot's own UI (and, if chosen, desktop icons), and
    /// the IDs of the `CaptureExclusion` windows it excludes. A window created after `windows`
    /// was listed isn't among them, so the next refresh picks it up. The camera bubble is never
    /// excluded: it's there to be recorded.
    private func makeFilter(display: SCDisplay, windows: [SCWindow]) -> (SCContentFilter, Set<CGWindowID>) {
        let ids = CaptureExclusion.excludedWindowIDs
        let hideIcons = Prefs.hideDesktopIcons
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let cameraID = CameraOverlay.shared.windowID
        var matched = Set<CGWindowID>()
        let excluded = windows.filter { window in
            if window.windowID == cameraID {
                return false
            }
            if ids.contains(window.windowID) {
                matched.insert(window.windowID)
                return true
            }
            let owner = window.owningApplication
            // Our menu bar item turns into a ticking red timer while recording; display filters
            // include the menu bar, so leave it out explicitly.
            if RecordingLayout.isOwnStatusItemWindow(ownerProcessID: owner?.processID, windowLayer: window.windowLayer, ownProcessID: ownPID) {
                return true
            }
            return hideIcons && RecordingLayout.isDesktopIconWindow(
                bundleIdentifier: owner?.bundleIdentifier,
                windowLayer: window.windowLayer
            )
        }
        return (SCContentFilter(display: display, excludingWindows: excluded), matched)
    }

    private func makeConfiguration(microphone: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = ScreenGeometry.displayLocalRect(rect, on: screen)
        configuration.width = Int(pixelSize.width)
        configuration.height = Int(pixelSize.height)
        configuration.scalesToFit = true
        // Even-pixel rounding can shift the aspect ratio by a fraction of a pixel; filling the
        // frame exactly avoids hairline letterbox bars.
        configuration.preservesAspectRatio = false
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(format.fps))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.queueDepth = RecordingLayout.queueDepth(fps: format.fps)
        configuration.showsCursor = Prefs.recordShowCursor
        configuration.showMouseClicks = Prefs.recordShowClicks
        configuration.capturesAudio = Prefs.recordSystemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = microphone
        if microphone {
            // The microphone chosen in the capture toolbar while it's connected; otherwise the
            // system default.
            configuration.microphoneCaptureDeviceID = MicrophoneDevices.current()
        }
        if configuration.capturesAudio {
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
        }
        configuration.streamName = "GustyShot Recording"
        return configuration
    }

    // MARK: While recording

    /// Keeps GustyShot windows that appear mid-recording (toasts, thumbnails, HUDs) out of the
    /// video by re-applying the filter whenever a new excluded window shows up. Cheap when
    /// nothing changed, so it's called often. `windowsChanged` (one of our windows was just shown
    /// or hidden) gives windows that weren't listed yet a fresh set of attempts.
    func refreshExclusionsIfNeeded(windowsChanged: Bool = false) {
        if windowsChanged { exclusionAttempts.removeAll() }
        guard state == .recording, captureRunning, !isUpdatingFilter, let stream else { return }
        let current = CaptureExclusion.excludedWindowIDs
        let missing = current.subtracting(excludedIDs)
        exclusionAttempts = exclusionAttempts.filter { missing.contains($0.key) }
        let due = missing.filter { exclusionAttempts[$0, default: 0] < Self.maxExclusionAttempts }
        guard !due.isEmpty else { return }
        for id in due { exclusionAttempts[id, default: 0] += 1 }
        isUpdatingFilter = true
        Task {
            var updated = false
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                if self.state == .recording,
                   let display = content.displays.first(where: { $0.displayID == self.displayID }) {
                    let (filter, ids) = self.makeFilter(display: display, windows: content.windows)
                    // Nothing new listed yet (the window isn't known to ScreenCaptureKit): the
                    // filter would be unchanged, so leave the running stream alone.
                    if !ids.isSubset(of: self.excludedIDs) {
                        try await stream.updateContentFilter(filter)
                        self.excludedIDs = ids
                        updated = true
                    }
                }
            } catch {
                self.log.error("Couldn’t update the recording filter: \(error.localizedDescription, privacy: .public)")
            }
            self.isUpdatingFilter = false
            // Windows that appeared while the update was in flight shouldn't wait for a tick.
            if updated { self.refreshExclusionsIfNeeded() }
        }
    }

    func noteStreamStopped() {
        captureRunning = false
    }

    func noteOutputStarted() {
        outputStarted = true
    }

    // MARK: Finish

    /// Stops capturing and waits (bounded) for the file output to finalise the movie.
    func stopCaptureAndFinishFile() async {
        await stopCapture()
        await finishFile()
    }

    /// Stops the stream: nothing on screen is recorded after this returns.
    func stopCapture() async {
        if captureRunning, let stream {
            captureRunning = false
            do {
                try await stream.stopCapture()
            } catch {
                log.error("Stopping the recording stream failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Waits (bounded) for the file output to finalise the movie, then lets go of the stream.
    func finishFile() async {
        if captureStarted, recordingOutput != nil {
            await waitForFileFinished(timeout: outputStarted ? Self.finishTimeout : Self.unstartedFinishTimeout)
        }
        stream = nil
        recordingOutput = nil
        relay = nil
    }

    func markFileFinished() {
        fileFinished = true
        resumeFinishWaiters()
    }

    func deleteFile() {
        try? FileManager.default.removeItem(at: outputURL)
    }

    private func waitForFileFinished(timeout: Duration) async {
        guard !fileFinished else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            finishWaiters.append(continuation)
            Task {
                try? await Task.sleep(for: timeout)
                self.resumeFinishWaiters()
            }
        }
    }

    private func resumeFinishWaiters() {
        let waiters = finishWaiters
        finishWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

extension VideoCodec {
    /// The codec as ScreenCaptureKit's recording output names it.
    var codecType: AVVideoCodecType {
        switch self {
        case .h264: .h264
        case .hevc: .hevc
        }
    }
}

/// Receives ScreenCaptureKit callbacks on its own queues and forwards them as `RecordingEvent`s.
/// Holds no mutable state, so it's safe to call from any thread.
final class StreamEventRelay: NSObject, SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "GustyShot.recording.samples", qos: .userInitiated)
    private let handler: @Sendable (RecordingEvent) -> Void

    init(handler: @escaping @Sendable (RecordingEvent) -> Void) {
        self.handler = handler
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        handler(.streamStopped(error))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Samples are written by SCRecordingOutput; nothing to do here.
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        handler(.outputStarted)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        handler(.outputFailed(error))
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        handler(.outputFinished)
    }
}
