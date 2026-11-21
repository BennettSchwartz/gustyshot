import AppKit
import GustyCore
import SwiftUI

// MARK: - Control bar

@MainActor
final class RegionBarModel: ObservableObject {
    @Published var size: CGSize = .zero
}

/// Liquid Glass bar under the selection: size readout, Cancel and the primary action (e.g. Record).
struct RegionControlBar: View {
    @ObservedObject var model: RegionBarModel
    let confirmTitle: String
    let confirmSymbol: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var isRecording: Bool { confirmSymbol.localizedCaseInsensitiveContains("record") }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.dashed")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                    Text(SelectionMath.sizeLabel(model.size))
                        .monospacedDigit()
                        .frame(minWidth: 92, alignment: .leading)
                }
                .font(.callout.weight(.medium))
                .padding(.horizontal, 14)
                .frame(height: 34)
                .glassEffect(.regular, in: .capsule)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Selection size")
                .accessibilityValue(SelectionMath.spokenSize(model.size))

                Button(action: onCancel) {
                    Text("Cancel")
                        .padding(.horizontal, 2)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .help("Cancel (Esc)")

                Button(action: onConfirm) {
                    Label(confirmTitle, systemImage: confirmSymbol)
                        .padding(.horizontal, 2)
                }
                .buttonStyle(.glassProminent)
                .tint(isRecording ? Color.red : nil)
                .controlSize(.large)
                .help("\(confirmTitle) (Return)")
            }
        }
        .fixedSize()
        .padding(10)
    }
}

// MARK: - View

struct RegionOverlayState: Equatable {
    var selection: CGRect?
    var dimAll = false
    var handles = false
    var sizeBadge = false
    var controlBar = false
}

/// One screen of the live region picker: the real screen shows through, dimmed outside the selection.
final class RegionOverlayView: OverlayView {
    private let chrome = SelectionChrome()
    private let sizeBadge = GlassCapsuleLabel()
    private var state = RegionOverlayState()
    private(set) var bar: NSHostingView<RegionControlBar>?

    init(screenIndex: Int, screenFrame: CGRect, scale: CGFloat) {
        super.init(screenIndex: screenIndex, screenFrame: screenFrame)
        guard let root = canvas.layer else { return }
        // Nearly transparent fill so every pixel of the overlay receives the mouse.
        root.backgroundColor = NSColor.black.withAlphaComponent(0.003).cgColor
        chrome.install(in: root, bounds: bounds, scale: scale)
        addSubview(sizeBadge)
    }

    func apply(_ new: RegionOverlayState, makeBar: () -> NSHostingView<RegionControlBar>) {
        guard new != state else { return }
        state = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        chrome.setSelection(new.selection, dimAll: new.dimAll, showHandles: new.handles)

        if new.sizeBadge, let r = new.selection {
            sizeBadge.set(text: SelectionMath.sizeLabel(r.size))
            sizeBadge.setFrameOrigin(SelectionMath.hudOrigin(size: sizeBadge.frame.size, near: r, in: bounds,
                                                             gap: 8, alignment: .leading))
            sizeBadge.isHidden = false
        } else {
            sizeBadge.isHidden = true
        }

        if new.controlBar, let r = new.selection {
            let bar = self.bar ?? makeBar()
            if bar.superview !== self { addSubview(bar) }
            self.bar = bar
            let size = bar.fittingSize
            bar.setFrameSize(size)
            bar.setFrameOrigin(SelectionMath.hudOrigin(size: size, near: r, in: bounds, gap: 2))
            bar.isHidden = false
        } else {
            bar?.isHidden = true
        }
    }

    func barContains(_ global: CGPoint) -> Bool {
        guard let bar, !bar.isHidden else { return false }
        return bar.frame.contains(local(global))
    }

    func removeBar() {
        bar?.removeFromSuperview()
        bar = nil
    }

    func refreshColors() {
        chrome.refreshColors()
    }

    /// The session sets the cursor itself (crosshair, hand, resize arrows) as the pointer moves.
    override func resetCursorRects() {}
}

