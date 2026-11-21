import AppKit
import GustyCore

/// Interactive pickers: the frozen-screen area/window picker, the live region picker and the capture
/// toolbar.
@MainActor
public enum CaptureSelection {
    public enum Mode {
        /// Drag out a rectangle.
        case area
        /// Click a window.
        case window
        /// Drag for an area, click (or press Space) for a window.
        case areaOrWindow
    }

    private static var isPresenting = false

    /// Frozen-screen picker. Returns nil when cancelled. Stores `Prefs.lastCaptureRect` for area captures.
    ///
    /// Every display is captured first and shown as a still image, so what the user selects is exactly
    /// what they saw when they pressed the shortcut (open menus, hover states, video frames).
    public static func capture(mode: Mode) async -> Capture? {
        guard !isPresenting else { return nil }
        isPresenting = true
        defer { isPresenting = false }

        let screens = NSScreen.screens
        let snapshots: [DisplaySnapshot]
        do {
            snapshots = try await ScreenCapture.snapshotDisplays(screens)
        } catch {
            report(error)
            return nil
        }
        let windows = mode == .area ? [] : WindowList.snapshot()

        let session = FrozenPickerSession(mode: mode, snapshots: snapshots, windows: windows)
        let outcome = await session.run()
        // The overlays are gone and GustyShot is still the active app. Focus goes back to the app the
        // user was in — except when this capture opens the editor: handing focus away now would turn the
        // editor's own activation, a moment later, into a request macOS may decline (the editor would
        // then open behind that app, without keyboard focus).
        let keepsFocus = opensEditor(mode)
        switch outcome {
        case .cancelled:
            session.restoreFocus()
            return nil

        case let .area(rect, snapshot):
            if !keepsFocus { session.restoreFocus() }
            let pixels = ScreenGeometry.pixelRect(rect, on: snapshot.screen, scale: snapshot.scale)
            let source = snapshot.image
            // Copy just the selected pixels (off the main thread) so the full-display snapshot is freed.
            let cropped = await Task.detached(priority: .userInitiated) {
                PixelCopy.crop(source, toPixelRect: pixels, opaque: true)
            }.value
            guard let image = cropped else {
                session.restoreFocus()
                Toast.showError(GustyError.failed("The selected area couldn’t be captured."))
                return nil
            }
            Prefs.lastCaptureRect = rect
            return Capture(image: image, scale: snapshot.scale, kind: .area, sourceRect: rect)

        case let .window(candidate):
            // The window is captured live, so its app gets focus back (and redraws as active) first.
            if !keepsFocus { await session.restoreFocus(beforeCapturing: candidate) }
            do {
                var capture = try await ScreenCapture.captureWindow(candidate.windowID)
                if capture.appName?.isEmpty ?? true, !candidate.ownerName.isEmpty {
                    capture.appName = candidate.ownerName
                }
                return capture
            } catch {
                // A permission error opens onboarding, which needs GustyShot to stay in front.
                if !isPermissionError(error) { session.restoreFocus() }
                report(error)
                return nil
            }
        }
    }

    /// Whether a capture from this picker goes on to open the annotation editor. Area-only selections
    /// feed text recognition, whose result goes to the clipboard, never to the editor.
    private static func opensEditor(_ mode: Mode) -> Bool {
        mode != .area && Prefs.afterCaptureOpenEditor
    }

    /// Shows a capture failure: the onboarding window (with its button to System Settings) when Screen
    /// Recording permission is missing, a toast otherwise.
    private static func report(_ error: Error) {
        if isPermissionError(error) {
            AppRouter.shared.showOnboarding()
        } else {
            Toast.showError(error)
        }
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        if case GustyError.permissionDenied? = error as? GustyError { return true }
        return false
    }

