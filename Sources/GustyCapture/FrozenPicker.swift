import AppKit
import GustyCore

// MARK: - View

/// What one screen's frozen overlay shows. Views diff against the previous state, so the session can
/// recompute every screen on every mouse move cheaply.
struct FrozenOverlayState: Equatable {
    /// View-local selection, when a drag is in progress on this screen.
    var selection: CGRect?
    /// Dim the whole screen (a selection is being drawn on another screen).
    var dimAll = false
    /// View-local frame of the hovered window, in window mode.
    var highlight: CGRect?
    /// Badge over the hovered window (shown only on the screen under the pointer).
    var windowBadge: String?
    /// Owner of the badged window, whose app icon the badge shows.
    var windowBadgePID: pid_t?
    /// View-local pointer position for the magnifier, nil hides it.
    var loupePointer: CGPoint?
}

/// One screen of the frozen picker: the captured image as layer contents, with the selection chrome,
/// size badge, window badge and magnifier above it.
final class FrozenOverlayView: OverlayView {
    let snapshot: DisplaySnapshot
    private let imageLayer = CALayer()
    private let chrome = SelectionChrome()
    private let sizeBadge = GlassCapsuleLabel()
    private let windowBadge = GlassCapsuleLabel(font: .systemFont(ofSize: 13, weight: .semibold), height: 28)
    private let loupe = LoupeView()
    private var state = FrozenOverlayState()
    private var iconCache: [pid_t: NSImage] = [:]

    init(screenIndex: Int, snapshot: DisplaySnapshot) {
        self.snapshot = snapshot
        super.init(screenIndex: screenIndex, screenFrame: snapshot.frame)

        guard let root = canvas.layer else { return }
        imageLayer.actions = OverlayView.noActions
        imageLayer.frame = bounds
        imageLayer.contents = snapshot.image
        imageLayer.contentsGravity = .resize
        imageLayer.contentsScale = snapshot.scale
        root.addSublayer(imageLayer)
        chrome.install(in: root, bounds: bounds, scale: snapshot.scale)

        addSubview(windowBadge)
        addSubview(sizeBadge)
        addSubview(loupe)
    }

    func apply(_ new: FrozenOverlayState) {
        guard new != state else { return }
        let old = state
        state = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // The magnifier is placed first so the size badge can keep clear of it.
        var loupeFrame: CGRect?
        if let p = new.loupePointer {
            loupe.update(image: snapshot.image, scale: snapshot.scale,
                         displayLocal: LoupeMath.displayLocal(fromView: p, viewHeight: bounds.height))
            let origin = SelectionMath.loupeOrigin(pointer: p, size: LoupeView.size, in: bounds)
            loupe.setFrameOrigin(origin)
            loupe.isHidden = false
            loupeFrame = CGRect(origin: origin, size: LoupeView.size)
        } else {
            loupe.isHidden = true
        }

        if new.selection != old.selection || new.dimAll != old.dimAll {
            chrome.setSelection(new.selection, dimAll: new.dimAll)
        }
        if new.selection != old.selection || new.loupePointer != old.loupePointer {
            if let r = new.selection, r.width > 0 || r.height > 0 {
                sizeBadge.set(text: SelectionMath.sizeLabel(r.size))
                sizeBadge.setFrameOrigin(SelectionMath.badgeOrigin(size: sizeBadge.frame.size, near: r, in: bounds,
                                                                   gap: 8, avoiding: loupeFrame))
                sizeBadge.isHidden = false
                if new.selection != old.selection {
                    setAccessibilityValue("Selection \(SelectionMath.spokenSize(r.size))")
                }
            } else {
                sizeBadge.isHidden = true
            }
        }

        if new.highlight != old.highlight || new.windowBadge != old.windowBadge {
            chrome.setHighlight(new.highlight)
            if let text = new.windowBadge, let r = new.highlight {
                windowBadge.set(text: text, icon: icon(for: new.windowBadgePID))
                let visible = r.intersection(bounds)
                let size = windowBadge.frame.size
                let origin = CGPoint(
                    x: min(max(visible.midX - size.width / 2, 8), bounds.maxX - size.width - 8),
                    y: min(max(visible.midY - size.height / 2, 8), bounds.maxY - size.height - 8)
                )
                windowBadge.setFrameOrigin(CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
                windowBadge.isHidden = false
            } else {
                windowBadge.isHidden = true
            }
        }
    }

    func refreshColors() {
        chrome.refreshColors()
    }

    private func icon(for pid: pid_t?) -> NSImage? {
        guard let pid else { return nil }
        if let cached = iconCache[pid] { return cached }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        if let icon { iconCache[pid] = icon }
        return icon
    }
}

// MARK: - Session

/// Runs the frozen-screen area/window picker: one overlay per display showing a snapshot taken just
/// before, so menus, hover states and video frames stay exactly as they were.
@MainActor
final class FrozenPickerSession: OverlayEventHandler {
    enum Outcome {
        case cancelled
        case area(CGRect, DisplaySnapshot)
        case window(WindowCandidate)
    }

