import AppKit
import CoreGraphics
import GustyCore
import ScreenCaptureKit

/// Still-image capture with ScreenCaptureKit.
///
/// Every capture leaves out GustyShot's own transient windows (`CaptureExclusion`) and, when the user
/// asked for it, Finder's desktop icons. Images are rendered at the display's full backing resolution in
/// sRGB so pixels look the same wherever they are pasted.
@MainActor
public enum ScreenCapture {
    private static let log = Log.make("capture")

    // MARK: Permission

    /// Whether Screen Recording permission is granted. Never prompts.
    public static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Asks macOS for Screen Recording permission (it may show its prompt); returns whether access is granted.
    @discardableResult
    public static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Opens System Settings › Privacy & Security › Screen & System Audio Recording.
    public static func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Public capture API

    /// The whole display, including the menu bar.
    public static func captureScreen(_ screen: NSScreen, kind: CaptureKind = .fullscreen) async throws -> Capture {
        let image = try await captureDisplay(screen)
        return Capture(image: image, scale: screen.backingScaleFactor, kind: kind, sourceRect: screen.frame)
    }

    /// A rect in AppKit global coordinates, clamped to the screen that contains most of it.
    public static func captureRect(_ rect: CGRect, kind: CaptureKind = .previousArea) async throws -> Capture {
        guard let screen = ScreenGeometry.screen(for: rect),
              let clamped = SelectionMath.clampedCaptureRect(rect, to: screen.frame) else {
            throw GustyError.noDisplay
        }
        let image = try await captureImage(of: clamped, on: screen, showsCursor: Prefs.showCursorInScreenshots)
        return Capture(image: image, scale: screen.backingScaleFactor, kind: kind, sourceRect: clamped)
    }

    /// Raw pixels of `rect` (AppKit global, clamped to `screen`). Cheap enough to call several times a
    /// second: the shareable-content query is cached briefly. The pointer is never drawn into these
    /// frames (scrolling capture stitches them, and a moving cursor would be repeated in the result).
    public static func captureImage(of rect: CGRect, on screen: NSScreen) async throws -> CGImage {
        try await captureImage(of: rect, on: screen, showsCursor: false)
    }

    private static func captureImage(of rect: CGRect, on screen: NSScreen, showsCursor: Bool) async throws -> CGImage {
        guard let clamped = SelectionMath.clampedCaptureRect(rect, to: screen.frame) else {
            throw GustyError.noDisplay
        }
        do {
            let content = try await ShareableContentCache.content(maxAge: 1)
            let display = try scDisplay(for: screen, in: content)
            let filter = displayFilter(for: display, in: content)
            let config = baseConfiguration()
            config.showsCursor = showsCursor
            config.sourceRect = ScreenGeometry.displayLocalRect(clamped, on: screen)
            let px = FrameGeometry.pixelSize(points: clamped.size, scale: screen.backingScaleFactor)
            config.width = px.width
            config.height = px.height
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw mapError(error)
        }
    }

    /// A single window (by `CGWindowID`), independent of what covers it, with or without its shadow per
    /// the user's preference.
    public static func captureWindow(_ windowID: CGWindowID) async throws -> Capture {
        do {
            let content = try await ShareableContentCache.content(maxAge: 0)
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw GustyError.windowNotFound
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = baseConfiguration()
            config.ignoreShadowsSingleWindow = !Prefs.includeWindowShadow
            config.shouldBeOpaque = false
            let frame = ScreenGeometry.appKitRect(fromQuartz: window.frame)
            var scale = CGFloat(filter.pointPixelScale)
            if !(scale > 0) { scale = ScreenGeometry.screen(for: frame)?.backingScaleFactor ?? 2 }
            var pointSize = filter.contentRect.size
            if pointSize.width < 1 || pointSize.height < 1 { pointSize = frame.size }
            let px = FrameGeometry.pixelSize(points: pointSize, scale: scale)
            config.width = px.width
            config.height = px.height
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let imagePoints = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            return Capture(
                image: image,
                scale: scale,
                kind: .window,
                sourceRect: CaptureMath.windowSourceRect(frame: frame, imagePointSize: imagePoints),
                appName: window.owningApplication?.applicationName
            )
        } catch {
            throw mapError(error)
        }
    }

    // MARK: Internal helpers

