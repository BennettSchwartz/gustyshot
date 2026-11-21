import AppKit
import AVFoundation
import GustyCore

// MARK: - Controller

/// The live camera bubble for screen recordings: a round, mirrored camera feed floating above
/// everything, which the recording captures like any other window.
///
/// Unlike GustyShot's other floating UI, the bubble is deliberately *not* excluded from capture:
/// it's there to end up in the video. It sits above the capture overlays, so it can be placed
/// while choosing what to record (`show(keepingInside:)` via `AppRouter.showCameraPreview`), and
/// `ScreenRecorder` takes it over while recording (`beginRecording` / `endRecording`).
///
/// macOS is never asked for camera access while a capture overlay may cover the screen: until it
/// has been asked, the bubble shows a placeholder, and the request happens when a recording starts.
@MainActor
public final class CameraOverlay {
    public static let shared = CameraOverlay()

    /// Above the capture overlays (`.screenSaver`), so the bubble can be dragged while choosing
    /// what to record.
    static let windowLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    /// How long `hidePreview` waits for a recording to take the bubble over.
    static let previewHandOff: Duration = .milliseconds(250)
    /// The longest a starting recording waits for the camera to start, so the video opens with it.
    static let feedStartWait: Duration = .seconds(2)

    /// True while the bubble is on screen.
    public var isShown: Bool { panel?.isVisible == true }

    /// The area the bubble is kept inside; nil while it isn't wanted.
    private var area: CGRect?
    private var panel: CameraBubblePanel?
    private var bubble: CameraBubbleView?
    private var feedStorage: CameraFeed?
    /// The camera start that's in flight or running (nil: the camera is off).
    private var feedRequest: FeedRequest?
    private var feedGeneration = 0
    /// Set while a recording owns the bubble; router calls are ignored meanwhile.
    private var recordingToken: Int?
    private var lastToken = 0
    private var pendingHide: Task<Void, Never>?
    private var drag: (pointer: CGPoint, origin: CGPoint)?
    private var appliedSettings: Settings?
    private let log = Log.make("camera")

    private struct FeedRequest {
        let preferredID: String?
        /// The camera actually running; nil while it's starting.
        var deviceID: String?
    }

    private struct Settings: Equatable {
        var enabled: Bool
        var deviceID: String?
        var size: CameraBubbleSize

        static var current: Settings {
            Settings(enabled: Prefs.recordCamera, deviceID: Prefs.recordCameraDevice, size: Prefs.recordCameraSize)
        }
    }

