import AppKit
import Combine
import GustyCore

/// Records a region of one screen to an MP4 with ScreenCaptureKit.
///
/// `start` shows a dashed outline around the region (unless it's the whole screen) and a Liquid
/// Glass control bar, all excluded from the video. With the camera on, the camera bubble
/// (`CameraOverlay`) stays up for the whole recording and is included; it goes the moment the
/// recording stops. `stop` finalises the file and hands a `RecordingResult` to
/// `AppRouter.shared.deliverRecording`; `cancel` throws the recording away.
/// Recordings are written to `CaptureExporter.temporaryDirectory()`; the app moves them on.
@MainActor
public final class ScreenRecorder: ObservableObject {
    public static let shared = ScreenRecorder()

    /// True while frames are being recorded (drives the menu bar's "Stop Recording").
    @Published public private(set) var isRecording = false
    /// Seconds recorded so far; updated twice a second while recording, 0 otherwise.
    @Published public private(set) var elapsed: TimeInterval = 0
    /// True from Stop until the finished file has been handed to `AppRouter.deliverRecording`
    /// (stopping the stream, finalising the movie, reading it back). Quitting meanwhile would
    /// lose the recording; the app's own delivery (moving the file) comes after this.
    @Published public private(set) var isFinishing = false

    /// True while a recording is starting or running (a new one can't begin yet).
    public var isBusy: Bool { session != nil }

    /// True while a recording is starting, running, or still being finished.
    public var hasPendingWork: Bool { isBusy || isFinishing }

    /// How often the capture filter is checked (and the timer advanced) while recording.
    static let tickInterval: Duration = .milliseconds(100)
    /// How often `elapsed` is published.
    static let elapsedInterval: TimeInterval = 0.5
    /// How long a file that finished on its own waits for a stream event that explains it.
    static let outputEndGrace: Duration = .milliseconds(300)

    private var session: RecordingSession?
    /// Recordings stopped but not yet delivered.
    private var finishing = 0 {
        didSet { isFinishing = finishing > 0 }
    }
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    private var ticker: Task<Void, Never>?
    /// Keeps App Nap and idle sleep away while recording.
    private var activity: NSObjectProtocol?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private let log = Log.make("record")

    private init() {}

    // MARK: Public API

    /// Starts recording `rect` (AppKit global coordinates) on `screen`. Returns once frames are
    /// being captured. Throws `GustyError.permissionDenied` without Screen Recording permission,
    /// `GustyError.cancelled` if the recording was discarded while starting.
    ///
    /// When it throws, it has already hidden the camera bubble the capture toolbar left up for it,
    /// and it leaves alone any bubble a toolbar has shown since.
    public func start(rect: CGRect, screen: NSScreen) async throws {
        guard session == nil else {
            // Ignored while the running recording owns the bubble.
            CameraOverlay.shared.hidePreview()
            throw GustyError.failed("A screen recording is already in progress.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            CameraOverlay.shared.hidePreview()
            throw GustyError.permissionDenied
        }
        guard let recordRect = RecordingLayout.recordableRect(rect, screenFrame: screen.frame, scale: screen.backingScaleFactor) else {
            CameraOverlay.shared.hidePreview()
            throw GustyError.failed("The area to record is too small or isn’t on this screen.")
        }

        let session = RecordingSession(rect: recordRect, screen: screen)
        self.session = session
        session.ui.model.onStop = { [weak self] in self?.stop() }
        session.ui.model.onDiscard = { [weak self] in self?.cancel() }
        session.ui.model.onHideCamera = { [weak self, weak session] in
            CameraOverlay.shared.hideCamera()
            if let session { self?.refreshCameraButton(for: session) }
        }
        // The UI goes up first so its windows exist when the capture filter is built.
        session.ui.show()
        // So does the camera bubble (kept from choosing the area, if it was up), which is a
        // normal window the video includes.
        if Prefs.recordCamera {
            session.cameraToken = CameraOverlay.shared.beginRecording(keepingInside: recordRect)
        }

        do {
            var microphone: MicrophoneAccess.Outcome?
            if Prefs.recordMicrophone {
                microphone = await MicrophoneAccess.resolve()
            }
            try session.checkStillStarting()
            var camera: CameraAccess.Outcome?
            if let token = session.cameraToken {
                camera = await CameraOverlay.shared.resolveAccessForRecording(token)
            }
            if let note = RecordingStartNote.make(microphone: microphone, camera: camera) {
                Toast.show(note.message, symbol: note.symbol, duration: 3.5, on: screen)
            }
            let useMicrophone = microphone == .granted
            try session.checkStillStarting()
            try await session.startCapture(microphone: useMicrophone, onEvent: eventHandler(for: session))
            try session.checkStillStarting()
        } catch {
            await abandon(session)
            throw RecordingErrors.userFacing(error, whileStarting: true)
        }

        session.state = .recording
        session.startDate = Date()
        isRecording = true
        elapsed = 0
        session.ui.markRecording(microphone: session.usesMicrophone)
        refreshCameraButton(for: session)
        startTicker()
        startObserving()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Recording the screen"
        )
        Sounds.playRecordingStart()
        announceForAccessibility(session.usesMicrophone ? "Recording started with the microphone on" : "Recording started")
    }

