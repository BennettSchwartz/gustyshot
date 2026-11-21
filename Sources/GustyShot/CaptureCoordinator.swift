import AppKit
import GustyAnnotate
import GustyCapture
import GustyCore
import GustyHistory
import GustyPin
import GustyQuickAccess
import GustyRecord
import GustyScroll
import GustySettings
import GustyText

/// Runs every menu / hotkey action and delivers the results (see docs/ARCHITECTURE.md, "Capture flow").
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    /// True while a selection overlay, countdown or scrolling panel is on screen (new captures
    /// are ignored meanwhile; "Capture & Record Options" still stops a running recording).
    private(set) var isBusy = false

    /// True while Capture Text is waiting for Vision (a second one isn't started meanwhile).
    private var isRecognizingText = false
    /// The latest delivery's publish step. Deliveries prepare and encode in parallel, but each
    /// publishes (clipboard, history, Quick Access) only after the one before it, in capture order.
    private var lastDelivery: Task<Void, Never>?
    /// Recordings handed over by the recorder whose delivery (move to the save folder, history,
    /// Quick Access) hasn't finished yet. Quitting waits for these.
    private(set) var pendingRecordingDeliveries = 0

    private var didRequestPermission = false
    private let log = Log.make("app")

    private init() {}

    // MARK: Actions

    func perform(_ action: HotkeyAction) {
        switch action {
        case .openHistory:
            HistoryWindow.show()
            return
        case .pinFromClipboard:
            pinFromClipboard()
            return
        case .recordScreen where ScreenRecorder.shared.isBusy:
            ScreenRecorder.shared.stop()
            return
        case .captureText where isRecognizingText:
            // Still busy with the previous one (the first recognition after installing can take
            // a while): say so instead of starting a second.
            Self.showRecognizingToast()
            return
        default:
            break
        }

        guard !isBusy else {
            log.debug("Ignoring \(action.rawValue, privacy: .public): another capture is in progress")
            return
        }
        guard ensurePermission() else { return }

        // Set synchronously so a second shortcut press can't start a parallel capture.
        isBusy = true
        Task { await run(action) }
    }

    /// Screen Recording is required for every capture. Without it, ask macOS once per launch (so
    /// GustyShot appears in System Settings) and explain the next step in the onboarding window.
    private func ensurePermission() -> Bool {
        guard !ScreenCapture.hasPermission() else { return true }
        if !didRequestPermission {
            didRequestPermission = true
            ScreenCapture.requestPermission()
        }
        OnboardingWindow.show()
        return false
    }

    /// What the interactive part of an action produced.
    private enum Product {
        case capture(Capture)
        case text(Capture)
        case recordingRegion(CGRect, NSScreen)
        case nothing
    }

    private func run(_ action: HotkeyAction) async {
        let product: Product
        do {
            product = try await acquire(action)
        } catch {
            isBusy = false
            handle(error)
            return
        }
        // The overlay / countdown / scrolling panel is gone: new captures may start.
        isBusy = false

        switch product {
        case .capture(let capture):
            await deliver(capture)
        case .text(let capture):
            await recognizeText(in: capture)
        case .recordingRegion(let rect, let screen):
            do {
                // `start` removes the camera bubble itself on every path that throws.
                try await ScreenRecorder.shared.start(rect: rect, screen: screen)
            } catch {
                handle(error)
            }
        case .nothing:
            break
        }
    }

    /// Runs the interactive part of `action` (selection, countdown, scrolling) and grabs the pixels.
    private func acquire(_ action: HotkeyAction) async throws -> Product {
        switch action {
        case .captureArea:
            return product(await CaptureSelection.capture(mode: .areaOrWindow))

        case .captureWindow:
            return product(await CaptureSelection.capture(mode: .window))

        case .captureFullscreen:
            return .capture(try await ScreenCapture.captureScreen(NSScreen.underMouse))

        case .capturePreviousArea:
            if let rect = Prefs.lastCaptureRect, ScreenGeometry.screen(for: rect) != nil {
                return .capture(try await ScreenCapture.captureRect(rect))
            }
            // Nothing remembered (or that display is gone): fall back to a normal area capture.
            return product(await CaptureSelection.capture(mode: .areaOrWindow))

        case .captureText:
            guard let capture = await CaptureSelection.capture(mode: .area) else { return .nothing }
            return .text(capture)

        case .captureScrolling:
            guard let selection = await CaptureSelection.selectRegion(
                confirmTitle: "Start Scrolling Capture",
                confirmSymbol: "arrow.up.and.down.text.horizontal"
            ) else { return .nothing }
            let capture = await ScrollingCapture.run(
                rect: selection.rect,
                screen: selection.screen,
                frameProvider: { rect, screen in try await ScreenCapture.captureImage(of: rect, on: screen) }
            )
            return product(capture)

        case .selfTimer:
            let screen = NSScreen.underMouse
            guard await Countdown.run(seconds: Prefs.selfTimerSeconds, on: screen) else { return .nothing }
            return .capture(try await ScreenCapture.captureScreen(screen, kind: .timer))

        case .recordScreen:
            // The capture toolbar: screenshots as well as recordings, opening in a record mode.
            switch await CaptureSelection.runCaptureToolbar() {
            case .capture(let capture)?:
                return .capture(capture)
            case let .record(rect, screen)?:
                return .recordingRegion(rect, screen)
            case nil:
                return .nothing
            }

        case .pinFromClipboard, .openHistory:
            return .nothing   // handled synchronously in `perform`
        }
    }

    private func product(_ capture: Capture?) -> Product {
        capture.map(Product.capture) ?? .nothing
    }

    private func pinFromClipboard() {
        if let capture = CaptureExporter.imageFromClipboard() {
            Pins.pin(capture)
        } else {
            Sounds.playError()
            Toast.show("No image on the clipboard", symbol: "doc.on.clipboard")
        }
    }

    private func handle(_ error: Error) {
        if error is CancellationError { return }
        if let gusty = error as? GustyError {
            switch gusty {
            case .cancelled:
                return
            case .permissionDenied:
                OnboardingWindow.show()
                return
            default:
                break
            }
        }
        Toast.showError(error)
    }

    // MARK: Text

    static let recognizingMessage = "Recognizing text…"

    /// The progress toast stays up until the result (or `Toast.dismiss`) replaces it: the first
    /// recognition after installing takes ~40 s while Vision prepares its models (see
    /// `TextRecognitionWarmUp`). The long duration is only a safety net.
    private static func showRecognizingToast() {
        Toast.show(recognizingMessage, symbol: "text.viewfinder", duration: 600)
    }

    private func recognizeText(in capture: Capture) async {
        isRecognizingText = true
        defer { isRecognizingText = false }
        let progress = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(900))
            try Task.checkCancellation()
            Self.showRecognizingToast()
        }

        let result: TextRecognizer.Result
        do {
            result = try await TextRecognizer.recognize(in: capture.image)
        } catch {
            progress.cancel()
            Toast.dismiss(Self.recognizingMessage)
            handle(error)
            return
        }
        progress.cancel()

        // Each outcome shows a toast, which replaces the progress toast.
        let text = Self.clipboardText(for: result)
        guard !text.isEmpty else {
            Sounds.playError()
            Toast.show("No text found", symbol: "text.viewfinder")
            return
        }
        CaptureExporter.copyText(text)
        Sounds.playCapture()
        Toast.show("Text copied", symbol: "doc.on.doc")
    }

    /// Recognized text, then any barcode / QR payloads that aren't already part of it.
    static func clipboardText(for result: TextRecognizer.Result) -> String {
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let codes = result.barcodes.filter { !$0.isEmpty && !text.contains($0) }
        return ([text] + codes).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: Delivery

    /// sound → save → clipboard → history → editor or Quick Access.
    ///
    /// A new capture can start while the previous one is still being delivered (`isBusy` clears
    /// once the overlay closes). Preparation and encoding run in parallel, but publishing waits
    /// for the previous delivery, so the clipboard ends up holding the newest capture and Quick
    /// Access stacks them in order.
    func deliver(_ original: Capture) async {
        Sounds.playCapture()
        let previous = lastDelivery
        let delivery = Task { await self.prepareAndPublish(original, after: previous) }
        lastDelivery = delivery
        await delivery.value
        if lastDelivery == delivery { lastDelivery = nil }
    }

    private func prepareAndPublish(_ original: Capture, after previous: Task<Void, Never>?) async {
        // With the thumbnail showing, the save waits until it goes away (Copy on it skips the save).
        let savesLater = Prefs.savesWhenThumbnailCloses(save: Prefs.afterCaptureSave,
                                                        showThumbnail: Prefs.afterCaptureShowQuickAccess,
                                                        openEditor: Prefs.afterCaptureOpenEditor)
        let shouldSave = Prefs.afterCaptureSave && !savesLater
        let shouldCopy = Prefs.afterCaptureCopyToClipboard
        // Everything slow runs off the main thread: resampling for "Save Retina at 1x", then
        // encoding the file and the clipboard data in parallel.
        let capture = await Task.detached(priority: .userInitiated) { original.applyingOutputPreferences() }.value
        let saveTask: Task<URL, Error>? = shouldSave
            ? Task.detached(priority: .userInitiated) { try CaptureExporter.save(capture) }
            : nil
        let clipboardTask: Task<ClipboardImage, Never>? = shouldCopy
            ? Task.detached(priority: .userInitiated) { ClipboardImage(capture) }
            : nil

        var savedURL: URL?
        if let saveTask {
            do {
                savedURL = try await saveTask.value
            } catch {
                Toast.showError(error)
            }
        }
        let clipboard = await clipboardTask?.value

        await previous?.value

        var copied = false
        if let clipboard {
            copied = clipboard.write(to: .general)
        }

        HistoryStore.shared.record(capture, savedURL: savedURL)

        let message = Self.feedback(saved: savedURL != nil, copied: copied, noun: "Screenshot")
        if Prefs.afterCaptureOpenEditor {
            AnnotationEditor.open(capture, sourceURL: savedURL)
        } else if Prefs.afterCaptureShowQuickAccess {
            QuickAccess.shared.show(capture, savedURL: savedURL, savesOnClose: savesLater)
            // The thumbnail never takes focus, so VoiceOver wouldn't otherwise hear about it.
            announceForAccessibility(Self.quickAccessAnnouncement(feedback: message, noun: "Screenshot"))
        } else if let message {
            // No thumbnail or editor: still confirm that something happened.
            Toast.show(message, symbol: "checkmark.circle")
        }
    }

    /// Delivers a finished recording in the background, counted in `pendingRecordingDeliveries`
    /// from this call until it's done, so quitting right after Stop can wait for it.
    func startDeliveringRecording(_ result: RecordingResult) {
        pendingRecordingDeliveries += 1
        Task {
            await deliverRecording(result)
            pendingRecordingDeliveries -= 1
        }
    }

    func deliverRecording(_ original: RecordingResult) async {
        var result = original
        var savedURL: URL?
        // As with screenshots, the thumbnail holds the save back until it goes away.
        let savesLater = Prefs.savesWhenThumbnailCloses(save: Prefs.afterCaptureSave,
                                                        showThumbnail: Prefs.afterCaptureShowQuickAccess,
                                                        openEditor: false)
        if Prefs.afterCaptureSave, !savesLater {
            let source = result.url
            let date = result.date
            do {
                let moved = try await Task.detached(priority: .userInitiated) {
                    try CaptureExporter.moveRecordingToSaveFolder(source, date: date)
                }.value
                savedURL = moved
                result.url = moved
            } catch {
                Toast.showError(error)
            }
        }

        let copied = Prefs.afterCaptureCopyToClipboard
        if copied {
            CaptureExporter.copyFile(result.url)
        }

        HistoryStore.shared.record(result, savedURL: savedURL)

        let message = Self.feedback(saved: savedURL != nil, copied: copied, noun: "Recording")
        if Prefs.afterCaptureShowQuickAccess {
            QuickAccess.shared.show(recording: result, savedURL: savedURL, savesOnClose: savesLater)
            announceForAccessibility(Self.quickAccessAnnouncement(feedback: message, noun: "Recording"))
        } else if let message {
            Toast.show(message, symbol: "checkmark.circle")
        }
    }

    /// Confirmation text (toast and VoiceOver): what happened to the capture, or nil when nothing
    /// was kept anywhere.
    static func feedback(saved: Bool, copied: Bool, noun: String) -> String? {
        switch (saved, copied) {
        case (true, true): "\(noun) saved and copied"
        case (true, false): "\(noun) saved"
        case (false, true): "\(noun) copied"
        case (false, false): Prefs.historyEnabled ? "\(noun) added to history" : nil
        }
    }

    /// What VoiceOver hears when the Quick Access thumbnail appears.
    static func quickAccessAnnouncement(feedback: String?, noun: String) -> String {
        "\(feedback ?? "\(noun) taken"). Thumbnail shown in the corner of the screen."
    }
}