    private init() {
        let center = NotificationCenter.default
        // Settings › Recording (or the bubble's own menu) changed the camera, its size or turned it off.
        _ = center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsDidChange() }
        }
        _ = center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] note in
            let deviceID = (note.object as? AVCaptureDevice)?.uniqueID
            MainActor.assumeIsolated { self?.deviceDidDisconnect(deviceID) }
        }
    }

    // MARK: Public API

    /// Shows the bubble kept inside `area` (AppKit global coordinates; nil: the visible frame of
    /// the screen under the pointer), when "Show camera" is on, a camera is connected and access
    /// hasn't been refused. Calling it again with a new area moves the bubble inside it. Ignored
    /// while a recording owns the bubble.
    public func show(keepingInside area: CGRect?) {
        guard recordingToken == nil else { return }
        present(in: area ?? NSScreen.underMouse.visibleFrame)
    }

    /// Hides the bubble and turns the camera off.
    public func hide() {
        cancelPendingHide()
        area = nil
        tearDown()
    }

    /// Hides the bubble shown while choosing what to record, after a moment's grace: a recording
    /// that starts meanwhile takes the bubble over with the camera still running, instead of the
    /// bubble flashing off and on. Ignored while a recording owns the bubble.
    public func hidePreview() {
        guard recordingToken == nil, area != nil, pendingHide == nil else { return }
        pendingHide = Task { [weak self] in
            try? await Task.sleep(for: CameraOverlay.previewHandOff)
            guard !Task.isCancelled, let self else { return }
            self.pendingHide = nil
            if self.recordingToken == nil { self.hide() }
        }
    }

    // MARK: Recording

    /// A recording of `rect` is starting: keeps the bubble up (moved inside `rect` if needed) or
    /// shows it. Call before the capture filter is built. Returns the token for `endRecording`.
    func beginRecording(keepingInside rect: CGRect) -> Int {
        lastToken += 1
        recordingToken = lastToken
        present(in: rect)
        return lastToken
    }

    /// Settles camera access for the recording that began with `token`, asking macOS if it hasn't
    /// been asked (the capture overlays are gone by now). Granted: the placeholder turns into the
    /// live camera, waited for briefly so the video opens with it. Otherwise the bubble goes.
    /// Returns nil when the recording ended meanwhile.
    func resolveAccessForRecording(_ token: Int) async -> CameraAccess.Outcome? {
        guard recordingToken == token else { return nil }
        let outcome = await CameraAccess.resolve()
        guard recordingToken == token else { return nil }
        switch outcome {
        case .granted:
            refreshPresentation()
            await waitForFeed(token)
        case .denied, .noDevice:
            hide()
        }
        return outcome
    }

    /// The recording that began with `token` has stopped capturing: hides the bubble.
    func endRecording(_ token: Int) {
        guard recordingToken == token else { return }
        recordingToken = nil
        hide()
    }

    /// The bubble's window number while it's on screen. It must stay in the video.
    var windowID: CGWindowID? {
        guard let panel, panel.isVisible, panel.windowNumber > 0 else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    // MARK: Presentation

    private func present(in area: CGRect) {
        cancelPendingHide()
        let moved = self.area != area
        self.area = area
        if !isShown || appliedSettings != Settings.current {
            refreshPresentation()
        } else if moved {
            place()
        }
    }

    /// Brings the window and the camera in line with the settings, the permission and the area.
    private func refreshPresentation() {
        let settings = Settings.current
        let sizeChanged = appliedSettings.map { $0.size != settings.size } ?? false
        appliedSettings = settings
        guard area != nil else {
            tearDown()
            return
        }
        let presentation = CameraPresentation.resolve(
            enabled: settings.enabled,
            access: CameraAccess.status,
            hasCamera: CameraDevices.current() != nil
        )
        switch presentation {
        case .hidden:
            tearDown()
        case .placeholder:
            stopFeed()
            showWindow(resized: sizeChanged)
        case .live:
            showWindow(resized: sizeChanged)
            startFeedIfNeeded(preferredID: settings.deviceID)
        }
    }

    private func settingsDidChange() {
        guard area != nil, Settings.current != appliedSettings else { return }
        refreshPresentation()
    }

    private func showWindow(resized: Bool) {
        let panel = self.panel ?? makePanel()
        if resized, panel.isVisible {
            resizeKeepingCentre()
        } else {
            place()
        }
        guard !panel.isVisible else { return }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        // The shadow follows the round content once it has drawn.
        DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.18)
            panel.animator().alphaValue = 1
        }
    }

    /// Hides the window and turns the camera off, keeping the area (a settings change can bring
    /// the bubble back).
    private func tearDown() {
        drag = nil
        stopFeed()
        panel?.orderOut(nil)
    }

    private func cancelPendingHide() {
        pendingHide?.cancel()
        pendingHide = nil
    }

    private func makePanel() -> CameraBubblePanel {
        let diameter = Prefs.recordCameraSize.diameter
        let frame = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        let panel = CameraBubblePanel(contentRect: frame)
        let view = CameraBubbleView(frame: frame, session: feed.session)
        view.controller = self
        panel.contentView = view
        self.panel = panel
        bubble = view
        return panel
    }

    // MARK: Geometry

    private var diameter: CGFloat { Prefs.recordCameraSize.diameter }

    /// The remembered spot if the bubble fits there, otherwise the area's bottom-left corner.
    private func place() {
        guard let area else { return }
        let origin = CameraGeometry.placement(remembered: CameraPlacementStore.remembered, diameter: diameter, in: area)
        setFrame(CameraGeometry.frame(origin: origin, diameter: diameter))
    }

    private func resizeKeepingCentre() {
        guard let panel, let area else { return }
        let origin = CameraGeometry.resizedOrigin(from: panel.frame, to: diameter, in: area)
        CameraPlacementStore.remembered = origin
        setFrame(CameraGeometry.frame(origin: origin, diameter: diameter))
    }

    private func setFrame(_ frame: CGRect) {
        guard let panel, panel.frame != frame else { return }
        let resized = panel.frame.size != frame.size
        panel.setFrame(frame, display: true)
        if resized {
            DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() }
        }
    }

    // MARK: Interaction (from the bubble view)

    func dragBegan() {
        guard let panel else { return }
        drag = (NSEvent.mouseLocation, panel.frame.origin)
    }

    func dragMoved() {
        guard let panel, let area, let drag else { return }
        let origin = CameraGeometry.draggedOrigin(
            start: drag.origin,
            pointerStart: drag.pointer,
            pointer: NSEvent.mouseLocation,
            diameter: panel.frame.width,
            in: area
        )
        panel.setFrameOrigin(origin)
    }

    func dragEnded() {
        guard let start = drag?.origin else { return }
        drag = nil
        guard let panel, panel.frame.origin != start else { return }
        CameraPlacementStore.remembered = panel.frame.origin
    }

    /// For VoiceOver, which can't drag.
    func move(to corner: CameraGeometry.Corner) {
        guard let panel, let area else { return }
        let origin = CameraGeometry.cornerOrigin(corner, diameter: panel.frame.width, in: area)
        panel.setFrameOrigin(origin)
        CameraPlacementStore.remembered = origin
    }

    func makeMenu() -> NSMenu {
        CameraMenu.make(
            current: Prefs.recordCameraSize,
            setSize: { [weak self] size in self?.setSize(size) },
            hideCamera: { [weak self] in self?.hideCamera() }
        )
    }

    private func setSize(_ size: CameraBubbleSize) {
        guard size != Prefs.recordCameraSize else { return }
        Prefs.recordCameraSize = size
        refreshPresentation()
    }

    /// "Hide Camera": turns the camera setting off, not just this bubble.
    private func hideCamera() {
        Prefs.recordCamera = false
        hide()
        announceForAccessibility("Camera off")
    }

    // MARK: Camera feed

    private var feed: CameraFeed {
        if let feedStorage { return feedStorage }
        let feed = CameraFeed()
        _ = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: feed.session,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.feedDidFail() }
        }
        feedStorage = feed
        return feed
    }

    private func startFeedIfNeeded(preferredID: String?) {
        if let feedRequest, feedRequest.preferredID == preferredID { return }
        feedGeneration += 1
        let generation = feedGeneration
        feedRequest = FeedRequest(preferredID: preferredID, deviceID: nil)
        bubble?.showsVideo = false
        let feed = self.feed
        Task { [weak self] in
            let result = await feed.start(preferredID: preferredID)
            self?.feedDidStart(result, generation: generation)
        }
    }

    private func stopFeed() {
        guard feedRequest != nil else { return }
        feedRequest = nil
        feedGeneration += 1
        bubble?.showsVideo = false
        feed.stop()
    }

    private func feedDidStart(_ result: CameraFeed.StartResult, generation: Int) {
        guard generation == feedGeneration, feedRequest != nil else { return }
        switch result {
        case .started(let deviceID):
            feedRequest?.deviceID = deviceID
            bubble?.mirrorVideo()
            bubble?.showsVideo = true
        case .noDevice:
            hide()
            Toast.show("No camera is connected.", symbol: "video.slash", duration: 3)
        case .failed:
            hide()
            Toast.show("The camera couldn’t start.", symbol: "video.slash", duration: 3)
        }
    }

    private func waitForFeed(_ token: Int) async {
        let deadline = ContinuousClock.now + Self.feedStartWait
        while recordingToken == token, let feedRequest, feedRequest.deviceID == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func deviceDidDisconnect(_ deviceID: String?) {
        guard let deviceID, feedRequest?.deviceID == deviceID else { return }
        hide()
        Toast.show("The camera was disconnected.", symbol: "video.slash", duration: 3)
    }

    private func feedDidFail() {
        guard feedRequest != nil else { return }
        log.error("The camera stopped with a runtime error")
        hide()
        Toast.show("The camera stopped.", symbol: "video.slash", duration: 3)
    }
}

