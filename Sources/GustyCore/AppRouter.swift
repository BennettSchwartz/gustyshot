import AppKit

/// Cross-module navigation. Feature modules depend only on GustyCore, so when one needs another
/// (e.g. Quick Access → "Annotate"), it calls a closure here; the GustyShot app target assigns
/// every closure at launch. The defaults do nothing (GIF export throws), so modules can be
/// exercised in isolation.
@MainActor
public final class AppRouter {
    public static let shared = AppRouter()
    private init() {}

    /// Open the annotation editor. `sourceURL` is the saved file to overwrite on "Save", if any.
    public var openEditor: (_ capture: Capture, _ sourceURL: URL?) -> Void = { _, _ in }

    /// Pin a capture to the screen in an always-on-top window.
    public var pin: (_ capture: Capture) -> Void = { _ in }

    /// Show the floating Quick Access thumbnail for a still capture.
    public var showQuickAccess: (_ capture: Capture, _ savedURL: URL?) -> Void = { _, _ in }

    /// Hand a finished recording to the app (it saves it, records history, shows Quick Access).
    public var deliverRecording: (_ result: RecordingResult) -> Void = { _ in }

    /// Show the floating Quick Access thumbnail for a recording.
    public var showRecordingQuickAccess: (_ result: RecordingResult, _ savedURL: URL?) -> Void = { _, _ in }

    /// Convert a video to an animated GIF next to the original; returns the GIF's URL.
    public var exportGIF: (_ videoURL: URL) async throws -> URL = { _ in throw GustyError.unavailable("GIF export") }

    /// Run any menu/hotkey action (captures, recording, history…).
    public var perform: (_ action: HotkeyAction) -> Void = { _ in }

    public var openSettings: () -> Void = {}
    public var openHistory: () -> Void = {}
    public var showOnboarding: () -> Void = {}

    /// Show the camera bubble (GustyRecord) for a recording of `area` (AppKit global
    /// coordinates), keeping the bubble inside that area so it ends up in the video, and clear of
    /// `avoiding` (the capture toolbar's glass frame, AppKit global), so it never covers the
    /// toolbar's buttons. Pass a nil area to hide it. The capture toolbar calls this while you
    /// choose what to record, so you can place the bubble first; `ScreenRecorder` keeps it up
    /// while recording and hides it afterwards. Does nothing unless `Prefs.recordCamera` is on.
    public var showCameraPreview: (_ area: CGRect?, _ avoiding: CGRect?) -> Void = { _, _ in }

    /// Move the camera bubble to `corner` of its area: the keyboard's way to do what dragging
    /// does. Does nothing while the bubble isn't shown.
    public var moveCameraBubble: (_ corner: CameraBubbleCorner) -> Void = { _ in }

    /// The menu bar icon's button when it's actually visible (nil if hidden, e.g. behind the
    /// notch or turned off in System Settings). Used to anchor a popover pointing at it.
    public var statusItemButton: () -> NSView? = { nil }
}

public extension Notification.Name {
    /// Posted on the main thread when an annotation editor window closes. See `EditorCloseInfo`
    /// for the userInfo keys. Lets whoever opened the editor (e.g. a floating thumbnail) pick up
    /// where it left off.
    static let gustyEditorDidClose = Notification.Name("GustyEditorDidClose")
}

/// userInfo keys of `Notification.Name.gustyEditorDidClose`.
public enum EditorCloseInfo {
    /// `UUID` — the id of the `Capture` the editor was opened with.
    public static let captureID = "captureID"
    /// `URL` (optional) — the file the editor last saved to or was opened from.
    public static let fileURL = "fileURL"
    /// `Bool` — whether the editor saved any edits.
    public static let savedEdits = "savedEdits"
}