// MARK: - Selection editing

/// The adjustable selection of the live pickers (the region picker and the capture toolbar's area
/// modes). Drag outside it to draw a new one (Shift: square, Option: from the centre, hold Space to
/// move it while drawing), drag inside it to move it, drag a handle to resize it; arrow keys nudge it
/// and Option-arrows resize it. A click without a drag never changes it.
///
/// Points are AppKit global coordinates. The owner forwards input and redraws from `displayed()`.
@MainActor
final class SelectionEditor {
    typealias Selection = (rect: CGRect, screenIndex: Int)

    enum Interaction {
        case idle
        /// Button down, not yet dragged past the click threshold.
        case pending(origin: CGPoint, screenIndex: Int)
        case drawing(anchor: CGPoint, current: CGPoint, screenIndex: Int)
        case moving(start: CGPoint, rect: CGRect)
        case resizing(SelectionMath.Handle, rect: CGRect)
    }

    /// What releasing the mouse button did.
    enum Release: Equatable {
        /// Nothing was in progress, or the rectangle drawn was too small to keep.
        case nothing
        /// Pressed and released without dragging. The selection is unchanged.
        case click(screenIndex: Int)
        /// A new selection was drawn.
        case drew
        /// The selection was moved or resized.
        case adjusted
    }

    /// Hold-Space move of a selection while it is being drawn (values from when Space went down).
    private struct DrawMove {
        let pointer: CGPoint
        let anchor: CGPoint
        let current: CGPoint
        let rect: CGRect
    }

    /// Frames of the screens a selection can be on, indexed like the overlays.
    let frames: [CGRect]
    private(set) var selection: Selection?
    private(set) var interaction: Interaction = .idle
    private var drawMove: DrawMove?
    /// Modifier keys of the latest event (Shift draws a square, Option draws from the centre).
    var modifiers: NSEvent.ModifierFlags = []
    /// The pointer as of the latest event.
    var pointer: CGPoint

    init(frames: [CGRect], pointer: CGPoint) {
        self.frames = frames
        self.pointer = pointer
    }

    var isIdle: Bool {
        if case .idle = interaction { return true }
        return false
    }

    var isDrawing: Bool {
        if case .drawing = interaction { return true }
        return false
    }

    var isResizing: Bool {
        if case .resizing = interaction { return true }
        return false
    }

    func select(_ rect: CGRect, screenIndex: Int) {
        guard frames.indices.contains(screenIndex) else { return }
        selection = (rect, screenIndex)
    }

    func screenIndex(for p: CGPoint) -> Int {
        frames.firstIndex { NSMouseInRect(p, $0, false) } ?? 0
    }

    private func drawingRect(anchor: CGPoint, current: CGPoint, screenIndex: Int) -> CGRect {
        SelectionMath.selectionRect(anchor: anchor, current: current,
                                    square: modifiers.contains(.shift), fromCenter: modifiers.contains(.option),
                                    bounds: frames[screenIndex])
    }

    /// The selection as currently displayed, including a rectangle being drawn.
    func displayed() -> (rect: CGRect, screenIndex: Int, isDrawing: Bool)? {
        if case let .drawing(anchor, current, index) = interaction {
            return (drawingRect(anchor: anchor, current: current, screenIndex: index), index, true)
        }
        return selection.map { ($0.rect, $0.screenIndex, false) }
    }

    // MARK: Mouse

    func mouseDown(at point: CGPoint, screenIndex: Int) {
        pointer = point
        drawMove = nil
        if let selection, selection.screenIndex == screenIndex,
           let hit = SelectionMath.hitTest(point, rect: selection.rect) {
            switch hit {
            case .inside:
                interaction = .moving(start: point, rect: selection.rect)
            case .handle(let handle):
                interaction = .resizing(handle, rect: selection.rect)
            }
            return
        }
        interaction = .pending(origin: point, screenIndex: screenIndex)
    }

