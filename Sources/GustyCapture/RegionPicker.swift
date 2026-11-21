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

// MARK: - Session

/// Runs the live, adjustable region picker used before recording (and anything else that needs a
/// rectangle rather than pixels).
@MainActor
final class RegionPickerSession: OverlayEventHandler {
    typealias Result = (rect: CGRect, screen: NSScreen)

    private enum Interaction {
        case idle
        /// Button down, not yet dragged past the click threshold.
        case pending(origin: CGPoint, screenIndex: Int)
        case drawing(anchor: CGPoint, current: CGPoint, screenIndex: Int)
        case moving(start: CGPoint, rect: CGRect)
        case resizing(SelectionMath.Handle, rect: CGRect)
    }

    /// Hold-Space move of a selection while it is being drawn (values from when Space went down).
    private struct DrawMove {
        let pointer: CGPoint
        let anchor: CGPoint
        let current: CGPoint
        let rect: CGRect
    }

    private let confirmTitle: String
    private let confirmSymbol: String
    private let allowFullScreenClick: Bool
    private let screens: [NSScreen]
    private let frames: [CGRect]
    private let activation = ActivationGuard()
    private let hint = HintPresenter()
    private let barModel = RegionBarModel()

    private var overlays: [(window: OverlayWindow, view: RegionOverlayView)] = []
    private var continuation: CheckedContinuation<Result?, Never>?
    private var observers: [NSObjectProtocol] = []
    private var becameActive = false

    private var selection: (rect: CGRect, screenIndex: Int)?
    private var interaction: Interaction = .idle
    private var drawMove: DrawMove?
    private var pointer: CGPoint
    private var modifiers: NSEvent.ModifierFlags = []

    init(confirmTitle: String, confirmSymbol: String, allowFullScreenClick: Bool, screens: [NSScreen]) {
        self.confirmTitle = confirmTitle
        self.confirmSymbol = confirmSymbol
        self.allowFullScreenClick = allowFullScreenClick
        self.screens = screens
        self.frames = screens.map(\.frame)
        self.pointer = NSEvent.mouseLocation
    }