    /// Stops recording, finishes the file and delivers it. Stopping while still starting cancels,
    /// since nothing has been recorded yet. Safe to call at any time.
    public func stop() {
        guard let session else { return }
        switch session.state {
        case .starting:
            cancel()
        case .recording:
            finish(session, keep: true)
        case .finishing, .cancelled:
            break
        }
    }

    /// Stops recording and deletes the file. Safe to call at any time.
    public func cancel() {
        guard let session else { return }
        switch session.state {
        case .starting:
            // `start` notices at its next checkpoint and cleans up the stream and file.
            session.state = .cancelled
            detach(session)
            announceForAccessibility("Recording cancelled")
        case .recording:
            finish(session, keep: false)
        case .finishing, .cancelled:
            break
        }
    }

    /// Returns once no stopped recording is still being finished (at once when none is), e.g.
    /// so quitting can wait for the file to be finalised and delivered.
    public func waitUntilFinished() async {
        guard finishing > 0 else { return }
        await withCheckedContinuation { finishWaiters.append($0) }
    }

    // MARK: Lifecycle

    /// Ends `session`: removes its UI immediately, then finalises the file in the background.
    /// `salvage` keeps whatever was recorded after an interruption, without a second error toast.
    private func finish(_ session: RecordingSession, keep: Bool, salvage: Bool = false) {
        guard session.state == .recording else { return }
        session.state = .finishing
        finishing += 1
        detach(session)
        Task {
            await self.complete(session, keep: keep, salvage: salvage)
            self.finishing -= 1
            if self.finishing == 0 {
                let waiters = self.finishWaiters
                self.finishWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
    }

    private func complete(_ session: RecordingSession, keep: Bool, salvage: Bool) async {
        await session.stopCapture()
        await session.finishFile()
        guard keep else {
            session.deleteFile()
            announceForAccessibility("Recording discarded")
            return
        }
        if !salvage { Sounds.playRecordingStop() }
        do {
            let result = try await RecordingMedia.makeResult(
                url: session.outputURL,
                date: session.startDate ?? Date(),
                fallbackPixelSize: session.pixelSize
            )
            announceForAccessibility("Recording stopped")
            AppRouter.shared.deliverRecording(result)
        } catch {
            session.deleteFile()
            if !salvage { Toast.showError(error) }
            log.error("Recording couldn’t be finished: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Cleans up after a start that failed or was cancelled.
    private func abandon(_ session: RecordingSession) async {
        if session.state != .cancelled { session.state = .cancelled }
        detach(session)
        await session.stopCaptureAndFinishFile()
        session.deleteFile()
    }

    /// Removes the session's UI and camera bubble at once and resets the published state (if it's
    /// still the current one). The bubble goes now rather than when the file is finished, so a
    /// toolbar opened meanwhile can show its own.
    private func detach(_ session: RecordingSession) {
        session.ui.close()
        endCamera(for: session)
        guard self.session === session else { return }
        self.session = nil
        ticker?.cancel()
        ticker = nil
        stopObserving()
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        isRecording = false
        elapsed = 0
    }

    /// Shows Hide Camera in the control bar while `session`'s camera bubble is on screen.
    private func refreshCameraButton(for session: RecordingSession) {
        session.ui.setCameraShown(session.cameraToken != nil && CameraOverlay.shared.isShown)
    }

    /// Hides the camera bubble `session` owns, if any. Only once: the bubble's token keeps a
    /// later recording's or toolbar's bubble safe.
    private func endCamera(for session: RecordingSession) {
        guard let token = session.cameraToken else { return }
        session.cameraToken = nil
        CameraOverlay.shared.endRecording(token)
    }

    // MARK: Events

    private func eventHandler(for session: RecordingSession) -> @Sendable (RecordingEvent) -> Void {
        { [weak self, weak session] event in
            Task { @MainActor in
                guard let self, let session else { return }
                self.handle(event, from: session)
            }
        }
    }

    private func handle(_ event: RecordingEvent, from session: RecordingSession) {
        switch event {
        case .outputStarted:
            session.noteOutputStarted()
        case .outputFinished:
            session.markFileFinished()
            outputEnded(session)
        case .outputFailed(let error):
            session.markFileFinished()
            log.error("Recording output failed: \(error.localizedDescription, privacy: .public)")
            interrupt(session, error: error)
        case .streamStopped(let error):
            session.noteStreamStopped()
            log.error("Recording stream stopped: \(error.localizedDescription, privacy: .public)")
            if RecordingErrors.isUserStopped(error), session.state == .recording {
                // Stopped from the system's screen-sharing menu: treat like pressing Stop.
                finish(session, keep: true)
            } else {
                interrupt(session, error: error)
            }
        }
    }

    /// The movie file normally finishes because we stopped. If it finishes while frames are still
    /// expected (ScreenCaptureKit stops writing, e.g. when the stream changes mid-recording),
    /// nothing after this point would be saved: stop now and keep what was written, instead of
    /// letting the timer run on. A stream event that explains it (the system's Stop button)
    /// gets a moment to arrive first and is handled as usual.
    private func outputEnded(_ session: RecordingSession) {
        guard session.state == .recording || session.state == .starting else { return }
        Task { [weak self, weak session] in
            try? await Task.sleep(for: ScreenRecorder.outputEndGrace)
            guard let self, let session, session.state == .recording || session.state == .starting else { return }
            self.log.error("Recording output finished while still recording")
            self.interrupt(session, error: RecordingErrors.outputEndedEarly)
        }
    }

    /// A stream or file error: report it and keep whatever was recorded, if it's playable.
    private func interrupt(_ session: RecordingSession, error: Error) {
        switch session.state {
        case .starting:
            session.startFailure = error
        case .recording:
            Toast.showError(RecordingErrors.userFacing(error))
            finish(session, keep: true, salvage: true)
        case .finishing, .cancelled:
            break
        }
    }

    // MARK: Timer

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: ScreenRecorder.tickInterval)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard let session, session.state == .recording, let started = session.startDate else { return }
        // GustyShot windows that appear mid-recording (a capture overlay, a thumbnail, a toast)
        // must leave the video as soon as possible, so this runs far more often than the timer.
        session.refreshExclusionsIfNeeded()
        // The bubble can go mid-recording (Hide Camera, a disconnected camera).
        refreshCameraButton(for: session)
        let now = Date().timeIntervalSince(started)
        guard now - elapsed >= Self.elapsedInterval else { return }
        elapsed = now
        session.ui.update(elapsed: now)
    }

    // MARK: System changes

    private func startObserving() {
        stopObserving()
        let center = NotificationCenter.default
        let screens = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensDidChange() }
        }
        // One of our windows came on screen: if it's new UI to keep out of the video, refilter
        // now rather than at the next tick.
        let windows = center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.refreshExclusionsIfNeeded(windowsChanged: true) }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let sleep = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            // Save what's been recorded rather than lose it when the Mac sleeps.
            MainActor.assumeIsolated { self?.stop() }
        }
        observers = [(center, screens), (center, windows), (workspace, sleep)]
    }

    private func stopObserving() {
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
        observers.removeAll()
    }

    private func screensDidChange() {
        guard let session, session.state == .recording else { return }
        guard !NSScreen.screens.contains(where: { $0.displayID == session.displayID }) else { return }
        Toast.show("Recording stopped because its display was disconnected.", symbol: "exclamationmark.triangle.fill", duration: 3.5)
        finish(session, keep: true, salvage: true)
    }
}