    private struct MoveState {
        let pointer: CGPoint
        let anchor: CGPoint
        let current: CGPoint
        let rect: CGRect
    }

    private struct DragState {
        let screenIndex: Int
        var anchor: CGPoint
        var current: CGPoint
        /// Where the button went down (click detection).
        let origin: CGPoint
        /// Past the click threshold: the selection is visible.
        var isActive: Bool
        /// Started with Return instead of the mouse.
        let isKeyboard: Bool
        var move: MoveState?
    }

    private let mode: CaptureSelection.Mode
    private let snapshots: [DisplaySnapshot]
    private let windows: [WindowCandidate]
    private let showMagnifier: Bool
    private let activation = ActivationGuard()
    private let hint = HintPresenter()

    private var overlays: [(window: OverlayWindow, view: FrozenOverlayView)] = []
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var observers: [NSObjectProtocol] = []
    private var becameActive = false

    private var windowMode: Bool
    private var drag: DragState?
    private var windowClickPending = false
    private var pointer: CGPoint
    private var modifiers: NSEvent.ModifierFlags = []
    private var hovered: WindowCandidate?
    private var lastAnnouncedWindow: CGWindowID?
    private var didExplainTabSelection = false

    /// - Parameter windows: every window the pointer can land on, front to back (`WindowList.snapshot()`).
    init(mode: CaptureSelection.Mode, snapshots: [DisplaySnapshot], windows: [WindowCandidate]) {
        self.mode = mode
        self.snapshots = snapshots
        self.windows = windows
        self.windowMode = mode == .window
        self.showMagnifier = Prefs.showMagnifier
        self.pointer = NSEvent.mouseLocation
    }

    func run() async -> Outcome {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            present()
        }
    }

    // MARK: Presentation