// MARK: - Menu

@MainActor
enum CameraMenu {
    /// Small / Medium / Large (the current size checked), then Hide Camera.
    static func make(
        current: CameraBubbleSize,
        setSize: @escaping (CameraBubbleSize) -> Void,
        hideCamera: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu(title: "Camera")
        for size in CameraBubbleSize.allCases {
            let item = CameraMenuItem(size.displayName) { setSize(size) }
            item.state = size == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(CameraMenuItem("Hide Camera", handler: hideCamera))
        return menu
    }
}

/// An `NSMenuItem` that runs a closure.
final class CameraMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

// MARK: - Window

/// The bubble's window: borderless, non-activating and never key, on every Space, above the
/// capture overlays, with a shadow. Unlike GustyShot's other floating windows it stays in
/// captures.
final class CameraBubblePanel: FloatingPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, canBecomeKey: false, excludeFromCapture: false)
        level = CameraOverlay.windowLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hasShadow = true
        animationBehavior = .none
        title = "Camera"
    }

    /// The bubble goes exactly where it's put inside the recorded area, menu bar included.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - Bubble view

/// The round camera feed (aspect-filled, mirrored like a selfie view) or, before the camera runs,
/// a neutral placeholder. A two-tone hairline edge keeps it readable on light and dark
/// backgrounds. Drag to move; right-click or Control-click for the menu.
final class CameraBubbleView: NSView {
    weak var controller: CameraOverlay?
    let previewLayer: AVCaptureVideoPreviewLayer