    /// A full-resolution image of each screen, in order (used to freeze the screen for the picker).
    static func snapshotDisplays(_ screens: [NSScreen]) async throws -> [DisplaySnapshot] {
        guard !screens.isEmpty else { throw GustyError.noDisplay }
        do {
            let content = try await ShareableContentCache.content(maxAge: 0)
            var requests: [(index: Int, filter: SCContentFilter, config: SCStreamConfiguration)] = []
            for (i, screen) in screens.enumerated() {
                let display = try scDisplay(for: screen, in: content)
                requests.append((i, displayFilter(for: display, in: content), displayConfiguration(for: screen)))
            }
            var images = [CGImage?](repeating: nil, count: screens.count)
            try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
                for request in requests {
                    let filter = request.filter, config = request.config, index = request.index
                    group.addTask {
                        (index, try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config))
                    }
                }
                for try await (index, image) in group { images[index] = image }
            }
            return try zip(screens, images).map { screen, image in
                guard let image else { throw GustyError.noDisplay }
                return DisplaySnapshot(screen: screen, frame: screen.frame, image: image)
            }
        } catch {
            throw mapError(error)
        }
    }

    private static func captureDisplay(_ screen: NSScreen) async throws -> CGImage {
        do {
            let content = try await ShareableContentCache.content(maxAge: 1)
            let display = try scDisplay(for: screen, in: content)
            let filter = displayFilter(for: display, in: content)
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: displayConfiguration(for: screen))
        } catch {
            throw mapError(error)
        }
    }

    private static func scDisplay(for screen: NSScreen, in content: SCShareableContent) throws -> SCDisplay {
        let id = screen.displayID
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw GustyError.noDisplay }
        return display
    }

    /// The whole display minus our own overlays (and Finder's desktop icons when the user hides them),
    /// menu bar included.
    private static func displayFilter(for display: SCDisplay, in content: SCShareableContent) -> SCContentFilter {
        let excludedIDs = CaptureExclusion.excludedWindowIDs
        let hideIcons = Prefs.hideDesktopIcons
        let excluded = content.windows.filter { window in
            if excludedIDs.contains(window.windowID) { return true }
            guard hideIcons else { return false }
            return CaptureMath.isDesktopIconWindow(
                bundleID: window.owningApplication?.bundleIdentifier,
                layer: window.windowLayer,
                frame: window.frame,
                displayFrame: display.frame
            )
        }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        filter.includeMenuBar = true
        return filter
    }

    private static func displayConfiguration(for screen: NSScreen) -> SCStreamConfiguration {
        let config = baseConfiguration()
        let px = FrameGeometry.pixelSize(points: screen.frame.size, scale: screen.backingScaleFactor)
        config.width = px.width
        config.height = px.height
        return config
    }

    private static func baseConfiguration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.captureResolution = .best
        config.showsCursor = Prefs.showCursorInScreenshots
        config.colorSpaceName = CGColorSpace.sRGB
        config.scalesToFit = false
        return config
    }

    /// Turns ScreenCaptureKit failures into `GustyError`s the UI can show.
    static func mapError(_ error: Error) -> Error {
        if let gusty = error as? GustyError { return gusty }
        let ns = error as NSError
        if CaptureMath.isPermissionError(domain: ns.domain, code: ns.code) || !CGPreflightScreenCaptureAccess() {
            return GustyError.permissionDenied
        }
        log.error("Screen capture failed: \(ns.domain, privacy: .public) \(ns.code, privacy: .public)")
        return GustyError.failed("The screen couldn’t be captured. \(ns.localizedDescription)")
    }
}

/// A frozen full-display image used by the area/window picker.
struct DisplaySnapshot {
    let screen: NSScreen
    /// The screen's frame when the snapshot was taken (AppKit global).
    let frame: CGRect
    let image: CGImage

    /// Pixels per point of `image` (normally the screen's backing scale factor).
    var scale: CGFloat {
        frame.width > 0 ? CGFloat(image.width) / frame.width : 1
    }
}

/// Short-lived cache of `SCShareableContent`, which is relatively expensive to fetch. Scrolling capture
/// grabs frames several times a second, so reusing the window list for about a second matters.
@MainActor
enum ShareableContentCache {
    private static var cached: (content: SCShareableContent, date: Date)?

    /// Reuses content fetched less than `maxAge` seconds ago, as long as it lists every visible excluded
    /// window; otherwise fetches it again. A `maxAge` of 0 always fetches.
    static func content(maxAge: TimeInterval) async throws -> SCShareableContent {
        if maxAge > 0, let entry = cached, Date().timeIntervalSince(entry.date) < maxAge, isUsable(entry.content) {
            return entry.content
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cached = (content, Date())
        return content
    }

    private static func isUsable(_ content: SCShareableContent) -> Bool {
        let known = Set(content.windows.map(\.windowID))
        return CaptureMath.cacheCovers(knownWindowIDs: known, mustExclude: visibleExcludedWindowIDs())
    }

    /// IDs of excluded windows that are currently on screen.
    private static func visibleExcludedWindowIDs() -> Set<CGWindowID> {
        let excluded = CaptureExclusion.excludedWindowIDs
        guard !excluded.isEmpty, let app = NSApp else { return [] }
        let visible = app.windows.compactMap { window -> CGWindowID? in
            window.isVisible && window.windowNumber > 0 ? CGWindowID(window.windowNumber) : nil
        }
        return Set(visible).intersection(excluded)
    }
}
