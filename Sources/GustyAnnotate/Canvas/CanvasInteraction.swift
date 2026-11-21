import AppKit
import Carbon.HIToolbox
import GustyCore

/// An in-progress mouse drag on the canvas.
enum CanvasGesture {
    /// Drawing a new annotation (already in the content; committed on mouse-up).
    case create(id: UUID, origin: CGPoint, snapshot: EditorContent)
    /// Moving an annotation (`actionName` is "Add Step" when the drag places a new step).
    case move(id: UUID, origin: CGPoint, original: Annotation, snapshot: EditorContent, actionName: String)
    /// Dragging a resize handle or an arrow/line end point.
    case reshape(id: UUID, handle: HandleKind, original: Annotation, snapshot: EditorContent)
    case cropNew(origin: CGPoint)
    case cropMove(origin: CGPoint, original: CGRect)
    case cropResize(handle: HandleKind, original: CGRect)
}

extension CanvasView {
    /// Hit tolerance in image points (constant on screen).
    var hitTolerance: CGFloat { 5 / magnification }
    var handleRadius: CGFloat { 8 / magnification }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if textEditor != nil {
            // Clicking outside the text being typed commits it (and nothing else happens).
            finishTextEditing(commit: true)
            return
        }
        window?.makeFirstResponder(self)
        let p = imagePoint(for: event)

        if model.isCropping {
            beginCropGesture(at: p)
            return
        }
        let mode = hitMode(modifiers: event.modifierFlags)
        if event.clickCount == 2, let hit = topmost(at: p, mode: mode), hit.kind == .text {
            gesture = nil
            beginEditing(hit)
            return
        }
        if let selected = model.selectedAnnotation, let handle = handle(at: p, of: selected) {
            gesture = .reshape(id: selected.id, handle: handle, original: selected, snapshot: model.content)
            return
        }
        if let hit = topmost(at: p, mode: mode) {
            model.select(hit.id)
            gesture = .move(id: hit.id, origin: p, original: hit, snapshot: model.content, actionName: "Move \(hit.kind.displayName)")
            NSCursor.closedHand.set()
            return
        }

