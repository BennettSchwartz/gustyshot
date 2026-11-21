import AppKit

/// Keeps GustyShot's own transient UI (selection overlays, Quick Access thumbnails, HUDs, recording
/// controls, countdowns) out of screenshots and recordings.
///
/// `FloatingPanel` excludes itself by default; any other such window calls
/// `CaptureExclusion.exclude(window)` right after creating it. GustyCapture and GustyRecord pass
/// `excludedWindowIDs` to their `SCContentFilter`s (scrolling capture grabs its frames through
/// GustyCapture). Editor, settings, history and pinned-image windows are *not* excluded, so
/// users can capture them like any other window.
@MainActor
public enum CaptureExclusion {
    private static let windows = NSHashTable<NSWindow>.weakObjects()

    public static func exclude(_ window: NSWindow) {
        window.sharingType = .none
        windows.add(window)
    }

    public static func include(_ window: NSWindow) {
        window.sharingType = .readOnly
        windows.remove(window)
    }

    /// Window numbers (== `CGWindowID` == `SCWindow.windowID`) of all live excluded windows.
    public static var excludedWindowIDs: Set<CGWindowID> {
        Set(windows.allObjects.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
    }
}