    private let placeholder = NSImageView()
    private var placeholderSymbolSize: CGFloat = 0
    private let videoHost = NSView()
    private let ring = CameraRingView()

    /// Shows the live camera over the placeholder.
    var showsVideo = false {
        didSet { videoHost.isHidden = !showsVideo }
    }

    init(frame: CGRect, session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay

        placeholder.image = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)
        placeholder.imageScaling = .scaleNone
        placeholder.contentTintColor = .secondaryLabelColor
        placeholder.setAccessibilityElement(false)
        addSubview(placeholder)

        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.backgroundColor = nil
        let host = CALayer()
        host.addSublayer(previewLayer)
        videoHost.layer = host
        videoHost.wantsLayer = true
        videoHost.isHidden = true
        videoHost.setAccessibilityElement(false)
        addSubview(videoHost)

        addSubview(ring)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Layers

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer.cornerRadius = bounds.width / 2
        layer.masksToBounds = true
        // Opaque, so the placeholder needs no Reduce Transparency fallback.
        layer.backgroundColor = NSColor.underPageBackgroundColor.withAlphaComponent(1).cgColor
        // The outer, dark half of the edge (drawn above the video); the ring adds the light half.
        layer.borderColor = NSColor.black.withAlphaComponent(highContrast ? 0.6 : 0.3).cgColor
        layer.borderWidth = pixel
    }

    override func layout() {
        super.layout()
        placeholder.frame = bounds
        // Only when it changes: setting it invalidates the image view's layout.
        let symbolSize = (bounds.width * 0.24).rounded()
        if symbolSize != placeholderSymbolSize {
            placeholderSymbolSize = symbolSize
            placeholder.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .regular)
        }
        videoHost.frame = bounds
        ring.frame = bounds.insetBy(dx: pixel, dy: pixel)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        previewLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var pixel: CGFloat { 1 / max(window?.backingScaleFactor ?? 2, 1) }

    /// Mirrors the camera like a selfie view. The connection does it when it can (it exists once
    /// the camera runs); otherwise the layer is flipped.
    func mirrorVideo() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
            previewLayer.setAffineTransform(.identity)
        } else {
            previewLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        }
        CATransaction.commit()
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Only the round part takes clicks; the transparent corners don't.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return CameraGeometry.circleContains(local, diameter: bounds.width) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = controller?.makeMenu() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        controller?.dragBegan()
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.dragMoved()
    }

    override func mouseUp(with event: NSEvent) {
        controller?.dragEnded()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.makeMenu()
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "Camera" }
    override func accessibilityChildren() -> [Any]? { [] }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = controller?.makeMenu() else { return false }
        // Return to VoiceOver first; the menu tracks on its own.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            menu.popUp(positioning: nil, at: CGPoint(x: self.bounds.midX, y: self.bounds.midY), in: self)
        }
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        CameraGeometry.Corner.allCases.map { corner in
            NSAccessibilityCustomAction(name: corner.actionName) { [weak self] in
                self?.controller?.move(to: corner)
                return true
            }
        }
    }
}

/// The light inner half of the bubble's edge. Decoration only.
private final class CameraRingView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        guard let layer else { return }
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer.cornerRadius = bounds.width / 2
        layer.borderColor = NSColor.white.withAlphaComponent(highContrast ? 0.85 : 0.5).cgColor
        layer.borderWidth = 1 / max(window?.backingScaleFactor ?? 2, 1)
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }
}