    func run() async -> Result? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            present()
        }
    }

    // MARK: Presentation

    private func present() {
        for (i, screen) in screens.enumerated() {
            let window = OverlayWindow(screen: screen)
            window.autorecalculatesKeyViewLoop = true
            let view = RegionOverlayView(screenIndex: i, screenFrame: frames[i], scale: screen.backingScaleFactor)
            view.handler = self
            view.setAccessibilityLabel("Select an area to \(confirmTitle.lowercased())")
            view.setAccessibilityHelp(hints().map(\.spoken).joined(separator: ". "))
            window.contentView = view
            window.initialFirstResponder = view
            overlays.append((window, view))
        }

        activation.activateSelf()
        let active = screenIndex(for: pointer)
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
        showHint(on: active)
        announceForAccessibility(hints().map(\.spoken).joined(separator: ". "))
    }

    private func finish(_ result: Result?) {
        guard let continuation else { return }
        self.continuation = nil
        for token in observers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers.removeAll()
        hint.tearDown()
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
        guard let selection, SelectionMath.isCapturable(selection.rect) else { return }
        finish((selection.rect.integral, screens[selection.screenIndex]))
    }

    private func cancel() {
        finish(nil)
    }

    // MARK: Hints

    private func hints() -> [OverlayHint] {
        var hints: [OverlayHint] = [.drag("Drag to select an area")]
        if allowFullScreenClick {
            hints.append(.click("Click for the whole screen"))
        } else {
            hints.append(.key("Space", "Hold to move"))
        }
        hints.append(.escape)
        return hints
    }

    private func showHint(on index: Int) {
        guard overlays.indices.contains(index) else { return }
        let screen = screens[index]
        hint.show(hints(), in: overlays[index].view, bottomInset: screen.visibleFrame.minY - screen.frame.minY + 28)
    }

    // MARK: Geometry

    private func screenIndex(for p: CGPoint) -> Int {
        frames.firstIndex { NSMouseInRect(p, $0, false) } ?? 0
    }

    private func drawingRect(anchor: CGPoint, current: CGPoint, screenIndex: Int) -> CGRect {
        SelectionMath.selectionRect(anchor: anchor, current: current,
                                    square: modifiers.contains(.shift), fromCenter: modifiers.contains(.option),
                                    bounds: frames[screenIndex])
    }

    /// The selection as currently displayed (including a drag in progress).
    private func displayedSelection() -> (rect: CGRect, screenIndex: Int, isDrawing: Bool)? {
        if case let .drawing(anchor, current, index) = interaction {
            return (drawingRect(anchor: anchor, current: current, screenIndex: index), index, true)
        }
        return selection.map { ($0.rect, $0.screenIndex, false) }
    }

    // MARK: Rendering

    private func render() {
        let shown = displayedSelection()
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
        hint.hide(animated: true)
        render()
        if announce, let selection {
            announceForAccessibility("Selected \(SelectionMath.spokenSize(selection.rect.size)). Press Return to \(confirmTitle.lowercased()), or Escape to cancel.")
        }
    }

    // MARK: OverlayEventHandler

    func overlayMouseDown(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        modifiers = event.modifierFlags
        if let selection, selection.screenIndex == view.screenIndex,
           let hit = SelectionMath.hitTest(point, rect: selection.rect) {
            switch hit {
            case .inside:
                interaction = .moving(start: point, rect: selection.rect)
                NSCursor.closedHand.set()
            case .handle(let handle):
                interaction = .resizing(handle, rect: selection.rect)
            }
            return
        }
        interaction = .pending(origin: point, screenIndex: view.screenIndex)
    }

    func overlayMouseDragged(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        modifiers = event.modifierFlags
        dragTo(point)
    }

    private func dragTo(_ point: CGPoint) {
        switch interaction {
        case .idle:
            return
        case let .pending(origin, index):
            guard SelectionMath.exceedsClickThreshold(from: origin, to: point) else { return }
            interaction = .drawing(anchor: origin, current: point, screenIndex: index)
            hint.hide(animated: true)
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
            selection = (SelectionMath.resize(rect, handle: handle, to: point, bounds: frames[current.screenIndex]), current.screenIndex)
        }
        render()
    }

    func overlayMouseUp(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        modifiers = event.modifierFlags
        dragTo(point)
        let finished = interaction
        interaction = .idle
        drawMove = nil
        switch finished {
        case .idle:
            break
        case let .pending(_, index):
            // A click without dragging.
            if selection == nil, allowFullScreenClick {
                finish((frames[index].integral, screens[index]))
                return
            }
        case let .drawing(anchor, current, index):
            let rect = drawingRect(anchor: anchor, current: current, screenIndex: index)
            if SelectionMath.isCapturable(rect) {
                selection = (rect, index)
                selectionDidChange(announce: true)
                updateCursor(at: point, in: view)
                return
            }
        case .moving, .resizing:
            selectionDidChange(announce: false)
            updateCursor(at: point, in: view)
            return
        }
        render()
        updateCursor(at: point, in: view)
    }

    func overlayMouseMoved(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        pointer = point
        updateCursor(at: point, in: view)
    }

    private func updateCursor(at point: CGPoint, in view: OverlayView) {
        overlayCursor(view, at: point).set()
    }

    func overlayCancel(_ view: OverlayView) {
        cancel()
    }

    func overlayKeyDown(_ view: OverlayView, event: NSEvent) {
        modifiers = event.modifierFlags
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
            if !event.isARepeat, drawMove == nil, case let .drawing(anchor, current, index) = interaction {
                drawMove = DrawMove(pointer: pointer, anchor: anchor, current: current,
                                    rect: drawingRect(anchor: anchor, current: current, screenIndex: index))
            }
            return
        }
        if code == KeyCode.tab {
            // Move keyboard focus into the control bar (when Full Keyboard Access makes it focusable).
            if modifiers.contains(.shift) { view.window?.selectPreviousKeyView(nil) } else { view.window?.selectNextKeyView(nil) }
            return
        }
        if let dir = KeyCode.arrowDirection(code) {
            let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
            if let selection, case .idle = interaction {
                let bounds = frames[selection.screenIndex]
                let rect = modifiers.contains(.option)
                    ? SelectionMath.resizeBy(selection.rect, dw: dir.x * step, dh: dir.y * step, bounds: bounds)
                    : SelectionMath.translate(selection.rect, by: CGPoint(x: dir.x * step, y: dir.y * step), within: bounds)
                self.selection = (rect, selection.screenIndex)
                render()
            } else {
                nudgePointer(dir, step: step)
            }
        }
    }

    func overlayKeyUp(_ view: OverlayView, event: NSEvent) {
        if event.keyCode == KeyCode.space { drawMove = nil }
    }

    func overlayFlagsChanged(_ view: OverlayView, event: NSEvent) {
        modifiers = event.modifierFlags
        if case .drawing = interaction { render() }
    }

    func overlayCursor(_ view: OverlayView, at point: CGPoint) -> NSCursor {
        if let regionView = view as? RegionOverlayView, regionView.barContains(point) { return .arrow }
        switch interaction {
        case .moving: return .closedHand
        case .resizing(let handle, _): return Self.cursor(for: handle)
        case .drawing, .pending: return .crosshair
        case .idle: break
        }
        guard let selection, selection.screenIndex == view.screenIndex,
              let hit = SelectionMath.hitTest(point, rect: selection.rect) else { return .crosshair }
        switch hit {
        case .inside: return .openHand
        case .handle(let handle): return Self.cursor(for: handle)
        }
    }

    private static func cursor(for handle: SelectionMath.Handle) -> NSCursor {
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

    // MARK: Keyboard operation

    /// Return confirms a selection; with none, it picks the whole screen (when allowed) or starts a
    /// centred selection that can be adjusted with the arrow keys (Option-arrows resize).
    private func confirmWithKeyboard() {
        if selection != nil {
            confirm()
            return
        }
        let index = screenIndex(for: pointer)
        if allowFullScreenClick {
            finish((frames[index].integral, screens[index]))
            return
        }
        interaction = .idle
        selection = (SelectionMath.defaultSelection(in: frames[index]), index)
        selectionDidChange(announce: true)
    }

    private func nudgePointer(_ direction: CGPoint, step: CGFloat) {
        let index: Int
        if case let .drawing(_, _, i) = interaction { index = i } else { index = screenIndex(for: pointer) }
        let target = SelectionMath.clampPointer(
            CGPoint(x: pointer.x + direction.x * step, y: pointer.y + direction.y * step),
            to: frames[index]
        )
        PointerWarp.move(to: target)
        pointer = target
        dragTo(target)
    }
}
