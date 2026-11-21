import AppKit
import Combine
import GustyCore

/// Receives fine-grained change notifications (the canvas uses them for dirty-rect redraws).
@MainActor
protocol EditorModelObserver: AnyObject {
    func editorContentDidChange(from old: EditorContent, to new: EditorContent)
    func editorSelectionDidChange()
    func editorToolDidChange()
    func editorCropDidChange()
    /// The typing session ended (also when the model ends it, e.g. for a backdrop change).
    func editorTextEditingDidEnd()
}

extension EditorModelObserver {
    func editorContentDidChange(from old: EditorContent, to new: EditorContent) {}
    func editorSelectionDidChange() {}
    func editorToolDidChange() {}
    func editorCropDidChange() {}
    func editorTextEditingDidEnd() {}
}

/// What the style bar is editing: the selection when there is one, otherwise the active tool.
struct StyleSubject: Equatable {
    var kind: AnnotationKind
    var style: AnnotationStyle
    var isSelection: Bool
}

/// The editor's single source of truth: document content, selection, tool, per-tool styles,
/// crop state and snapshot-based undo. SwiftUI views observe the few `@Published` values they
/// need; the canvas gets precise change callbacks instead, so a pen stroke doesn't re-render
/// SwiftUI on every mouse event.
@MainActor
final class EditorModel: ObservableObject {
    let capture: Capture
    let undoManager = UndoManager()

    private(set) var content: EditorContent
    private var savedContent: EditorContent

    @Published var tool: EditorTool {
        didSet { toolDidChange(from: oldValue) }
    }
    @Published private(set) var selectedID: UUID?
    @Published private(set) var styleSubject: StyleSubject?
    @Published private(set) var backdrop: BackdropSettings
    @Published private(set) var isCropping = false
    @Published private(set) var cropDraft: CGRect = .zero
    @Published private(set) var redactionKind: AnnotationKind
    /// The text annotation being typed into, if any (its undo is one step for the whole session).
    @Published private(set) var editingTextID: UUID?
    @Published private(set) var isEdited = false
    /// Pixel size of the exported image (changes with crop and backdrop).
    @Published private(set) var outputPixelSize: CGSize = .zero

    private var observers: [WeakObserver] = []
    private var toolStyles: [EditorTool: AnnotationStyle] = [:]
    private var toolBeforeCrop: EditorTool = .arrow
    private var coalescing: (key: String, time: Date)?
    private var textSession: (snapshot: EditorContent, isNew: Bool)?
    private let defaults: UserDefaults

    init(capture: Capture, defaults: UserDefaults = .standard) {
        self.capture = capture
        self.defaults = defaults
        var initial = EditorContent()
        initial.backdrop = Self.loadBackdrop(defaults)
        content = initial
        savedContent = initial
        backdrop = initial.backdrop
        redactionKind = AnnotationKind(rawValue: defaults.string(forKey: Keys.redactionKind) ?? "") == .blur ? .blur : .pixelate
        let storedTool = EditorTool(rawValue: defaults.string(forKey: Keys.tool) ?? "") ?? .arrow
        tool = storedTool == .crop ? .arrow : storedTool
        for t in EditorTool.allCases { toolStyles[t] = Self.loadStyle(for: t, defaults) }
        undoManager.groupsByEvent = false
        undoManager.levelsOfUndo = 200
        refreshStyleSubject()
        outputPixelSize = AnnotationRenderer.outputPixelSize(of: document)
    }

    // MARK: Derived

    var imageBounds: CGRect { CGRect(origin: .zero, size: capture.pointSize) }
    var selectedAnnotation: Annotation? { content.annotation(selectedID) }

    var document: AnnotationDocument {
        AnnotationDocument(capture: capture, annotations: content.annotations, cropRect: content.cropRect, backdrop: content.backdrop)
    }

    /// The part of the image the canvas shows: the whole image while cropping, else the crop.
    var visibleImageRect: CGRect {
        isCropping ? imageBounds : CropMath.snapped(content.cropRect, imageBounds: imageBounds, scale: capture.scale)
    }

    /// True when `point` lies on the visible image (within `tolerance`), not in the margin around
    /// it or in the backdrop padding.
    func isOnVisibleImage(_ point: CGPoint, tolerance: CGFloat = 0) -> Bool {
        visibleImageRect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }

    /// A crop frame that has been changed but not applied yet. Save, Copy and Share apply it
    /// ("what you see is what you get"), so it counts as an unsaved change too.
    var hasPendingCrop: Bool {
        guard isCropping else { return false }
        let draft = CropMath.snapped(cropDraft, imageBounds: imageBounds, scale: capture.scale)
        return draft != CropMath.snapped(content.cropRect, imageBounds: imageBounds, scale: capture.scale)
    }

