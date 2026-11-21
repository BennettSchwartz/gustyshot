import AppKit
import GustyCore

/// Virtual key codes used by the overlays.
enum KeyCode {
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let escape: UInt16 = 53
    static let space: UInt16 = 49
    static let tab: UInt16 = 48
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126

    static func isConfirm(_ code: UInt16) -> Bool { code == returnKey || code == enter }

    /// Arrow key → direction in AppKit coordinates (y up), nil for other keys.
    static func arrowDirection(_ code: UInt16) -> CGPoint? {
        switch code {
        case left: CGPoint(x: -1, y: 0)
        case right: CGPoint(x: 1, y: 0)
        case down: CGPoint(x: 0, y: -1)
        case up: CGPoint(x: 0, y: 1)
        default: nil
        }
    }
}

/// A borderless, full-screen window above everything (menu bar included) on one display. Used by the
/// area/window picker and the region picker. Excluded from captures.
final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        tabbingMode = .disallowed
        setFrame(screen.frame, display: false)
        CaptureExclusion.exclude(self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Never let AppKit nudge the overlay below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Receives input from the overlay views. Points are AppKit global coordinates.
@MainActor
protocol OverlayEventHandler: AnyObject {
    func overlayMouseDown(_ view: OverlayView, at point: CGPoint, event: NSEvent)
    func overlayMouseDragged(_ view: OverlayView, at point: CGPoint, event: NSEvent)
    func overlayMouseUp(_ view: OverlayView, at point: CGPoint, event: NSEvent)
    func overlayMouseMoved(_ view: OverlayView, at point: CGPoint, event: NSEvent)
    func overlayCancel(_ view: OverlayView)
    func overlayKeyDown(_ view: OverlayView, event: NSEvent)
    func overlayKeyUp(_ view: OverlayView, event: NSEvent)
    func overlayFlagsChanged(_ view: OverlayView, event: NSEvent)
    func overlayCursor(_ view: OverlayView, at point: CGPoint) -> NSCursor
}

/// Base content view of an `OverlayWindow`: forwards input to its handler and owns a layer-hosting
/// canvas (for the cheap CALayer selection chrome) beneath any HUD subviews.
class OverlayView: NSView {
    weak var handler: OverlayEventHandler?
    let screenIndex: Int
    let screenFrame: CGRect
    /// Layer-hosting view for CALayers; HUD subviews are added above it. It never takes the mouse, so
    /// this view is the one clicks land on (and is asked `acceptsFirstMouse`).
    let canvas: NSView

    init(screenIndex: Int, screenFrame: CGRect) {
        self.screenIndex = screenIndex
        self.screenFrame = screenFrame
        let bounds = CGRect(origin: .zero, size: screenFrame.size)
        canvas = OverlayCanvas(frame: bounds)
        super.init(frame: bounds)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        let root = CALayer()
        root.actions = OverlayView.noActions
        canvas.layer = root          // layer-hosting: assign before wantsLayer
        canvas.wantsLayer = true
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Disables Core Animation's implicit animations so the overlay chrome tracks the pointer without lag.
    static let noActions: [String: CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "path": NSNull(), "contents": NSNull(),
        "opacity": NSNull(), "hidden": NSNull(), "frame": NSNull(), "contentsRect": NSNull(),
        "fillColor": NSNull(), "strokeColor": NSNull(), "sublayers": NSNull(), "transform": NSNull(),
    ]

    override var acceptsFirstResponder: Bool { true }
    /// A click while GustyShot is inactive (e.g. activation was declined, or the user clicked back
    /// after switching away) still starts a selection instead of only activating the app.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        ))
    }

    // MARK: Coordinates

    func globalPoint(for event: NSEvent) -> CGPoint {
        guard let window else { return NSEvent.mouseLocation }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    func local(_ p: CGPoint) -> CGPoint { FrameGeometry.viewLocal(p, screenFrame: screenFrame) }
    func local(_ r: CGRect) -> CGRect { FrameGeometry.viewLocal(r, screenFrame: screenFrame) }

    // MARK: Input

    override func mouseDown(with event: NSEvent) {
        handler?.overlayMouseDown(self, at: globalPoint(for: event), event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        handler?.overlayMouseDragged(self, at: globalPoint(for: event), event: event)
    }

    override func mouseUp(with event: NSEvent) {
        handler?.overlayMouseUp(self, at: globalPoint(for: event), event: event)
    }

    override func mouseMoved(with event: NSEvent) {
        handler?.overlayMouseMoved(self, at: globalPoint(for: event), event: event)
    }

    override func mouseEntered(with event: NSEvent) {
        // Keep keyboard input with the screen the user is pointing at.
        if let window, !window.isKeyWindow { window.makeKey() }
        handler?.overlayMouseMoved(self, at: globalPoint(for: event), event: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        handler?.overlayCancel(self)
    }

    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    override func keyDown(with event: NSEvent) {
        // Let ⌘-shortcuts (e.g. ⌘Q) reach the menu as usual; everything else belongs to the overlay.
        if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        handler?.overlayKeyDown(self, event: event)
    }

    override func keyUp(with event: NSEvent) {
        handler?.overlayKeyUp(self, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        handler?.overlayFlagsChanged(self, event: event)
    }

    override func cancelOperation(_ sender: Any?) {
        handler?.overlayCancel(self)
    }

    override func cursorUpdate(with event: NSEvent) {
        (handler?.overlayCursor(self, at: globalPoint(for: event)) ?? .crosshair).set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func accessibilityPerformCancel() -> Bool {
        handler?.overlayCancel(self)
        return true
    }
}

/// The overlay's layer-hosting canvas. Purely visual: hit-testing falls through to the `OverlayView`.
private final class OverlayCanvas: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Remembers which app was frontmost before an overlay activated GustyShot, and hands focus back to it
/// afterwards so the user's keyboard focus isn't lost.
@MainActor
final class ActivationGuard {
    private let previous: NSRunningApplication?
    private var shouldRestore = true

    init() {
        let front = NSWorkspace.shared.frontmostApplication
        previous = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
    }

    func activateSelf() {
        NSApp.activate()
    }

    /// Hands activation back to the previous app (once).
    func restore() {
        guard shouldRestore else { return }
        shouldRestore = false
        guard let previous, !previous.isTerminated else { return }
        NSApp.yieldActivation(to: previous)
        previous.activate(from: NSRunningApplication.current, options: [])
    }

    /// The user moved focus somewhere else themselves (e.g. ⌘-Tab): never take it back from them.
    func forgo() {
        shouldRestore = false
    }

    /// `restore()`, then, when `pid` is the app focus goes back to, waits until it is active again and
    /// has had a moment to redraw. A live capture of one of its windows then shows the window as the
    /// user saw it (active title bar and selection colours), not the inactive look it took on while
    /// GustyShot was in front.
    func restore(awaitingRedrawOf pid: pid_t, timeout: Duration = .milliseconds(150)) async {
        let waits = shouldRestore && previous?.processIdentifier == pid
        restore()
        guard waits, let previous else { return }
        let deadline = ContinuousClock.now + timeout
        while !previous.isActive, !previous.isTerminated, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // About two frames at 60 Hz for the app to redraw its windows as active.
        try? await Task.sleep(for: .milliseconds(34))
    }
}

/// Moves the mouse pointer for keyboard nudges. This only repositions the cursor; it posts no events and
/// needs no permission.
@MainActor
enum PointerWarp {
    static func move(to point: CGPoint) {
        CGWarpMouseCursorPosition(ScreenGeometry.quartzPoint(fromAppKit: point))
        // Re-associate immediately so the mouse doesn't feel "stuck" for a moment after warping.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

/// Overlay-wide visual constants.
enum OverlayStyle {
    @MainActor static var increasedContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    @MainActor static var dimAlpha: CGFloat { increasedContrast ? 0.55 : 0.4 }
}