    /// Live, adjustable region picker with a confirm bar (e.g. "Start Scrolling Capture"). Returns nil
    /// when cancelled. A click without dragging never selects anything.
    ///
    /// The returned rect is in AppKit global coordinates (whole points) on the returned screen.
    public static func selectRegion(confirmTitle: String, confirmSymbol: String) async -> (rect: CGRect, screen: NSScreen)? {
        guard !isPresenting else { return nil }
        isPresenting = true
        defer { isPresenting = false }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            Toast.showError(GustyError.noDisplay)
            return nil
        }
        let session = RegionPickerSession(confirmTitle: confirmTitle, confirmSymbol: confirmSymbol, screens: screens)
        guard let result = await session.run() else { return nil }
        return (result.rect, result.screen)
    }

    /// The capture toolbar over the live screen: choose an area, window or screen screenshot, or an
    /// area or screen recording. Returns nil when cancelled (Esc, Close, switching apps, a cancelled
    /// countdown) or when the capture failed (failures are reported here, as for `capture(mode:)`).
    ///
    /// A `.record` outcome leaves the camera preview showing (when the camera is on) for the recorder
    /// to take over; every other outcome hides it.
    public static func runCaptureToolbar() async -> CaptureToolbarOutcome? {
        guard !isPresenting else { return nil }
        isPresenting = true
        defer { isPresenting = false }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            Toast.showError(GustyError.noDisplay)
            return nil
        }
        let session = CaptureToolbarSession(screens: screens)
        guard case let .confirmed(action, timer) = await session.run() else {
            session.restoreFocus()
            return nil
        }
        let screen = screens[action.screenIndex]
        // As in `capture(mode:)`: focus goes back to the app the user was in, except when the capture
        // opens the editor.
        let keepsFocus = Prefs.afterCaptureOpenEditor

        switch action {
        case let .record(rect, _):
            // The countdown panel takes key only once the previous app is active again; otherwise
            // that app's activation lands later and takes Esc away from the countdown.
            await session.restoreFocusBeforeLiveCapture()
            guard await Countdown.run(seconds: timer, on: screen) else {
                AppRouter.shared.showCameraPreview(nil, nil)
                return nil
            }
            return .record(rect: rect, screen: screen)

        case let .captureArea(rect, _):
            if !keepsFocus { await session.restoreFocusBeforeLiveCapture() }
            guard await Countdown.run(seconds: timer, on: screen) else {
                session.restoreFocus()
                return nil
            }
            do {
                let capture = try await ScreenCapture.captureRect(rect, kind: .area)
                Prefs.lastCaptureRect = rect
                return .capture(capture)
            } catch {
                reportToolbarFailure(error, session: session)
                return nil
            }

        case .captureScreen:
            if !keepsFocus { await session.restoreFocusBeforeLiveCapture() }
            guard await Countdown.run(seconds: timer, on: screen) else {
                session.restoreFocus()
                return nil
            }
            do {
                return .capture(try await ScreenCapture.captureScreen(screen))
            } catch {
                reportToolbarFailure(error, session: session)
                return nil
            }

        case let .captureWindow(candidate, _):
            // The window is captured live, so its app gets focus back (and redraws as active) first.
            if !keepsFocus {
                // A countdown panel takes key only after the previous app is active again; otherwise
                // that app's activation lands later and Esc goes to it instead of the countdown.
                if timer > 0 {
                    await session.restoreFocusBeforeLiveCapture()
                } else {
                    await session.restoreFocus(beforeCapturing: candidate)
                }
            }
            guard await Countdown.run(seconds: timer, on: screen) else {
                session.restoreFocus()
                return nil
            }
            do {
                var capture = try await ScreenCapture.captureWindow(candidate.windowID)
                if capture.appName?.isEmpty ?? true, !candidate.ownerName.isEmpty {
                    capture.appName = candidate.ownerName
                }
                return .capture(capture)
            } catch {
                reportToolbarFailure(error, session: session)
                return nil
            }
        }
    }

    private static func reportToolbarFailure(_ error: Error, session: CaptureToolbarSession) {
        // A permission error opens onboarding, which needs GustyShot to stay in front.
        if !isPermissionError(error) { session.restoreFocus() }
        report(error)
    }
}