    func drag(to point: CGPoint) {
        pointer = point
        switch interaction {
        case .idle:
            return
        case let .pending(origin, index):
            guard SelectionMath.exceedsClickThreshold(from: origin, to: point) else { return }
            interaction = .drawing(anchor: origin, current: point, screenIndex: index)
        case let .drawing(anchor, _, index):
            if let move = drawMove {
                let delta = CGPoint(x: point.x - move.pointer.x, y: point.y - move.pointer.y)
                let moved = SelectionMath.movedDrag(anchor: move.anchor, current: move.current, rect: move.rect,
                                                    by: delta, within: frames[index])
                interaction = .drawing(anchor: moved.anchor, current: moved.current, screenIndex: index)
            } else {
                interaction = .drawing(anchor: anchor, current: point, screenIndex: index)
            }
        case let .moving(start, rect):
            guard let current = selection else { return }
            let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
            selection = (SelectionMath.translate(rect, by: delta, within: frames[current.screenIndex]), current.screenIndex)
        case let .resizing(handle, rect):
            guard let current = selection else { return }
            selection = (SelectionMath.resize(rect, handle: handle, to: point, bounds: frames[current.screenIndex]),
                         current.screenIndex)
        }
    }

    func mouseUp(at point: CGPoint) -> Release {
        drag(to: point)
        let finished = interaction
        interaction = .idle
        drawMove = nil
        switch finished {
        case .idle:
            return .nothing
        case let .pending(_, index):
            return .click(screenIndex: index)
        case let .drawing(anchor, current, index):
            let rect = drawingRect(anchor: anchor, current: current, screenIndex: index)
            guard SelectionMath.isCapturable(rect) else { return .nothing }
            selection = (rect, index)
            return .drew
        case .moving, .resizing:
            return .adjusted
        }
    }

    // MARK: Keyboard

    /// Space went down: while drawing, the rectangle follows the pointer until Space goes up.
    func beginDrawMove() {
        guard drawMove == nil, case let .drawing(anchor, current, index) = interaction else { return }
        drawMove = DrawMove(pointer: pointer, anchor: anchor, current: current,
                            rect: drawingRect(anchor: anchor, current: current, screenIndex: index))
    }

    func endDrawMove() {
        drawMove = nil
    }

    /// Arrow keys: move the selection by `step` points (`resize`: grow or shrink it instead). While
    /// drawing, or with no selection, they move the pointer instead. Returns true when the selection
    /// itself changed.
    @discardableResult
    func nudge(_ direction: CGPoint, step: CGFloat, resize: Bool) -> Bool {
        if let selection, isIdle {
            let bounds = frames[selection.screenIndex]
            let rect = resize
                ? SelectionMath.resizeBy(selection.rect, dw: direction.x * step, dh: direction.y * step, bounds: bounds)
                : SelectionMath.translate(selection.rect, by: CGPoint(x: direction.x * step, y: direction.y * step),
                                          within: bounds)
            self.selection = (rect, selection.screenIndex)
            return true
        }
        let index: Int
        if case let .drawing(_, _, i) = interaction { index = i } else { index = screenIndex(for: pointer) }
        let target = SelectionMath.clampPointer(
            CGPoint(x: pointer.x + direction.x * step, y: pointer.y + direction.y * step),
            to: frames[index]
        )
        PointerWarp.move(to: target)
        drag(to: target)
        return false
    }

    // MARK: Cursor

    /// Crosshair to draw, open hand over the selection, resize arrows over its handles.
    func cursor(at point: CGPoint, screenIndex: Int) -> NSCursor {
        switch interaction {
        case .moving: return .closedHand
        case .resizing(let handle, _): return Self.cursor(for: handle)
        case .drawing, .pending: return .crosshair
        case .idle: break
        }
        guard let selection, selection.screenIndex == screenIndex,
              let hit = SelectionMath.hitTest(point, rect: selection.rect) else { return .crosshair }
        switch hit {
        case .inside: return .openHand
        case .handle(let handle): return Self.cursor(for: handle)
        }
    }