    /// Changes since the last save, including a crop frame that hasn't been applied yet.
    var hasUnsavedChanges: Bool { isEdited || hasPendingCrop }

    func style(for tool: EditorTool) -> AnnotationStyle { toolStyles[tool] ?? tool.defaultStyle }

    // MARK: Observers

    func addObserver(_ observer: EditorModelObserver) {
        observers.removeAll { $0.value == nil }
        observers.append(WeakObserver(value: observer))
    }

    private func notify(_ body: (EditorModelObserver) -> Void) {
        for box in observers { if let o = box.value { body(o) } }
    }

    // MARK: Content changes

    /// Replaces the content and tells observers. No undo — use `perform` or `commit` for that.
    private func setContent(_ new: EditorContent) {
        guard new != content else { return }
        let old = content
        content = new
        if backdrop != new.backdrop { backdrop = new.backdrop }
        if old.cropRect != new.cropRect || old.backdrop != new.backdrop {
            outputPixelSize = AnnotationRenderer.outputPixelSize(of: document)
        }
        if let id = selectedID, new.annotation(id) == nil { selectedID = nil; notify { $0.editorSelectionDidChange() } }
        refreshStyleSubject()
        let edited = new != savedContent
        if edited != isEdited { isEdited = edited }
        notify { $0.editorContentDidChange(from: old, to: new) }
    }

    /// One undoable change. Changes sharing a `coalesceKey` within a moment merge into one undo
    /// step (slider drags, colour panel scrubbing, keyboard nudges).
    func perform(_ actionName: String, coalesceKey: String? = nil, _ mutate: (inout EditorContent) -> Void) {
        var new = content
        mutate(&new)
        guard new != content else { return }
        if let id = editingTextID {
            if Self.changes(from: content, to: new, onlyTouch: id) {
                // Restyling the text being typed folds into the session's single undo step.
                setContent(new)
                return
            }
            // Anything else (e.g. the backdrop) is a step of its own: finish the typing first, so
            // undoing the text — or Esc — can't take this change with it.
            endTextEditing(commit: true)
            new = content
            mutate(&new)
            guard new != content else { return }
        }
        if let key = coalesceKey, let c = coalescing, c.key == key, Date().timeIntervalSince(c.time) < 1.2 {
            coalescing = (key, Date())
            setContent(new)
            return
        }
        let old = content
        setContent(new)
        registerUndo(restoring: old, actionName: actionName)
        coalescing = coalesceKey.map { ($0, Date()) }
    }

    /// Live update during a gesture; pair with `commit(from:actionName:)` or `revert(to:)`.
    func updateLive(_ mutate: (inout EditorContent) -> Void) {
        var new = content
        mutate(&new)
        setContent(new)
    }

    /// Registers one undo step for everything since `snapshot` (no-op if nothing changed).
    func commit(from snapshot: EditorContent, actionName: String) {
        coalescing = nil
        guard snapshot != content else { return }
        registerUndo(restoring: snapshot, actionName: actionName)
    }

    func revert(to snapshot: EditorContent) {
        setContent(snapshot)
    }

    /// True when `new` differs from `old` only in the annotation `id` (same crop, backdrop and marks).
    static func changes(from old: EditorContent, to new: EditorContent, onlyTouch id: UUID) -> Bool {
        guard old.cropRect == new.cropRect, old.backdrop == new.backdrop, old.annotations.count == new.annotations.count else { return false }
        return zip(old.annotations, new.annotations).allSatisfy { a, b in a == b || (a.id == id && b.id == id) }
    }

