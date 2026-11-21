import AppKit
import GustyCore

/// Scrolling capture: the user scrolls the content inside a region by hand (no synthetic events,
/// so no Accessibility permission), while frames are grabbed and stitched live.
@MainActor
public enum ScrollingCapture {
    private static var active: ScrollCaptureController?

    /// Guides the user to scroll inside `rect`, grabbing frames via `frameProvider`, and returns the
    /// stitched capture (kind .scrolling), or nil if cancelled / nothing captured.
    public static func run(
        rect: CGRect, screen: NSScreen,
        frameProvider: @escaping @MainActor (CGRect, NSScreen) async throws -> CGImage
    ) async -> Capture? {
        // Only one scrolling capture at a time; a new request replaces an abandoned one.
        active?.cancel()
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let controller = ScrollCaptureController(rect: rect, screen: screen, frameProvider: frameProvider)
        active = controller
        let capture = await controller.run()
        if active === controller { active = nil }
        return capture
    }
}

/// What the stitching worker reports after each frame.
struct StitchUpdate: @unchecked Sendable {   // CGImage is immutable; safe to hand across actors.
    var outcome: ScrollStitchSession.Outcome
    var height: Int
    var keptFrames: Int
    var isFull: Bool
    var preview: CGImage?
    var previewIsCropped: Bool
}

/// Owns the stitch session off the main thread. Stitching is incremental and previews are
/// rendered at most every `previewInterval`, so the main thread only receives small images.
actor StitchWorker {
    static let previewInterval: Duration = .milliseconds(200)

    private let session: ScrollStitchSession
    private var lastPreview: ContinuousClock.Instant?
    private var previewIsStale = false

    init(maxHeight: Int = ScrollStitchSession.defaultMaxHeight) {
        session = ScrollStitchSession(maxHeight: maxHeight)
    }

    func add(_ frame: CGImage, previewPixelSize: CGSize) -> StitchUpdate {
        let outcome = session.addFrame(frame)
        if outcome.keptFrame { previewIsStale = true }

        var preview: CGImage?
        let now = ContinuousClock.now
        let due = lastPreview.map { now - $0 >= StitchWorker.previewInterval } ?? true
        if previewIsStale, due || session.isFull {
            preview = session.preview(maxPixelWidth: Int(previewPixelSize.width), maxPixelHeight: Int(previewPixelSize.height))
            lastPreview = now
            previewIsStale = false
        }
        let visible = PreviewGeometry(
            sourceWidth: session.width, sourceHeight: session.height,
            maxWidth: Int(previewPixelSize.width), maxHeight: Int(previewPixelSize.height)
        )
        return StitchUpdate(
            outcome: outcome, height: session.height, keptFrames: session.keptFrameCount,
            isFull: session.isFull, preview: preview, previewIsCropped: visible.firstVisibleRow > 0
        )
    }

    func result() -> StitchedImage {
        StitchedImage(image: session.result())
    }
}

/// The final stitched image, handed back from `StitchWorker` (CGImage is immutable).
struct StitchedImage: @unchecked Sendable {
    var image: CGImage?
}

/// Runs one scrolling capture: shows the outline and panel, grabs and stitches frames until the
/// user clicks Done (or Cancel), then tears everything down.
@MainActor
final class ScrollCaptureController {
    /// Frame interval. A tick is skipped while the previous grab + stitch is still running.
    static let tick: Duration = .milliseconds(120)
    /// Consecutive grab failures before giving up.
    static let failureLimit = 3
    /// Consecutive unmatched frames before suggesting the user scroll back.
    static let lostTrackPatience = 4
    /// Consecutive frames of another pixel size before concluding the display changed.
    static let sizeMismatchLimit = 2

    let rect: CGRect
    let screen: NSScreen
    /// The display as it was when the capture started (frames only line up while it stays so).
    private let display: DisplayState
    private let frameProvider: @MainActor (CGRect, NSScreen) async throws -> CGImage
    let model = ScrollCaptureModel()
    private let worker = StitchWorker()

    private var outline: RegionOutlineWindow?
    private var panel: ScrollControlPanel?
    private var loop: Task<Void, Never>?
    private var continuation: CheckedContinuation<Capture?, Never>?
    private var isFinished = false
    private var lostTrackStreak = 0
    private var sizeMismatchStreak = 0
    private var screenObserver: NSObjectProtocol?

    init(rect: CGRect, screen: NSScreen, frameProvider: @escaping @MainActor (CGRect, NSScreen) async throws -> CGImage) {
        self.rect = rect
        self.screen = screen
        self.display = DisplayState(screen)
        self.frameProvider = frameProvider
    }

