import AppKit
import AVFoundation
import GustyCore
import SwiftUI

/// One floating thumbnail: owns its panel, runs its actions and manages its auto-close timer.
@MainActor
final class QuickAccessCard: NSObject {
    enum Source: Sendable {
        case capture(Capture)
        case recording(RecordingResult)
    }

    /// Reasons the auto-close countdown is paused.
    private enum Hold: Hashable {
        case hover, menu, busy, drag
        /// The card has keyboard focus.
        case focus
        /// VoiceOver is running: a card must not vanish before it can be reached.
        case voiceOver
    }

    private(set) var source: Source
    private(set) var savedURL: URL?
    let model: QuickAccessCardModel
    let panel: QuickAccessPanel
    private let surface = CardInteractionSurface()
    private weak var stack: QuickAccess?

    /// Where the stack wants this card; set by `QuickAccess.layout`.
    var targetFrame: CGRect = .zero
    var panelSize: CGSize { QuickAccessMetrics.panelSize(for: model.thumbnailSize) }
    private(set) var isClosing = false

    private var holds: Set<Hold> = []
    private var countdown = PausableCountdown(duration: Prefs.quickAccessAutoCloseDelay)
    private var countdownTask: Task<Void, Never>?
    private var flickBaseFrame: CGRect?
    /// The drag-out copy of an unsaved screenshot, once written.
    private var temporaryFileURL: URL?
    /// The background write of `temporaryFileURL`.
    private var temporaryFileTask: Task<URL, Error>?
    /// The clipboard's change count when it last held this (unsaved) recording's file, so saving
    /// can make the clipboard follow the moved file.
    private var recordingClipboardChangeCount: Int?
    private var isSaving = false
    /// The capture isn't saved yet and saves when the card goes away, unless Copy takes it to the
    /// clipboard instead (`QuickAccess.show(_:savedURL:savesOnClose:)`).
    private var savesOnClose: Bool
    var holdsSave: Bool { savesOnClose }

    /// The unsaved recording this card plays, copies and saves from the temporary folder.
    var temporaryFileInUse: URL? {
        guard savedURL == nil, case .recording(let recording) = source else { return nil }
        return recording.url
    }

    // MARK: Init

    init(capture: Capture, savedURL: URL?, savesOnClose: Bool, stack: QuickAccess) {
        source = .capture(capture)
        self.savedURL = savedURL
        self.savesOnClose = savesOnClose && savedURL == nil
        self.stack = stack
        let thumbSize = QuickAccessMetrics.thumbnailSize(for: capture.pointSize)
        model = QuickAccessCardModel(
            kind: .screenshot,
            thumbnailSize: thumbSize,
            image: capture.makeNSImage(),
            isSaved: savedURL != nil,
            accessibilityLabel: QuickAccessText.screenshotLabel(pixelSize: capture.pixelSize)
        )
        panel = QuickAccessPanel(contentRect: CGRect(origin: .zero, size: QuickAccessMetrics.panelSize(for: thumbSize)))
        super.init()
        configurePanel()
        prepareCaptureAssets(capture)
    }

    init(recording: RecordingResult, savedURL: URL?, savesOnClose: Bool, stack: QuickAccess) {
        source = .recording(recording)
        self.savedURL = savedURL
        self.savesOnClose = savesOnClose && savedURL == nil
        self.stack = stack
        let aspectSource = recording.thumbnail.map { CGSize(width: $0.width, height: $0.height) } ?? recording.pixelSize
        let thumbSize = QuickAccessMetrics.thumbnailSize(for: Self.pointSize(forPixels: aspectSource))
        model = QuickAccessCardModel(
            kind: .recording(duration: recording.duration),
            thumbnailSize: thumbSize,
            image: recording.thumbnail.map { NSImage(cgImage: $0, size: thumbSize) },
            isSaved: savedURL != nil,
            accessibilityLabel: QuickAccessText.recordingLabel(duration: recording.duration, pixelSize: recording.pixelSize)
        )
        panel = QuickAccessPanel(contentRect: CGRect(origin: .zero, size: QuickAccessMetrics.panelSize(for: thumbSize)))
        super.init()
        configurePanel()
        if recording.thumbnail == nil { loadRecordingThumbnail(from: savedURL ?? recording.url) }
        // With "Copy to clipboard" on, the app copies a finished recording right before showing
        // its card (`deliverRecording`); when it wasn't saved, that entry points into the
        // temporary folder that Save moves it out of.
        if savedURL == nil, Prefs.afterCaptureCopyToClipboard {
            recordingClipboardChangeCount = FileClipboard.fileChangeCount
        }
    }