    private func present() {
        for (i, snapshot) in snapshots.enumerated() {
            let window = OverlayWindow(screen: snapshot.screen)
            let view = FrozenOverlayView(screenIndex: i, snapshot: snapshot)
            view.handler = self
            view.setAccessibilityLabel(windowMode ? "Window capture" : "Area capture")
            view.setAccessibilityHelp(hints().map(\.spoken).joined(separator: ". "))
            window.contentView = view
            window.initialFirstResponder = view
            overlays.append((window, view))
        }

        activation.activateSelf()
        let active = activeIndex(for: pointer)
        for (i, overlay) in overlays.enumerated() where i != active {
            overlay.window.orderFrontRegardless()
        }
        if overlays.indices.contains(active) {
            overlays[active].window.makeKeyAndOrderFront(nil)
            overlays[active].window.makeFirstResponder(overlays[active].view)
        }
        NSCursor.crosshair.set()

        observe()
        updateHover()
        render()
        showHint(on: active)
        announceForAccessibility(hints().map(\.spoken).joined(separator: ". "))
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.cancelled) }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive = true }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // The user switched apps (e.g. ⌘-Tab): a frozen screen no longer makes sense, and focus
            // stays where they put it.
            MainActor.assumeIsolated {
                guard let self, self.becameActive else { return }
                self.activation.forgo()
                self.finish(.cancelled)
            }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.overlays.forEach { $0.view.refreshColors() } }
        })
        if NSApp.isActive { becameActive = true }
    }

    private func finish(_ outcome: Outcome) {
        guard let continuation else { return }
        self.continuation = nil
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        hint.tearDown()
        for overlay in overlays {
            overlay.view.handler = nil
            overlay.window.orderOut(nil)
            overlay.window.close()
        }
        overlays.removeAll()
        NSCursor.arrow.set()
        // GustyShot stays active for now: `CaptureSelection` hands focus back once it knows whether the
        // capture opens the editor (which needs GustyShot to stay in front).
        continuation.resume(returning: outcome)
    }

    // MARK: Focus

    /// Gives keyboard focus back to the app that was frontmost before the picker (once).
    func restoreFocus() {
        activation.restore()
    }

    /// `restoreFocus()`, waiting until `window`'s app has redrawn as active when focus goes back to it,
    /// so a live capture of the window doesn't show it inactive.
    func restoreFocus(beforeCapturing window: WindowCandidate) async {
        await activation.restore(awaitingRedrawOf: window.ownerPID)
    }

    // MARK: Hints

    private func hints() -> [OverlayHint] {
        switch (mode, windowMode) {
        case (.window, _):
            return [.click("Click a window to capture it"), .nextWindow, .escape]
        case (.areaOrWindow, true):
            return [.click("Click a window to capture it"), .nextWindow, .key("Space", "Area"), .escape]
        case (.areaOrWindow, false):
            return [.drag("Drag to capture an area"), .key("Space", "Window"), .escape]
        case (.area, _):
            return [.drag("Drag to capture an area"), .key("Space", "Hold to move"), .escape]
        }
    }

    private func showHint(on index: Int) {
        guard overlays.indices.contains(index) else { return }
        let view = overlays[index].view
        let screen = snapshots[index].screen
        let inset = screen.visibleFrame.minY - screen.frame.minY + 28
        hint.show(hints(), in: view, bottomInset: inset)
    }

    // MARK: Geometry helpers

    private func activeIndex(for p: CGPoint) -> Int {
        snapshots.firstIndex { NSMouseInRect(p, $0.frame, false) } ?? 0
    }

    private func bounds(of index: Int) -> CGRect {
        snapshots.indices.contains(index) ? snapshots[index].frame : .zero
    }

    private func selectionRect(for d: DragState) -> CGRect {
        SelectionMath.selectionRect(
            anchor: d.anchor, current: d.current,
            square: modifiers.contains(.shift), fromCenter: modifiers.contains(.option),
            bounds: bounds(of: d.screenIndex)
        )
    }

    private func updateHover() {
        guard windowMode else {
            hovered = nil
            return
        }
        hovered = WindowListFilter.window(at: pointer, in: windows)
        if let hovered, hovered.windowID != lastAnnouncedWindow {
            lastAnnouncedWindow = hovered.windowID
            overlays.forEach { $0.view.setAccessibilityValue(WindowListFilter.spokenDescription(for: hovered)) }
        }
    }

    // MARK: Rendering

    private func render() {
        let pointerIndex = activeIndex(for: pointer)
        for (i, overlay) in overlays.enumerated() {
            let view = overlay.view
            var state = FrozenOverlayState()
            if let d = drag, d.isActive {
                if d.screenIndex == i {
                    state.selection = view.local(selectionRect(for: d))
                } else {
                    state.dimAll = true
                }
            }
            if windowMode, let w = hovered, w.frame.intersects(snapshots[i].frame) {
                state.highlight = view.local(w.frame)
                if i == pointerIndex {
                    state.windowBadge = WindowListFilter.badgeText(for: w)
                    state.windowBadgePID = w.ownerPID
                }
            }
            if showMagnifier, !windowMode, i == pointerIndex {
                state.loupePointer = view.local(pointer)
            }
            view.apply(state)
        }
    }

    // MARK: Drag updates

    /// Applies a new pointer position to the drag in progress (mouse or keyboard).
    private func dragTo(_ p: CGPoint) {
        guard var d = drag else { return }
        let b = bounds(of: d.screenIndex)
        if !d.isActive, SelectionMath.exceedsClickThreshold(from: d.origin, to: p) {
            d.isActive = true
            hint.hide(animated: true)
        }
        if let move = d.move {
            let delta = CGPoint(x: p.x - move.pointer.x, y: p.y - move.pointer.y)
            (d.anchor, d.current) = SelectionMath.movedDrag(anchor: move.anchor, current: move.current,
                                                            rect: move.rect, by: delta, within: b)
        } else {
            d.current = p
        }
        drag = d
    }

    private func beginMove() {
        guard var d = drag, d.isActive, d.move == nil else { return }
        d.move = MoveState(pointer: pointer, anchor: d.anchor, current: d.current, rect: selectionRect(for: d))
        drag = d
    }

    private func endMove() {
        guard var d = drag, d.move != nil else { return }
        d.move = nil
        drag = d
    }

    private func completeDrag(at p: CGPoint) {
        dragTo(p)
        guard let d = drag else { return }
        drag = nil
        if d.isActive {
            let rect = selectionRect(for: d)
            if SelectionMath.isCapturable(rect) {
                finish(.area(rect, snapshots[d.screenIndex]))
                return
            }
        } else if mode == .areaOrWindow, let w = WindowListFilter.window(at: d.origin, in: windows) {
            // A click (no real drag) in area-or-window mode captures the window under the pointer.
            finish(.window(w))
            return
        }
        render()
    }

    private func toggleWindowMode() {
        windowMode.toggle()
        updateHover()
        render()
        showHint(on: activeIndex(for: pointer))
        let help = hints().map(\.spoken).joined(separator: ". ")
        for overlay in overlays {
            overlay.view.setAccessibilityLabel(windowMode ? "Window capture" : "Area capture")
            overlay.view.setAccessibilityHelp(help)
        }
        announceForAccessibility(windowMode
            ? "Window mode. Click a window to capture it, or press Tab to choose one."
            : "Area mode. Drag to capture an area.")
    }

    // MARK: OverlayEventHandler

    func overlayMouseDown(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        modifiers = event.modifierFlags
        if windowMode {
            windowClickPending = true
            return
        }
        drag = DragState(screenIndex: view.screenIndex, anchor: point, current: point, origin: point,
                         isActive: false, isKeyboard: false, move: nil)
        render()
    }

    func overlayMouseDragged(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        modifiers = event.modifierFlags
        if windowMode {
            updateHover()
        } else {
            dragTo(point)
        }
        render()
    }

    func overlayMouseUp(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        modifiers = event.modifierFlags
        if windowMode {
            guard windowClickPending else { return }
            windowClickPending = false
            updateHover()
            if let w = hovered { finish(.window(w)) }
            return
        }
        guard let d = drag, !d.isKeyboard else { return }
        completeDrag(at: point)
    }

    func overlayMouseMoved(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        let previousIndex = activeIndex(for: pointer)
        pointer = point
        if let d = drag, d.isKeyboard { dragTo(point) }
        updateHover()
        render()
        let index = activeIndex(for: point)
        if index != previousIndex, drag == nil {
            overlays[index].window.makeKey()
        }
    }

    func overlayCancel(_ view: OverlayView) {
        finish(.cancelled)
    }

    func overlayKeyDown(_ view: OverlayView, event: NSEvent) {
        modifiers = event.modifierFlags
        let code = event.keyCode
        if code == KeyCode.escape {
            finish(.cancelled)
            return
        }
        if code == KeyCode.space {
            guard !event.isARepeat else { return }
            if let d = drag, d.isActive {
                beginMove()
            } else if drag == nil, mode == .areaOrWindow {
                toggleWindowMode()
            }
            return
        }
        if KeyCode.isConfirm(code) {
            confirmWithKeyboard()
            return
        }
        if code == KeyCode.tab {
            if windowMode { selectNextWindow(backward: modifiers.contains(.shift)) }
            return
        }
        if let dir = KeyCode.arrowDirection(code) {
            nudge(dir, step: modifiers.contains(.shift) ? 10 : 1)
        }
    }

    func overlayKeyUp(_ view: OverlayView, event: NSEvent) {
        if event.keyCode == KeyCode.space { endMove() }
    }

    func overlayFlagsChanged(_ view: OverlayView, event: NSEvent) {
        modifiers = event.modifierFlags
        render()
    }

    func overlayCursor(_ view: OverlayView, at point: CGPoint) -> NSCursor {
        .crosshair
    }

    // MARK: Keyboard operation

    /// Return: capture the hovered window, or start / finish a keyboard selection at the pointer.
    private func confirmWithKeyboard() {
        if windowMode {
            updateHover()
            if let w = hovered { finish(.window(w)) }
            return
        }
        if let d = drag {
            if d.isKeyboard { completeDrag(at: pointer) }
            return
        }
        let index = activeIndex(for: pointer)
        drag = DragState(screenIndex: index, anchor: pointer, current: pointer, origin: pointer,
                         isActive: true, isKeyboard: true, move: nil)
        hint.hide(animated: true)
        announceForAccessibility("Selection started. Use the arrow keys to size it, then press Return.")
        render()
    }

    /// Tab / Shift-Tab: move the pointer onto the next / previous visible window, front to back.
    private func selectNextWindow(backward: Bool) {
        let stops = WindowListFilter.tabStops(in: windows, screens: snapshots.map(\.frame))
        let current = hovered.flatMap { h in stops.firstIndex { $0.window.windowID == h.windowID } }
        guard let next = WindowListFilter.nextTabIndex(from: current, count: stops.count, backward: backward) else {
            NSSound.beep()
            announceForAccessibility("No windows to capture.")
            return
        }
        let stop = stops[next]
        let previousIndex = activeIndex(for: pointer)
        PointerWarp.move(to: stop.point)
        pointer = stop.point
        updateHover()
        render()
        let index = activeIndex(for: pointer)
        if index != previousIndex, overlays.indices.contains(index) {
            overlays[index].window.makeKey()
        }
        var message = WindowListFilter.spokenDescription(for: stop.window)
        if !didExplainTabSelection {
            didExplainTabSelection = true
            message += ". Press Return to capture it."
        }
        announceForAccessibility(message)
    }

    /// Arrow keys move the pointer by a point (10 with Shift) for pixel-precise positioning.
    private func nudge(_ direction: CGPoint, step: CGFloat) {
        let index = drag?.screenIndex ?? activeIndex(for: pointer)
        let target = SelectionMath.clampPointer(
            CGPoint(x: pointer.x + direction.x * step, y: pointer.y + direction.y * step),
            to: bounds(of: index)
        )
        PointerWarp.move(to: target)
        pointer = target
        if drag != nil { dragTo(target) }
        updateHover()
        render()
    }
}