    /// Every change is its own explicit undo group (the manager doesn't group by event), so undo
    /// behaves the same whether or not a run loop turn has passed.
    private func registerUndo(restoring snapshot: EditorContent, actionName: String) {
        let ownGroup = !undoManager.isUndoing && !undoManager.isRedoing
        if ownGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.restore(snapshot, actionName: actionName) }
        }
        undoManager.setActionName(actionName)
        if ownGroup { undoManager.endUndoGrouping() }
    }

    private func restore(_ snapshot: EditorContent, actionName: String) {
        let current = content
        coalescing = nil
        setContent(snapshot)
        registerUndo(restoring: current, actionName: actionName)
    }

    func undo() {
        guard undoManager.canUndo else { return }
        undoManager.undo()
    }

    func redo() {
        guard undoManager.canRedo else { return }
        undoManager.redo()
    }

    /// Call after a successful save so "edited" tracks changes since then.
    func markSaved() {
        savedContent = content
        isEdited = false
    }

    // MARK: Annotations

    /// Adds `annotation` as one undo step and selects it.
    func add(_ annotation: Annotation) {
        perform("Add \(annotation.kind.displayName)") { $0.annotations.append(annotation) }
        select(annotation.id)
    }

    func select(_ id: UUID?) {
        let valid = id.flatMap { content.annotation($0) == nil ? nil : $0 }
        guard valid != selectedID else { return }
        selectedID = valid
        coalescing = nil
        refreshStyleSubject()
        notify { $0.editorSelectionDidChange() }
    }

    func deleteSelection() {
        guard let a = selectedAnnotation else { return }
        perform("Delete \(a.kind.displayName)") { c in c.annotations.removeAll { $0.id == a.id } }
        announceForAccessibility("\(a.kind.displayName) deleted")
    }

    func duplicateSelection() {
        guard let a = selectedAnnotation else { return }
        var copy = a.translated(by: CGVector(dx: 12, dy: 12))
        copy.id = UUID()
        perform("Duplicate \(a.kind.displayName)") { $0.annotations.append(copy) }
        select(copy.id)
    }

    func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        guard let a = selectedAnnotation else { return }
        perform("Move \(a.kind.displayName)", coalesceKey: "nudge-\(a.id)") { c in
            guard let i = c.index(of: a.id) else { return }
            c.annotations[i] = c.annotations[i].translated(by: CGVector(dx: dx, dy: dy))
        }
    }

    // MARK: Style

    /// Changes the style of the selection (undoably) or of the current tool, and remembers it
    /// as that tool's style for next time.
    func updateStyle(_ actionName: String, key: String, _ mutate: (inout AnnotationStyle) -> Void) {
        if let a = selectedAnnotation {
            var style = a.style
            mutate(&style)
            perform(actionName, coalesceKey: "\(key)-\(a.id)") { c in
                if let i = c.index(of: a.id) { c.annotations[i].style = style }
            }
            rememberStyle(style, for: EditorTool.forKind(a.kind))
        } else if let kind = styleSubject?.kind {
            var style = self.style(for: EditorTool.forKind(kind))
            mutate(&style)
            rememberStyle(style, for: EditorTool.forKind(kind))
        }
        refreshStyleSubject()
    }

    func setColor(_ color: RGBAColor) { updateStyle("Change Colour", key: "color") { $0.color = color } }
    func setLineWidth(_ width: Double) { updateStyle("Change Line Width", key: "width") { $0.lineWidth = width } }
    func setFontSize(_ size: Double) { updateStyle(styleSubject?.kind == .step ? "Change Step Size" : "Change Font Size", key: "font") { $0.fontSize = size } }
    func setFilled(_ filled: Bool) {
        let name = styleSubject?.kind == .text ? (filled ? "Add Text Background" : "Remove Text Background") : (filled ? "Fill Shape" : "Remove Fill")
        updateStyle(name, key: "fill-\(filled)") { $0.filled = filled }
    }

    /// Pixelate vs. blur: switches the redaction tool and converts a selected redaction region.
    func setRedactionKind(_ kind: AnnotationKind) {
        guard kind.isRedaction else { return }
        redactionKind = kind
        defaults.set(kind.rawValue, forKey: Keys.redactionKind)
        if let a = selectedAnnotation, a.kind.isRedaction, a.kind != kind {
            perform(kind == .blur ? "Change to Blur" : "Change to Pixelate") { c in
                if let i = c.index(of: a.id) { c.annotations[i].kind = kind }
            }
        }
        refreshStyleSubject()
    }

    private func rememberStyle(_ style: AnnotationStyle, for tool: EditorTool) {
        toolStyles[tool] = style
        if let data = try? JSONEncoder().encode(style) { defaults.set(data, forKey: Keys.style(tool)) }
    }

    private func refreshStyleSubject() {
        let subject: StyleSubject?
        if let a = selectedAnnotation {
            subject = StyleSubject(kind: a.kind, style: a.style, isSelection: true)
        } else if let kind = tool.creationKind(redactionKind: redactionKind) {
            subject = StyleSubject(kind: kind, style: style(for: tool), isSelection: false)
        } else {
            subject = nil
        }
        if subject != styleSubject { styleSubject = subject }
    }

    // MARK: Tools

    private func toolDidChange(from old: EditorTool) {
        guard tool != old else { return }
        if old == .crop, isCropping { applyCrop(switchTool: false) }
        if tool == .crop { beginCrop(previousTool: old) }
        if tool != .crop { defaults.set(tool.rawValue, forKey: Keys.tool) }
        coalescing = nil
        refreshStyleSubject()
        notify { $0.editorToolDidChange() }
    }

    // MARK: Crop

    private func beginCrop(previousTool: EditorTool) {
        toolBeforeCrop = previousTool == .crop ? .select : previousTool
        select(nil)
        cropDraft = visibleImageRect
        isCropping = true
        notify { $0.editorCropDidChange() }
    }

    func setCropDraft(_ rect: CGRect) {
        let clamped = rect.standardized.intersection(imageBounds)
        guard !clamped.isNull, clamped != cropDraft else { return }
        cropDraft = clamped
        notify { $0.editorCropDidChange() }
    }

    func resetCropDraft() { setCropDraft(imageBounds) }

    func applyCrop(switchTool: Bool = true) {
        guard isCropping else { return }
        let snapped = CropMath.snapped(cropDraft, imageBounds: imageBounds, scale: capture.scale)
        let newCrop: CGRect? = snapped == imageBounds ? nil : snapped
        isCropping = false
        perform("Crop") { $0.cropRect = newCrop }
        notify { $0.editorCropDidChange() }
        if switchTool { tool = toolBeforeCrop }
    }

    func cancelCrop() {
        guard isCropping else { return }
        isCropping = false
        notify { $0.editorCropDidChange() }
        tool = toolBeforeCrop
    }

    // MARK: Backdrop

    func updateBackdrop(_ actionName: String = "Change Backdrop", key: String, _ mutate: (inout BackdropSettings) -> Void) {
        var settings = content.backdrop
        mutate(&settings)
        guard settings != content.backdrop else { return }
        perform(actionName, coalesceKey: "backdrop-\(key)") { $0.backdrop = settings }
        Self.saveBackdrop(settings, defaults)
    }

    // MARK: Text sessions

    /// Starts typing into `annotation` (inserting it first when new). The whole session —
    /// typing plus any style changes — becomes a single undo step when it ends.
    func beginTextEditing(_ annotation: Annotation, isNew: Bool) {
        if editingTextID != nil { endTextEditing(commit: true) }
        let snapshot = content
        textSession = (snapshot, isNew)
        if isNew { updateLive { $0.annotations.append(annotation) } }
        editingTextID = annotation.id
        select(annotation.id)
    }

    func updateEditingText(_ text: String) {
        guard let id = editingTextID, let i = content.index(of: id) else { return }
        updateLive { $0.annotations[i].text = text }
    }

    /// Ends the text session. Empty text removes the annotation.
    func endTextEditing(commit: Bool) {
        guard let id = editingTextID, let session = textSession else { return }
        editingTextID = nil
        textSession = nil
        defer { notify { $0.editorTextEditingDidEnd() } }
        if !commit {
            revert(to: session.snapshot)
            if session.isNew { select(nil) }
            return
        }
        let trimmed = content.annotation(id)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            updateLive { c in c.annotations.removeAll { $0.id == id } }
            self.commit(from: session.snapshot, actionName: "Delete Text")
        } else {
            self.commit(from: session.snapshot, actionName: session.isNew ? "Add Text" : "Edit Text")
        }
    }

    // MARK: Persistence of per-tool settings

    enum Keys {
        static let tool = "annotate.tool"
        static let redactionKind = "annotate.redactionKind"
        static let backdrop = "annotate.backdrop"
        static func style(_ tool: EditorTool) -> String { "annotate.style.\(tool.rawValue)" }
    }

    private static func loadStyle(for tool: EditorTool, _ defaults: UserDefaults) -> AnnotationStyle {
        guard let data = defaults.data(forKey: Keys.style(tool)),
              let style = try? JSONDecoder().decode(AnnotationStyle.self, from: data) else { return tool.defaultStyle }
        return style
    }

    /// The last backdrop look is remembered, but the backdrop itself always starts off.
    private static func loadBackdrop(_ defaults: UserDefaults) -> BackdropSettings {
        guard let data = defaults.data(forKey: Keys.backdrop),
              var settings = try? JSONDecoder().decode(BackdropSettings.self, from: data) else { return BackdropSettings() }
        settings.isEnabled = false
        return settings
    }

    private static func saveBackdrop(_ settings: BackdropSettings, _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Keys.backdrop) }
    }
}

private struct WeakObserver {
    weak var value: EditorModelObserver?
}