    private static func pointSize(forPixels size: CGSize) -> CGSize {
        // Recordings are shown at a nominal 2x; only the aspect ratio matters for the card.
        CGSize(width: max(size.width, 1) / 2, height: max(size.height, 1) / 2)
    }

    private func configurePanel() {
        if NSWorkspace.shared.isVoiceOverEnabled { holds.insert(.voiceOver) }
        surface.delegate = self
        panel.card = self
        let view = QuickAccessCardView(model: model, surface: surface) { [weak self] action in
            self?.perform(action)
        }
        let hosting = FirstMouseHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.frame = CGRect(origin: .zero, size: panelSize)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.title = model.isRecording ? "Recording Thumbnail" : "Screenshot Thumbnail"
        panel.setAccessibilityLabel(model.accessibilityLabel)
    }

    /// Downsamples the display image and, for an unsaved screenshot, writes the drag-out file —
    /// both in the background and in parallel, so the file is usually ready by the first drag.
    private func prepareCaptureAssets(_ capture: Capture) {
        if savedURL == nil { _ = temporaryFileTask(for: capture) }
        let maxPixel = Int(max(QuickAccessMetrics.maxThumbnail.width, QuickAccessMetrics.maxThumbnail.height) * 3)
        let size = model.thumbnailSize
        Task { [weak self] in
            let thumb = await Task.detached(priority: .userInitiated) { () -> Capture? in
                guard let small = ImageOps.thumbnail(capture.image, maxPixel: maxPixel) else { return nil }
                return Capture(image: small, scale: 1, kind: capture.kind)
            }.value
            if let thumb { self?.model.image = NSImage(cgImage: thumb.image, size: size) }
        }
    }

    /// The background PNG write of the drag-out file, started on first use. Never encodes on the
    /// main thread: a full-screen Retina capture takes about a second to encode.
    private func temporaryFileTask(for capture: Capture) -> Task<URL, Error> {
        if let temporaryFileTask { return temporaryFileTask }
        let task = Task.detached(priority: .userInitiated) { try CaptureExporter.temporaryFile(for: capture) }
        temporaryFileTask = task
        Task { [weak self] in
            guard let url = try? await task.value else { return }
            self?.temporaryFileURL = url
        }
        return task
    }

    private func loadRecordingThumbnail(from url: URL) {
        let size = model.thumbnailSize
        Task { [weak self] in
            let frame = await Self.firstFrame(of: url, maxPixel: Int(QuickAccessMetrics.maxThumbnail.width * 3))
            if let frame { self?.model.image = NSImage(cgImage: frame.image, size: size) }
        }
    }