        // ⌘ turns any tool into Select for the click, so it never draws.
        let tool = mode == .select ? .select : model.tool
        // Steps and text are placed where the click is; in the grey margin or the backdrop padding
        // they would be clipped away (yet still counted), so a click there just deselects.
        let onImage = model.isOnVisibleImage(p, tolerance: hitTolerance)
        switch tool {
        case .select, .crop:
            model.select(nil)
        case .text:
            model.select(nil)
            if onImage { beginNewText(at: p) }
        case .step:
            guard onImage else { model.select(nil); return }
            let step = Annotation.step(at: p, style: model.style(for: .step))
            let snapshot = model.content
            model.updateLive { $0.annotations.append(step) }
            model.select(step.id)
            gesture = .move(id: step.id, origin: p, original: step, snapshot: snapshot, actionName: "Add Step")
        default:
            guard let kind = tool.creationKind(redactionKind: model.redactionKind) else { return }
            let style = model.style(for: tool)
            let annotation: Annotation
            switch kind.geometry {
            case .segment: annotation = Annotation(kind: kind, style: style, points: [p, p])
            case .region: annotation = .region(kind, CGRect(origin: p, size: .zero), style: style)
            case .stroke: annotation = .stroke(kind, points: [p], style: style)
            case .text, .point: return
            }
            if kind.isRedaction { requestSource(kind) }
            model.select(nil)
            let snapshot = model.content
            model.updateLive { $0.annotations.append(annotation) }
            gesture = .create(id: annotation.id, origin: p, snapshot: snapshot)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let gesture else { return }
        autoscroll(with: event)
        let p = imagePoint(for: event)
        let shift = event.modifierFlags.contains(.shift)
        switch gesture {
        case let .create(id, origin, _):
            guard let i = model.content.index(of: id) else { return }
            let current = model.content.annotations[i]
            var a = current
            switch a.kind.geometry {
            case .segment:
                a.end = shift ? Constrain.angle(from: origin, to: p) : p
            case .region:
                a.rect = Constrain.rect(from: origin, to: shift ? Constrain.square(from: origin, to: p) : p)
            case .stroke:
                if shift {
                    a.points = [origin, Constrain.angle(from: origin, to: p)]
                } else if let last = a.points.last, hypot(p.x - last.x, p.y - last.y) >= 1.2 / magnification {
                    a.points.append(p)
                }
            case .text, .point:
                break
            }
            if a != current { model.updateLive { $0.annotations[i] = a } }
        case let .move(id, origin, original, _, _):
            guard let i = model.content.index(of: id) else { return }
            var delta = CGVector(dx: p.x - origin.x, dy: p.y - origin.y)
            if shift { delta = Constrain.axis(delta) }
            let moved = original.translated(by: delta)
            model.updateLive { $0.annotations[i] = moved }
        case let .reshape(id, handle, original, _):
            guard let i = model.content.index(of: id) else { return }
            var a = original
            switch handle {
            case .start: a.start = shift ? Constrain.angle(from: original.end, to: p) : p
            case .end: a.end = shift ? Constrain.angle(from: original.start, to: p) : p
            default: a.rect = AnnotationGeometry.resize(original.rect, handle: handle, to: p, square: shift)
            }
            model.updateLive { $0.annotations[i] = a }
        case let .cropNew(origin):
            model.setCropDraft(Constrain.rect(from: origin, to: shift ? Constrain.square(from: origin, to: p) : p))
        case let .cropMove(origin, original):
            let b = model.imageBounds
            var r = original.offsetBy(dx: p.x - origin.x, dy: p.y - origin.y)
            r.origin.x = min(max(r.minX, b.minX), b.maxX - r.width)
            r.origin.y = min(max(r.minY, b.minY), b.maxY - r.height)
            model.setCropDraft(r)
        case let .cropResize(handle, original):
            model.setCropDraft(AnnotationGeometry.resize(original, handle: handle, to: p, square: shift))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let finished = gesture else { return }
        gesture = nil
        switch finished {
        case let .create(id, _, snapshot):
            guard let a = model.content.annotation(id) else { break }
            if isTooSmall(a) || isOffImage(a) {
                model.revert(to: snapshot)
            } else {
                if a.kind.geometry == .stroke, a.points.count > 2, let i = model.content.index(of: id) {
                    let smoothed = StrokeSmoothing.smooth(a.points)
                    model.updateLive { $0.annotations[i].points = smoothed }
                }
                model.commit(from: snapshot, actionName: "Add \(a.kind.displayName)")
                model.select(id)
            }
        case let .move(_, _, _, snapshot, actionName):
            model.commit(from: snapshot, actionName: actionName)
        case let .reshape(id, handle, original, snapshot):
            if let a = model.content.annotation(id), a.kind.geometry == .region, isTooSmall(a) {
                model.revert(to: snapshot)
            } else {
                let verb = handle == .start || handle == .end ? "Reshape" : "Resize"
                model.commit(from: snapshot, actionName: "\(verb) \(original.kind.displayName)")
            }
        case .cropNew, .cropMove, .cropResize:
            if model.cropDraft.width < 4 || model.cropDraft.height < 4 { model.resetCropDraft() }
        }
        refreshCursor(at: imagePoint(for: event))
    }

    private func isTooSmall(_ a: Annotation) -> Bool {
        let minimum = 3 / magnification
        switch a.kind.geometry {
        case .segment: return hypot(a.end.x - a.start.x, a.end.y - a.start.y) < minimum * 1.5
        case .region:
            let r = a.rect.standardized
            return max(r.width, r.height) < minimum * 1.5 || min(r.width, r.height) < 1 / magnification
        case .stroke, .text, .point: return false
        }
    }

    /// A mark drawn entirely in the margin or backdrop padding would never be seen or exported.
    private func isOffImage(_ a: Annotation) -> Bool {
        let frame = AnnotationGeometry.frame(of: a).insetBy(dx: -hitTolerance, dy: -hitTolerance)
        return !frame.intersects(model.visibleImageRect)
    }

    /// Esc while dragging puts everything back as it was.
    func cancelGesture() {
        guard let active = gesture else { return }
        gesture = nil
        switch active {
        case let .create(_, _, snapshot), let .move(_, _, _, snapshot, _), let .reshape(_, _, _, snapshot):
            model.revert(to: snapshot)
        case .cropNew, .cropMove, .cropResize:
            break
        }
    }

    private func beginCropGesture(at p: CGPoint) {
        let crop = model.cropDraft
        if let handle = AnnotationGeometry.rectHandles(crop).first(where: { hypot($0.point.x - p.x, $0.point.y - p.y) <= handleRadius * 1.3 })?.kind {
            gesture = .cropResize(handle: handle, original: crop)
        } else if crop.contains(p) {
            gesture = .cropMove(origin: p, original: crop)
            NSCursor.closedHand.set()
        } else {
            gesture = .cropNew(origin: p)
        }
    }

    // MARK: Hit testing helpers

    func topmost(at p: CGPoint, mode: HitMode) -> Annotation? {
        AnnotationGeometry.topmost(in: model.content.annotations, at: p, tolerance: hitTolerance, excluding: model.editingTextID, mode: mode)
    }

    /// Drawing tools pick marks up only by their ink, so new marks can start inside a spotlight,
    /// redaction, highlight or filled shape. The Select tool — or ⌘ held with any tool — picks up
    /// anything. Without `modifiers`, the event being handled decides.
    func hitMode(modifiers: NSEvent.ModifierFlags? = nil) -> HitMode {
        let flags = modifiers ?? NSApp.currentEvent?.modifierFlags ?? []
        return model.tool == .select || flags.contains(.command) ? .select : .draw
    }

    func handle(at p: CGPoint, of a: Annotation) -> HandleKind? {
        AnnotationGeometry.handles(for: a)
            .filter { hypot($0.point.x - p.x, $0.point.y - p.y) <= handleRadius }
            .min { hypot($0.point.x - p.x, $0.point.y - p.y) < hypot($1.point.x - p.x, $1.point.y - p.y) }?
            .kind
    }

    // MARK: Cursor & hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard gesture == nil else { return }
        let p = imagePoint(for: event)
        updateHover(at: p, modifiers: event.modifierFlags)
        refreshCursor(at: p)
    }