    func run() async -> Capture? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            begin()
        }
    }

    // MARK: Lifecycle

    private func begin() {
        model.onCancel = { [weak self] in self?.cancel() }
        model.onDone = { [weak self] in self?.done() }
        showWindows()
        observeScreens()
        announceForAccessibility("Scrolling capture started. Scroll down slowly, then press Return when you're done.")
        loop = Task { [weak self] in await self?.captureLoop() }
    }

    func done() {
        guard !isFinished, model.status != .finishing, model.hasFrames else { return }
        model.status = .finishing
        let loop = self.loop
        self.loop = nil
        loop?.cancel()
        Task { [weak self] in
            await loop?.value          // let an in-flight frame land first
            guard let self, !self.isFinished else { return }
            let stitched = await self.worker.result()   // assembled off the main thread
            self.finish(with: stitched.image)
        }
    }

    func cancel() {
        guard !isFinished else { return }
        loop?.cancel()
        loop = nil
        isFinished = true
        stopObservingScreens()
        closeWindows()
        continuation?.resume(returning: nil)
        continuation = nil
    }

    private func finish(with image: CGImage?) {
        guard !isFinished else { return }
        isFinished = true
        stopObservingScreens()
        closeWindows()
        var capture: Capture?
        if let image {
            let scale = CaptureScale.resolve(imageWidth: image.width, regionWidth: rect.width, backingScale: screen.backingScaleFactor)
            capture = Capture(image: image, scale: scale, kind: .scrolling, sourceRect: rect)
        } else {
            Toast.show("Nothing was captured", symbol: "exclamationmark.triangle", on: screen)
        }
        continuation?.resume(returning: capture)
        continuation = nil
    }

    // MARK: Frame loop

    private func captureLoop() async {
        let clock = ContinuousClock()
        var failures = 0
        while !Task.isCancelled {
            let started = clock.now
            do {
                let frame = try await frameProvider(rect, screen)
                let update = await worker.add(frame, previewPixelSize: previewPixelSize)
                failures = 0
                apply(update)
                if update.isFull {
                    reachedLimit()
                    return
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                failures += 1
                if failures >= Self.failureLimit {
                    stop(after: error)
                    return
                }
            }
            let remaining = Self.tick - (clock.now - started)
            if remaining > .zero {
                try? await Task.sleep(for: remaining)
            }
        }
    }

    private var previewPixelSize: CGSize {
        let scale = max(panel?.backingScaleFactor ?? screen.backingScaleFactor, 1)
        return CGSize(
            width: ScrollCapturePanelView.contentWidth * scale,
            height: ScrollCapturePanelView.previewHeight * scale
        )
    }

    private func apply(_ update: StitchUpdate) {
        guard !isFinished, model.status != .finishing else { return }
        model.pixelHeight = update.height
        model.hasFrames = update.keptFrames > 0
        if let preview = update.preview {
            model.preview = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
            model.previewIsCropped = update.previewIsCropped
        }

        let previous = model.status
        if update.outcome != .sizeMismatch { sizeMismatchStreak = 0 }
        switch update.outcome {
        case .started, .appended, .trimmed:
            lostTrackStreak = 0
            model.status = .capturing
        case .noMovement, .limitReached, .unreadable:
            break
        case .scrolledBack:
            lostTrackStreak = 0
            model.status = .scrolledBack
        case .lostTrack:
            lostTrackStreak += 1
            if lostTrackStreak >= Self.lostTrackPatience { model.status = .lostTrack }
        case .sizeMismatch:
            // Frames come back at another pixel size only when the display's resolution or
            // scaling changed; none of them will ever line up again.
            sizeMismatchStreak += 1
            if sizeMismatchStreak >= Self.sizeMismatchLimit { displayChanged() }
            return
        }
        if model.status != previous, model.hint.isWarning {
            announceForAccessibility(model.hint.text)
        }
    }

    private func reachedLimit() {
        Toast.show("Reached the maximum capture length", symbol: "arrow.down.to.line", on: screen)
        done()
    }

    private func stop(after error: Error) {
        Toast.showError(error)
        if model.hasFrames {
            model.status = .stopped
        } else {
            cancel()
        }
    }

    // MARK: Display changes

    private func observeScreens() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensDidChange() }
        }
    }

    private func stopObservingScreens() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    private func screensDidChange() {
        let current = NSScreen.screens.first { $0.displayID == display.displayID }
        if display.hasChanged(comparedWith: current.map(DisplayState.init)) { displayChanged() }
    }

    /// The display was disconnected, rearranged, resized or rescaled: the region no longer shows
    /// the same content at the same size, so stop grabbing frames and keep what was stitched.
    private func displayChanged() {
        guard !isFinished, model.status != .finishing, model.status != .displayChanged else { return }
        loop?.cancel()
        loop = nil
        outline?.window.orderOut(nil)     // it no longer surrounds what was being captured
        guard model.hasFrames else {
            Toast.show("Scrolling capture stopped because the display changed.", symbol: "display")
            cancel()
            return
        }
        model.status = .displayChanged
        keepPanelOnScreen()
        announceForAccessibility(model.hint.text)
    }

    /// Brings the panel back onto a screen if the change left it outside every one.
    private func keepPanelOnScreen() {
        guard let panel else { return }
        let frame = panel.frame
        guard !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }),
              let target = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = target.visibleFrame
        panel.setFrameOrigin(CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
    }

    // MARK: Windows

    private func showWindows() {
        let outline = RegionOutlineWindow(around: rect)
        outline.show()
        self.outline = outline

        let panel = ScrollControlPanel(contentRect: .zero, canBecomeKey: true)
        panel.onCancel = { [weak self] in self?.cancel() }
        panel.isMovableByWindowBackground = true
        panel.setSwiftUIContent(ScrollCapturePanelView(model: model))
        let placement = PanelPlacement.place(panel.frame.size, beside: rect, in: screen.visibleFrame)
        panel.setFrameOrigin(placement.origin)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.duration(0.2)
            panel.animator().alphaValue = 1
        }
        self.panel = panel
    }

    private func closeWindows() {
        let windows: [NSWindow] = [panel, outline?.window].compactMap { $0 }
        panel = nil
        outline = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.duration(0.15)
            for window in windows { window.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated {
                for window in windows { window.orderOut(nil) }
            }
        })
    }
}