    /// The first frame of a video, wrapped in a `Capture` so it can cross actors safely.
    private nonisolated static func firstFrame(of url: URL, maxPixel: Int) async -> Capture? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return Capture(image: image, scale: 1, kind: .recording)
    }

    // MARK: Files

    /// The file this card represents on disk, if any: the saved copy, or the recording itself.
    private var fileURL: URL? {
        if let savedURL, FileManager.default.fileExists(atPath: savedURL.path) { return savedURL }
        if case .recording(let recording) = source { return recording.url }
        return nil
    }

    private var capture: Capture? {
        if case .capture(let capture) = source { return capture }
        return nil
    }

    private var historyID: UUID {
        switch source {
        case .capture(let capture): capture.id
        case .recording(let recording): recording.id
        }
    }

    // MARK: Presentation

    /// Slides the card in from the stack's screen edge (fades in with Reduce Motion).
    func present(at frame: CGRect, visible: CGRect, side: QuickAccessSide) {
        targetFrame = frame
        if Motion.reduced {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            }
        } else {
            panel.setFrame(QuickAccessLayout.offscreenFrame(for: frame, in: visible, side: side), display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.34
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().setFrame(frame, display: true)
                panel.animator().alphaValue = 1
            }, completionHandler: { [weak self] in
                // The card may have landed under a resting pointer.
                MainActor.assumeIsolated { self?.surface.syncHoverWithPointer() }
            })
        }
        startCountdownIfNeeded()
    }

    /// Moves the card to a new stack position.
    func move(to frame: CGRect, animated: Bool) {
        guard frame != targetFrame || panel.frame != frame else { return }
        targetFrame = frame
        guard flickBaseFrame == nil else { return }   // the user is holding it; settle on release
        if animated, !Motion.reduced {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.28
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().setFrame(frame, display: true)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.surface.syncHoverWithPointer() }
            })
        } else {
            panel.setFrame(frame, display: true)
            surface.syncHoverWithPointer()
        }
    }

    /// Animates the card off toward the edge (or fades it) and closes its panel. A capture the card
    /// was holding back saves now. An unsaved recording on the clipboard stays on disk while the
    /// clipboard holds it.
    func dismiss(visible: CGRect, side: QuickAccessSide) {
        guard !isClosing else { return }
        isClosing = true
        if saveIfPending() == nil, savedURL == nil, case .recording(let recording) = source,
           let changeCount = recordingClipboardChangeCount {
            stack?.keepWhileOnClipboard(recording.url, changeCount: changeCount)
        }
        countdownTask?.cancel()
        countdownTask = nil
        let panel = self.panel
        let destination = QuickAccessLayout.offscreenFrame(for: panel.frame, in: visible, side: side)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.reduced ? 0.15 : 0.26
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            if !Motion.reduced { panel.animator().setFrame(destination, display: true) }
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.close()
            }
        })
    }

    private func close() {
        stack?.remove(self)
    }

    // MARK: Keyboard focus

    /// Gives the card keyboard focus: Esc closes it, Return runs its default action, ⌘C copies,
    /// ⌘S saves, ⌘W closes, Tab moves between its buttons and ↑/↓ move to the other cards.
    func focus() {
        guard !isClosing else { return }
        panel.focus()
    }

    /// Moves keyboard focus to the card `offset` places newer (positive) or older in the stack.
    func focusNeighbour(offset: Int) {
        stack?.focusCard(offset: offset, from: self)
    }

    /// Called by the panel when it becomes or resigns key.
    func keyFocusChanged(_ isKey: Bool) {
        model.isFocused = isKey && !isClosing
        isKey ? hold(.focus) : release(.focus)
    }

    /// While VoiceOver runs, cards stay until they're dismissed instead of closing on a timer.
    func voiceOverChanged(_ isRunning: Bool) {
        isRunning ? hold(.voiceOver) : release(.voiceOver)
    }

    // MARK: Auto-close

    private func hold(_ reason: Hold) {
        holds.insert(reason)
        countdown.pause(now: Date())
        countdownTask?.cancel()
        countdownTask = nil
    }

    private func release(_ reason: Hold) {
        holds.remove(reason)
        startCountdownIfNeeded()
    }

    private func startCountdownIfNeeded() {
        guard !isClosing, holds.isEmpty, Prefs.quickAccessAutoClose, countdownTask == nil else { return }
        let delay = countdown.resume(now: Date())
        countdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.holds.isEmpty, !self.isClosing else { return }
            self.countdownTask = nil
            self.close()
        }
    }

    // MARK: Actions

    func perform(_ action: CardAction) {
        guard !isClosing else { return }
        switch action {
        case .copy: copyAndClose()
        case .save: save()
        case .showInFinder: showInFinder()
        case .annotate: annotate()
        case .pin: pin()
        case .exportGIF: exportGIF()
        case .play: play()
        case .close: close()
        }
    }

    /// Copy takes the capture to the clipboard instead of the save folder: the card closes, and the
    /// save it was holding back never happens. A capture that's saved already stays saved.
    private func copyAndClose() {
        savesOnClose = false
        copyToClipboard()
        close()
    }

    private func copyToClipboard() {
        switch source {
        case .capture(let capture):
            Task {
                if await CaptureExporter.copyToClipboard(capture) {
                    Toast.show("Copied", symbol: "doc.on.doc")
                } else {
                    Toast.showError(GustyError.encodingFailed)
                }
            }
        case .recording:
            guard let url = fileURL, FileManager.default.fileExists(atPath: url.path) else {
                return Toast.showError(GustyError.failed("The recording file can’t be found."))
            }
            recordingClipboardChangeCount = FileClipboard.copy(url)
            Toast.show("Copied", symbol: "doc.on.doc")
        }
    }

    private func save() {
        startSave(announce: true)
    }

    /// Starts the save the card holds back while it shows, if any.
    @discardableResult
    func saveIfPending() -> Task<URL?, Never>? {
        guard savesOnClose else { return nil }
        return startSave(announce: false)
    }

    /// Writes the capture to the save folder (or moves the recording there) in the background. The
    /// task ends with the saved file, or nil when saving failed. Returns nil when a save is already
    /// running. `announce`: confirm with a toast (an explicit Save), or save silently (the card
    /// went away).
    @discardableResult
    private func startSave(announce: Bool) -> Task<URL?, Never>? {
        guard !isSaving else { return nil }
        isSaving = true
        // This save replaces the one the card was holding back.
        let wasHolding = savesOnClose
        savesOnClose = false
        let id = historyID
        let source = self.source
        let stack = self.stack
        // Saving copies a recording into the save folder and leaves the original, which a drop or
        // a paste may still read, for the temporary-file sweep. If the clipboard still holds the
        // original (copied after capture or from this card), it moves to the saved copy.
        let copiedRecording = model.isRecording ? recordingClipboardChangeCount : nil
        let task = Task { [weak self] () -> URL? in
            defer { self?.isSaving = false }
            do {
                let url: URL = try await Task.detached(priority: .userInitiated) {
                    switch source {
                    case .capture(let capture):
                        return try CaptureExporter.save(capture)
                    case .recording(let recording):
                        return try CaptureExporter.copyRecordingToSaveFolder(recording.url, date: recording.date)
                    }
                }.value
                if let copiedRecording, let changeCount = FileClipboard.relocate(to: url, ifUnchangedSince: copiedRecording) {
                    self?.recordingClipboardChangeCount = changeCount
                }
                HistoryStore.shared.setSavedURL(url, forItemWithID: id)
                if announce { Toast.show(QuickAccessText.savedMessage(for: url), symbol: "checkmark.circle.fill") }
                guard let self else { return url }
                self.savedURL = url
                self.model.isSaved = true
                if case .recording(var recording) = self.source {
                    recording.url = url
                    self.source = .recording(recording)
                }
                return url
            } catch {
                Toast.showError(error)
                guard wasHolding else { return nil }
                if let self, !self.isClosing {
                    // Still unsaved: try again when the card goes away.
                    self.savesOnClose = true
                } else {
                    // The card went away: bring it back, so the capture can still be saved, copied
                    // or dragged out. It doesn't save again on its own, so a folder that keeps
                    // failing can't bring it back over and over.
                    switch source {
                    case .capture(let capture): stack?.show(capture, savedURL: nil)
                    case .recording(let recording): stack?.show(recording: recording, savedURL: nil)
                    }
                }
                return nil
            }
        }
        stack?.track(task)
        return task
    }

    private func showInFinder() {
        guard let savedURL, FileManager.default.fileExists(atPath: savedURL.path) else {
            self.savedURL = nil
            model.isSaved = false
            Toast.showError(GustyError.failed("The saved file can’t be found. Save it again to keep a copy."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([savedURL])
    }

    private func annotate() {
        guard let capture, let stack else { return }
        // The editor's Save overwrites the saved file, so a save the card holds back happens first.
        // The thumbnail comes back when the editor closes (with the edits, if they were saved).
        let pending = saveIfPending()
        let savedURL = fileURL
        close()
        Task {
            let url = await pending?.value ?? savedURL
            stack.handOffToEditor(capture, savedURL: url)
        }
    }

    private func pin() {
        guard let capture else { return }
        AppRouter.shared.pin(capture)
        close()
    }

    private func play() {
        guard let url = fileURL, FileManager.default.fileExists(atPath: url.path) else {
            return Toast.showError(GustyError.failed("The recording file can’t be found."))
        }
        NSWorkspace.shared.open(url)
    }

    private func exportGIF() {
        guard model.busyMessage == nil, case .recording(let recording) = source else { return }
        guard let videoURL = fileURL, FileManager.default.fileExists(atPath: videoURL.path) else {
            return Toast.showError(GustyError.failed("The recording file can’t be found."))
        }
        let wasSaved = savedURL != nil
        model.busyMessage = "Exporting GIF…"
        announceForAccessibility("Exporting GIF")
        hold(.busy)
        Task { [weak self] in
            defer {
                self?.model.busyMessage = nil
                self?.release(.busy)
            }
            do {
                let exported = try await AppRouter.shared.exportGIF(videoURL)
                var gifURL = exported
                if !wasSaved {
                    // The recording still lives in a temporary folder; keep the GIF somewhere the
                    // user will find it.
                    let date = recording.date
                    gifURL = try await Task.detached(priority: .userInitiated) {
                        try Self.moveToSaveFolder(exported, date: date)
                    }.value
                }
                Toast.show("GIF exported", symbol: "checkmark.circle.fill")
                NSWorkspace.shared.activateFileViewerSelecting([gifURL])
            } catch is CancellationError {
                return
            } catch {
                Toast.showError(error)
            }
        }
    }

    private nonisolated static func moveToSaveFolder(_ url: URL, date: Date) throws -> URL {
        let folder = SaveLocation.currentFolder()
        guard url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL else { return url }
        let base = FileNamer.baseName(template: Prefs.fileNameTemplate, date: date, kind: .recording)
        let destination = FileNamer.uniqueURL(in: folder, baseName: base, fileExtension: url.pathExtension.isEmpty ? "gif" : url.pathExtension)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

// MARK: - Pointer interaction

extension QuickAccessCard: CardInteractionDelegate {
    var interactionSide: QuickAccessSide { stack?.side ?? Prefs.quickAccessSide }

    func interactionHoverChanged(_ isHovered: Bool) {
        guard !isClosing else { return }
        model.isHovered = isHovered
        isHovered ? hold(.hover) : release(.hover)
    }

    func interactionClicked() {
        perform(model.defaultAction)
    }

    func interactionMenu() -> NSMenu? {
        guard !isClosing else { return nil }
        let menu = NSMenu()
        menu.delegate = self
        let busy = model.busyMessage != nil
        for action in model.primaryActions + model.secondaryActions {
            let enabled = !(busy && action == .exportGIF)
            menu.addItem(ClosureMenuItem(action.title, symbol: action.symbol, enabled: enabled) { [weak self] in
                self?.perform(action)
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Close", symbol: "xmark") { [weak self] in self?.close() })
        menu.addItem(ClosureMenuItem("Close All") { [weak self] in self?.stack?.dismissAll() })
        return menu
    }

    func interactionReadyFileURL() -> URL? {
        if let fileURL { return fileURL }
        guard let url = temporaryFileURL else { return nil }
        // The app's periodic temporary-file sweep can remove a long-lived card's copy; forget it
        // so `interactionFileURL()` writes it again (in the background) instead of handing out a
        // missing file.
        guard FileManager.default.fileExists(atPath: url.path) else {
            temporaryFileURL = nil
            temporaryFileTask = nil
            return nil
        }
        return url
    }

    func interactionFileURL() async -> URL? {
        if let url = interactionReadyFileURL() { return url }
        guard !isClosing, let capture else { return nil }
        // The background write hasn't finished yet: wait for it rather than encoding here.
        do {
            let url = try await temporaryFileTask(for: capture).value
            temporaryFileURL = url
            return url
        } catch {
            temporaryFileTask = nil   // let the next drag try again
            Toast.showError(error)
            return nil
        }
    }

    func interactionDragImage() -> (image: NSImage, frame: CGRect)? {
        guard let image = model.image else { return nil }
        return (image, QuickAccessMetrics.thumbnailRect(for: model.thumbnailSize))
    }

    func interactionFileDragBegan() {
        hold(.drag)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.15)
            panel.animator().alphaValue = 0.45
        }
    }

    func interactionFileDragEnded(dropped: Bool) {
        release(.drag)
        if dropped {
            close()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.duration(0.15)
                panel.animator().alphaValue = 1
            }
        }
    }

    func interactionFlickBegan() {
        hold(.drag)
        flickBaseFrame = panel.frame
    }

    func interactionFlickMoved(dx: CGFloat) {
        guard let base = flickBaseFrame else { return }
        let side = interactionSide
        var frame = base
        frame.origin.x += QuickAccessGesture.flickOffset(dx: dx, side: side)
        panel.setFrame(frame, display: true)
        let toward = QuickAccessGesture.towardEdge(frame.minX - base.minX, side: side)
        panel.alphaValue = QuickAccessGesture.flickAlpha(edgeOffset: toward, cardWidth: base.width)
    }

    func interactionFlickEnded(dx: CGFloat, velocityX: CGFloat) {
        guard let base = flickBaseFrame else { return }
        flickBaseFrame = nil
        let side = interactionSide
        let offset = QuickAccessGesture.towardEdge(QuickAccessGesture.flickOffset(dx: dx, side: side), side: side)
        let speed = QuickAccessGesture.towardEdge(velocityX, side: side)
        if QuickAccessGesture.shouldDismiss(edgeOffset: offset, edgeVelocity: speed, cardWidth: base.width) {
            close()
            return
        }
        let destination = targetFrame == .zero ? base : targetFrame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.duration(0.25)
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(destination, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.surface.syncHoverWithPointer() }
        })
        release(.drag)
    }
}

extension QuickAccessCard: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { hold(.menu) }
    func menuDidClose(_ menu: NSMenu) { release(.menu) }
}