    static func cursor(for handle: SelectionMath.Handle) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch handle {
        case .topLeft: position = .topLeft
        case .top: position = .top
        case .topRight: position = .topRight
        case .right: position = .right
        case .bottomRight: position = .bottomRight
        case .bottom: position = .bottom
        case .bottomLeft: position = .bottomLeft
        case .left: position = .left
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }
}

// MARK: - Session

/// Runs the live, adjustable region picker used before a scrolling capture (and anything else that
/// needs a rectangle rather than pixels).
@MainActor
final class RegionPickerSession: OverlayEventHandler {
    typealias Result = (rect: CGRect, screen: NSScreen)

    private let confirmTitle: String
    private let confirmSymbol: String
    private let screens: [NSScreen]
    private let editor: SelectionEditor
    private let activation = ActivationGuard()
    private let barModel = RegionBarModel()

    private var overlays: [(window: OverlayWindow, view: RegionOverlayView)] = []
    private var continuation: CheckedContinuation<Result?, Never>?
    private var observers: [NSObjectProtocol] = []
    private var becameActive = false

    init(confirmTitle: String, confirmSymbol: String, screens: [NSScreen]) {
        self.confirmTitle = confirmTitle
        self.confirmSymbol = confirmSymbol
        self.screens = screens
        self.editor = SelectionEditor(frames: screens.map(\.frame), pointer: NSEvent.mouseLocation)
    }