    /// Pressing or releasing ⌘ changes what a click would pick up.
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard gesture == nil, let window, window.isKeyWindow else { return }
        let p = markupView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        updateHover(at: p, modifiers: event.modifierFlags)
        refreshCursor(at: p)
    }

    private func updateHover(at p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        let hovered = model.isCropping ? nil : topmost(at: p, mode: hitMode(modifiers: modifiers))?.id
        if hovered != hoverID {
            hoverID = hovered
            overlay?.needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverID != nil {
            hoverID = nil
            overlay?.needsDisplay = true
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        refreshCursor(at: imagePoint(for: event))
    }

    func refreshCursor(at point: CGPoint? = nil) {
        guard let window, window.isKeyWindow else { return }
        let p = point ?? markupView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        cursor(at: p).set()
    }

    private func cursor(at p: CGPoint) -> NSCursor {
        if model.isCropping {
            if let h = AnnotationGeometry.rectHandles(model.cropDraft).first(where: { hypot($0.point.x - p.x, $0.point.y - p.y) <= handleRadius * 1.3 })?.kind {
                return Self.resizeCursor(for: h)
            }
            return model.cropDraft.contains(p) ? .openHand : .crosshair
        }
        if let a = model.selectedAnnotation, let h = handle(at: p, of: a) {
            return h == .start || h == .end ? .crosshair : Self.resizeCursor(for: h)
        }
        let mode = hitMode()
        if topmost(at: p, mode: mode) != nil { return .openHand }
        if mode == .select { return .arrow }
        switch model.tool {
        case .select: return .arrow
        case .text: return .iBeam
        default: return .crosshair
        }
    }

    static func resizeCursor(for handle: HandleKind) -> NSCursor {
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
        case .start, .end: return .crosshair
        }
        return .frameResize(position: position, directions: .all)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard textEditor == nil else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch Int(event.keyCode) {
        case kVK_Escape:
            cancelOperation(nil)
            return
        case kVK_Delete, kVK_ForwardDelete:
            if gesture == nil, !model.isCropping { model.deleteSelection() }
            return
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if model.isCropping {
                model.applyCrop()
            } else if let a = model.selectedAnnotation, a.kind == .text {
                beginEditing(a)
            } else {
                insertAnnotationFromKeyboard()
            }
            return
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            // Only plain and Shift-arrows nudge; ⌘/⌥/⌃-arrows mean something else everywhere.
            guard flags.subtracting(.shift).isEmpty else { break }
            switch Int(event.keyCode) {
            case kVK_LeftArrow: nudge(dx: -step, dy: 0)
            case kVK_RightArrow: nudge(dx: step, dy: 0)
            case kVK_UpArrow: nudge(dx: 0, dy: -step)
            default: nudge(dx: 0, dy: step)
            }
            return
        default:
            break
        }
        if flags.isEmpty, gesture == nil, let c = event.charactersIgnoringModifiers?.lowercased().first, let tool = EditorTool.forShortcut(c) {
            if model.isCropping, tool != .crop { model.applyCrop(switchTool: false) }
            model.tool = tool
            announceForAccessibility("\(tool.name) tool")
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if gesture != nil {
            cancelGesture()
        } else if model.isCropping {
            model.cancelCrop()
        } else if model.selectedID != nil {
            model.select(nil)
        }
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        guard gesture == nil, !model.isCropping else { return }
        model.nudgeSelection(dx: dx, dy: dy)
    }

    /// Return with a drawing tool (and nothing selected) inserts that mark in the middle of the
    /// view, so everything can be created without a mouse. Arrow keys then move it.
    func insertAnnotationFromKeyboard() {
        let area = visibleImageArea
        let c = CGPoint(x: area.midX, y: area.midY)
        let tool = model.tool
        guard let kind = tool.creationKind(redactionKind: model.redactionKind) else { return }
        let style = model.style(for: tool)
        let w = min(160, area.width * 0.4), h = min(100, area.height * 0.3)
        switch kind.geometry {
        case .segment:
            model.add(Annotation(kind: kind, style: style, points: [CGPoint(x: c.x - w / 2, y: c.y + h / 2), CGPoint(x: c.x + w / 2, y: c.y - h / 2)]))
        case .region:
            if kind.isRedaction { requestSource(kind) }
            model.add(.region(kind, CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), style: style))
        case .stroke:
            model.add(.stroke(kind, points: [CGPoint(x: c.x - w / 2, y: c.y), CGPoint(x: c.x + w / 2, y: c.y)], style: style))
        case .text:
            beginNewText(at: c)
            return
        case .point:
            model.add(.step(at: c, style: style))
        }
        announceForAccessibility("\(kind.displayName) added")
    }

    // MARK: Text editing

    func beginNewText(at p: CGPoint) {
        let style = model.style(for: .text)
        let fontSize = CGFloat(style.fontSize)
        let pad = TextLayout.padding(fontSize: fontSize)
        let lineHeight = TextLayout.textSize(text: "", fontSize: fontSize).height
        // Put the caret where the user clicked.
        let origin = CGPoint(x: p.x - pad.width, y: p.y - pad.height - lineHeight / 2)
        let a = Annotation.text("", at: origin, style: style)
        model.beginTextEditing(a, isNew: true)
        showTextEditor(for: a)
    }

    func beginEditing(_ a: Annotation) {
        guard a.kind == .text else { return }
        model.beginTextEditing(a, isNew: false)
        showTextEditor(for: a)
    }

    private func showTextEditor(for a: Annotation) {
        let editor = InlineTextEditor(annotation: a)
        editor.onChange = { [weak self] text in self?.model.updateEditingText(text) }
        editor.onCommit = { [weak self] in self?.finishTextEditing(commit: true) }
        markupView.addSubview(editor)
        textEditor = editor
        markupView.setNeedsDisplay(AnnotationGeometry.bounds(of: a))
        window?.makeFirstResponder(editor)
        overlay?.needsDisplay = true
    }

    /// Ends inline editing; empty text removes the annotation.
    func finishTextEditing(commit: Bool) {
        guard let editor = textEditor else { return }
        textEditor = nil
        if commit { model.updateEditingText(editor.string) }
        let wasFirstResponder = window?.firstResponder === editor
        editor.removeFromSuperview()
        model.endTextEditing(commit: commit)
        if wasFirstResponder || window?.firstResponder == nil { window?.makeFirstResponder(self) }
        markupView.needsDisplay = true
        overlay?.needsDisplay = true
    }

    var isEditingText: Bool { textEditor != nil }

    // MARK: Context menu

    /// Right-clicking a mark selects it and offers the editor's commands with their shortcuts —
    /// the app has no menu bar, so this is where they can be found. Items go up the responder
    /// chain to the window controller, which also validates them.
    override func menu(for event: NSEvent) -> NSMenu? {
        if textEditor != nil { finishTextEditing(commit: true) }
        guard !model.isCropping, gesture == nil else { return nil }
        window?.makeFirstResponder(self)
        model.select(topmost(at: imagePoint(for: event), mode: .select)?.id)
        return EditorCommands.canvasMenu()
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        let annotations = model.content.annotations
        return annotations.map { a in
            AnnotationAccessibilityElement(annotation: a, label: AnnotationAccessibility.describe(a, in: annotations), canvas: self)
        }
    }

    override func accessibilityHelp() -> String? {
        "Draw with the current tool. Press Return to add the current mark, arrow keys to move the selection, Delete to remove it. "
            + "Hold Command to select and move marks with any tool."
    }

    /// Selects `id` and runs `action` on the model (VoiceOver's Duplicate and Delete actions).
    func performAccessibilityAction(on id: UUID, _ action: (EditorModel) -> Void) -> Bool {
        guard model.content.annotation(id) != nil, !model.isCropping, gesture == nil else { return false }
        if textEditor != nil { finishTextEditing(commit: true) }
        model.select(id)
        action(model)
        return true
    }

    func invalidateAccessibilityChildren() {
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    func select(fromAccessibility id: UUID) {
        model.select(id)
        window?.makeFirstResponder(self)
    }
}

/// Exposes one annotation to VoiceOver; pressing it selects it.
final class AnnotationAccessibilityElement: NSAccessibilityElement {
    private let id: UUID
    private weak var canvas: CanvasView?

    @MainActor init(annotation: Annotation, label: String, canvas: CanvasView) {
        self.id = annotation.id
        self.canvas = canvas
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(canvas)
        let frame = canvas.markupView.convert(AnnotationGeometry.frame(of: annotation), to: nil)
        if let window = canvas.window {
            setAccessibilityFrame(window.convertToScreen(frame))
        }
        setAccessibilitySelected(canvas.model.selectedID == annotation.id)
        let id = annotation.id
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Duplicate") { [weak canvas] in
                MainActor.assumeIsolated { canvas?.performAccessibilityAction(on: id) { $0.duplicateSelection() } ?? false }
            },
            NSAccessibilityCustomAction(name: "Delete") { [weak canvas] in
                MainActor.assumeIsolated { canvas?.performAccessibilityAction(on: id) { $0.deleteSelection() } ?? false }
            },
        ])
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { canvas?.select(fromAccessibility: id) }
        return true
    }
}

enum AnnotationAccessibility {
    static func describe(_ a: Annotation, in all: [Annotation]) -> String {
        switch a.kind {
        case .text:
            let t = a.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "Text" : "Text: \(t)"
        case .step:
            return "Step \(AnnotationGeometry.stepNumbers(all)[a.id] ?? 1)"
        default:
            let colour = ColorSwatch.matching(a.style.color)?.name
            return [colour, a.kind.displayName].compactMap { $0 }.joined(separator: " ")
        }
    }
}