    func run() async -> Result? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            present()
        }
    }

    // MARK: Presentation

    private var spokenLabel: String { "Select an area to \(confirmTitle.lowercased())" }

    private static let spokenHelp = "Drag to select an area, or press Return. Hold Space while dragging to move it."

    private func present() {
        for (i, screen) in screens.enumerated() {
            let window = OverlayWindow(screen: screen)
            window.autorecalculatesKeyViewLoop = true
            let view = RegionOverlayView(screenIndex: i, screenFrame: screen.frame, scale: screen.backingScaleFactor)
            view.handler = self
            view.setAccessibilityLabel(spokenLabel)
            view.setAccessibilityHelp(Self.spokenHelp)
            window.contentView = view
            window.initialFirstResponder = view
            overlays.append((window, view))
        }

        activation.activateSelf()
        let active = editor.screenIndex(for: editor.pointer)
        for (i, overlay) in overlays.enumerated() where i != active {
            overlay.window.orderFrontRegardless()
        }
        if overlays.indices.contains(active) {
            overlays[active].window.makeKeyAndOrderFront(nil)
            overlays[active].window.makeFirstResponder(overlays[active].view)
        }
        NSCursor.crosshair.set()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive = true }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // The user switched apps (e.g. ⌘-Tab): Return and Esc would now go to that app while the
            // overlay still covers every screen, so cancel and leave focus where they put it.
            MainActor.assumeIsolated {
                guard let self, self.becameActive else { return }
                self.activation.forgo()
                self.finish(nil)
            }
        })
        if NSApp.isActive { becameActive = true }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.overlays.forEach { $0.view.refreshColors() } }
        })

        render()
        announceForAccessibility(spokenLabel)
    }

    private func finish(_ result: Result?) {
        guard let continuation else { return }
        self.continuation = nil
        for token in observers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers.removeAll()
        for overlay in overlays {
            overlay.view.handler = nil
            overlay.view.removeBar()
            overlay.window.orderOut(nil)
            overlay.window.close()
        }
        overlays.removeAll()
        NSCursor.arrow.set()
        activation.restore()
        continuation.resume(returning: result)
    }

    private func confirm() {
        guard let selection = editor.selection, SelectionMath.isCapturable(selection.rect) else { return }
        finish((selection.rect.integral, screens[selection.screenIndex]))
    }

    private func cancel() {
        finish(nil)
    }

    // MARK: Rendering

    private func render() {
        let shown = editor.displayed()
        if let shown, !shown.isDrawing, barModel.size != shown.rect.size {
            barModel.size = shown.rect.size
        }
        for (i, overlay) in overlays.enumerated() {
            var state = RegionOverlayState()
            if let shown {
                if shown.screenIndex == i {
                    state.selection = overlay.view.local(shown.rect)
                    state.handles = !shown.isDrawing
                    state.sizeBadge = shown.isDrawing
                    state.controlBar = !shown.isDrawing
                } else {
                    state.dimAll = true
                }
            }
            overlay.view.apply(state, makeBar: makeBar)
        }
    }

    private func makeBar() -> NSHostingView<RegionControlBar> {
        let bar = NSHostingView(rootView: RegionControlBar(
            model: barModel,
            confirmTitle: confirmTitle,
            confirmSymbol: confirmSymbol,
            onCancel: { [weak self] in self?.cancel() },
            onConfirm: { [weak self] in self?.confirm() }
        ))
        bar.sizingOptions = [.intrinsicContentSize]
        return bar
    }

    private func selectionDidChange(announce: Bool) {
        render()
        if announce, let selection = editor.selection {
            announceForAccessibility("Selected \(SelectionMath.spokenSize(selection.rect.size)). Press Return to \(confirmTitle.lowercased()).")
        }
    }

    // MARK: OverlayEventHandler

    func overlayMouseDown(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        editor.modifiers = event.modifierFlags
        editor.mouseDown(at: point, screenIndex: view.screenIndex)
        updateCursor(at: point, in: view)
    }

    func overlayMouseDragged(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        editor.modifiers = event.modifierFlags
        editor.drag(to: point)
        render()
    }

    func overlayMouseUp(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        editor.modifiers = event.modifierFlags
        switch editor.mouseUp(at: point) {
        case .drew:
            selectionDidChange(announce: true)
        case .adjusted:
            selectionDidChange(announce: false)
        case .click, .nothing:
            // A click without a drag leaves the selection as it is.
            render()
        }
        updateCursor(at: point, in: view)
    }

    func overlayMouseMoved(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        editor.pointer = point
        updateCursor(at: point, in: view)
    }

    private func updateCursor(at point: CGPoint, in view: OverlayView) {
        overlayCursor(view, at: point).set()
    }

    func overlayCancel(_ view: OverlayView) {
        cancel()
    }

    func overlayKeyDown(_ view: OverlayView, event: NSEvent) {
        editor.modifiers = event.modifierFlags
        let code = event.keyCode
        if code == KeyCode.escape {
            cancel()
            return
        }
        if KeyCode.isConfirm(code) {
            confirmWithKeyboard()
            return
        }
        if code == KeyCode.space {
            if !event.isARepeat { editor.beginDrawMove() }
            return
        }
        if code == KeyCode.tab {
            // Move keyboard focus into the control bar (when Full Keyboard Access makes it focusable).
            if event.modifierFlags.contains(.shift) { view.window?.selectPreviousKeyView(nil) } else { view.window?.selectNextKeyView(nil) }
            return
        }
        if let dir = KeyCode.arrowDirection(code) {
            let flags = event.modifierFlags
            editor.nudge(dir, step: flags.contains(.shift) ? 10 : 1, resize: flags.contains(.option))
            render()
        }
    }

    func overlayKeyUp(_ view: OverlayView, event: NSEvent) {
        if event.keyCode == KeyCode.space { editor.endDrawMove() }
    }

    func overlayFlagsChanged(_ view: OverlayView, event: NSEvent) {
        editor.modifiers = event.modifierFlags
        if editor.isDrawing { render() }
    }

    func overlayCursor(_ view: OverlayView, at point: CGPoint) -> NSCursor {
        if let regionView = view as? RegionOverlayView, regionView.barContains(point) { return .arrow }
        return editor.cursor(at: point, screenIndex: view.screenIndex)
    }

    // MARK: Keyboard operation

    /// Return confirms the selection. With none yet, it starts a centred selection on the screen under
    /// the pointer, which the arrow keys adjust (Option-arrows resize).
    private func confirmWithKeyboard() {
        if editor.selection != nil {
            confirm()
            return
        }
        guard editor.isIdle else { return }
        let index = editor.screenIndex(for: editor.pointer)
        editor.select(SelectionMath.defaultSelection(in: editor.frames[index]), screenIndex: index)
        selectionDidChange(announce: true)
    }
}
