import AppKit
import CoreImage
import GustyCore

/// The editor's document view (inside an `NSScrollView` with magnification).
///
/// Layer stack, bottom to top:
/// * the canvas layer itself — backdrop background (rendered by `AnnotationRenderer`) or a checkerboard
/// * `contentHost` — clips to the visible (cropped) part of the image, with the backdrop corner radius
///   * `baseView` — the capture as layer contents, set once
///   * `effectsView` — pixelate/blur regions and spotlight dimming
///   * `highlightView` — highlighter ink, composited with a multiply filter
///   * `markupView` — arrows, shapes, pen, text, steps (and the inline text editor)
///
/// Coordinates of the four image views are image points with a top-left origin, so geometry from
/// the model is used directly. Selection handles and crop chrome live in a separate overlay view
/// above the scroll view (`CanvasOverlayView`) so they stay crisp and constant-size at any zoom.
@MainActor
final class CanvasView: NSView, EditorModelObserver {
    let model: EditorModel
    let contentHost = FlippedView()
    let baseView: BaseImageView
    let effectsView = AnnotationLayerView()
    let highlightView = AnnotationLayerView()
    let markupView = AnnotationLayerView()

    weak var overlay: CanvasOverlayView?
    /// Called after a layout pass with the previous canvas size (the container re-centres / re-fits).
    var onLayoutChange: ((_ previousSize: CGSize) -> Void)?

    private(set) var layout = BackdropLayout(canvasSize: .zero, contentRect: .zero, cornerRadius: 0)
    private(set) var sources = RedactionSources()
    private var pendingSources: Set<AnnotationKind> = []

    // Interaction state (see CanvasInteraction.swift).
    var gesture: CanvasGesture?
    var textEditor: InlineTextEditor?
    var hoverID: UUID?
    var trackingArea: NSTrackingArea?

    init(model: EditorModel) {
        self.model = model
        self.baseView = BaseImageView(image: model.capture.image)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        contentHost.wantsLayer = true
        contentHost.layer?.masksToBounds = true
        addSubview(contentHost)

        effectsView.drawer = { [weak self] ctx, dirty in self?.drawEffects(ctx, dirty: dirty) }
        highlightView.drawer = { [weak self] ctx, dirty in self?.drawHighlights(ctx, dirty: dirty) }
        markupView.drawer = { [weak self] ctx, dirty in self?.drawMarkup(ctx, dirty: dirty) }
        // Multiply the highlighter layer onto everything beneath it, matching the export.
        highlightView.layerUsesCoreImageFilters = true
        highlightView.compositingFilter = CIFilter(name: "CIMultiplyBlendMode")

        for v in [baseView, effectsView, highlightView, markupView] as [NSView] {
            v.frame = model.imageBounds
            contentHost.addSubview(v)
        }
        model.addObserver(self)
        updateLayout()
        updateLayerVisibility()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Canvas")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    // The layer's contents (backdrop image) are managed directly; AppKit never draws into it.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    /// Current zoom of the enclosing scroll view.
    var magnification: CGFloat { max(enclosingScrollView?.magnification ?? 1, 0.01) }

    // MARK: Layout

    func updateLayout() {
        let visible = model.visibleImageRect
        var settings = model.content.backdrop
        settings.isEnabled = settings.isEnabled && !model.isCropping
        let newLayout = BackdropLayout.make(contentSize: visible.size, settings: settings)
        let previousSize = layout.canvasSize
        layout = newLayout

        setFrameSize(newLayout.canvasSize)
        contentHost.frame = newLayout.contentRect
        contentHost.setBoundsOrigin(visible.origin)
        contentHost.layer?.cornerRadius = newLayout.cornerRadius
        contentHost.layer?.cornerCurve = .continuous
        updateBackground(settings: settings)
        overlay?.needsDisplay = true
        onLayoutChange?(previousSize)
    }

    /// Paints the backdrop (fill + shadow) into the canvas layer, or a checkerboard where the
    /// output will be transparent. The backdrop image is rendered at a modest resolution: it's
    /// soft by nature, and this keeps slider scrubbing smooth.
    private func updateBackground(settings: BackdropSettings) {
        guard let layer else { return }
        let checker = Checkerboard.color(for: effectiveAppearance)
        guard settings.isEnabled else {
            layer.contents = nil
            layer.backgroundColor = nil
            contentHost.layer?.backgroundColor = checker
            return
        }
        let transparentFill = settings.fill == .none
        layer.backgroundColor = transparentFill ? checker : nil
        contentHost.layer?.backgroundColor = transparentFill ? checker : nil
        let size = layout.canvasSize
        let area = max(size.width * size.height, 1)
        let k = min(1.5, sqrt(1_200_000 / area))
        guard settings.shadow || !transparentFill,
              let ctx = ImageOps.makeContext(width: Int((size.width * k).rounded(.up)), height: Int((size.height * k).rounded(.up))) else {
            layer.contents = nil
            return
        }
        ctx.translateBy(x: 0, y: CGFloat(ctx.height))
        ctx.scaleBy(x: k, y: -k)
        AnnotationRenderer.drawBackdropBackground(settings, canvas: CGRect(origin: .zero, size: size), content: layout.contentRect,
                                                  cornerRadius: layout.cornerRadius, unitsPerPoint: 1, in: ctx)
        layer.contents = ctx.makeImage()
        layer.contentsGravity = .resize
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayout()
    }

    func magnificationDidChange() {
        // Show individual pixels crisply when zoomed far in.
        let pixelZoom = magnification * (window?.backingScaleFactor ?? 2) / model.capture.scale
        baseView.setPixelated(pixelZoom >= 3)
        overlay?.needsDisplay = true
    }

    private func updateLayerVisibility() {
        let annotations = model.content.annotations
        effectsView.isHidden = !annotations.contains { $0.kind.isRedaction || $0.kind == .spotlight }
        highlightView.isHidden = !annotations.contains { $0.kind == .highlighter }
    }

    // MARK: Drawing

    private func drawEffects(_ ctx: CGContext, dirty: CGRect) {
        let annotations = model.content.annotations
        let redactions = annotations.filter { $0.kind.isRedaction && AnnotationGeometry.bounds(of: $0).intersects(dirty) }
        for kind in Set(redactions.map(\.kind)) { requestSource(kind) }
        AnnotationRenderer.drawRedactions(redactions, in: ctx, imageBounds: model.imageBounds, sources: sources, scale: model.capture.scale)
        AnnotationRenderer.drawSpotlights(annotations, in: ctx, imageBounds: model.imageBounds)
    }

    private func drawHighlights(_ ctx: CGContext, dirty: CGRect) {
        AnnotationRenderer.drawHighlights(model.content.annotations, in: ctx, multiply: false, dirty: dirty)
    }

    private func drawMarkup(_ ctx: CGContext, dirty: CGRect) {
        let annotations = model.content.annotations
        AnnotationRenderer.drawMarkup(annotations, in: ctx, numbers: AnnotationGeometry.stepNumbers(annotations), dirty: dirty,
                                      textOnlyBackground: model.editingTextID)
    }

    /// Computes a full-image pixelated / blurred copy in the background the first time it's needed.
    func requestSource(_ kind: AnnotationKind) {
        guard kind.isRedaction, sources.image(for: kind) == nil, !pendingSources.contains(kind) else { return }
        pendingSources.insert(kind)
        let image = model.capture.image
        let scale = model.capture.scale
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = kind == .pixelate ? RedactionSources.pixelate(image, scale: scale) : RedactionSources.blur(image, scale: scale)
            await self?.sourceDidFinish(kind, image: result)
        }
    }

    private func sourceDidFinish(_ kind: AnnotationKind, image: CGImage?) {
        pendingSources.remove(kind)
        if kind == .pixelate { sources.pixelated = image } else { sources.blurred = image }
        if image == nil { Log.make("annotate").error("Redaction preview could not be generated") }
        effectsView.needsDisplay = true
    }

    // MARK: Model observation

    func editorContentDidChange(from old: EditorContent, to new: EditorContent) {
        if old.cropRect != new.cropRect || old.backdrop != new.backdrop { updateLayout() }
        if old.annotations != new.annotations {
            invalidate(old: old.annotations, new: new.annotations)
            updateLayerVisibility()
            textEditor?.sync(with: new.annotation(model.editingTextID))
            invalidateAccessibilityChildren()
        }
        overlay?.needsDisplay = true
    }

    func editorSelectionDidChange() {
        overlay?.needsDisplay = true
        if let a = model.selectedAnnotation {
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            setAccessibilityValue("\(AnnotationAccessibility.describe(a, in: model.content.annotations)) selected")
        } else {
            setAccessibilityValue(nil)
        }
    }

    func editorToolDidChange() {
        if textEditor != nil, model.tool != .text { finishTextEditing(commit: true) }
        hoverID = nil
        window?.invalidateCursorRects(for: self)
        refreshCursor()
        overlay?.needsDisplay = true
    }

    func editorCropDidChange() {
        if model.isCropping, textEditor != nil { finishTextEditing(commit: true) }
        updateLayout()
    }

    func editorTextEditingDidEnd() {
        // The model ended the typing session itself (e.g. the backdrop changed while typing), so
        // the field has to go too. The session is already over, so this only removes the field.
        if textEditor != nil { finishTextEditing(commit: true) }
    }

    /// Redraws only what changed: old and new bounds of every added, removed or modified mark.
    private func invalidate(old: [Annotation], new: [Annotation]) {
        var previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var dirty: [RenderLayer: CGRect] = [:]
        func mark(_ a: Annotation) {
            dirty[a.kind.renderLayer] = (dirty[a.kind.renderLayer] ?? .null).union(AnnotationGeometry.bounds(of: a))
        }
        for a in new {
            if let o = previous.removeValue(forKey: a.id) {
                if o != a { mark(o); mark(a) }
            } else {
                mark(a)
            }
        }
        previous.values.forEach(mark)
        // Step numbers depend on order: if the set of steps changed, every badge may renumber.
        if old.filter({ $0.kind == .step }).map(\.id) != new.filter({ $0.kind == .step }).map(\.id) {
            new.filter { $0.kind == .step }.forEach(mark)
        }
        if dirty[.spotlight] != nil {
            effectsView.needsDisplay = true
        } else if let r = dirty[.redaction] {
            effectsView.setNeedsDisplay(r)
        }
        if let r = dirty[.highlight] { highlightView.setNeedsDisplay(r) }
        if let r = dirty[.markup] { markupView.setNeedsDisplay(r) }
    }

    // MARK: Hit testing

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let editor = textEditor, let hit, hit === editor || hit.isDescendant(of: editor) { return hit }
        guard let superview else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    /// Converts a window location to image points.
    func imagePoint(for event: NSEvent) -> CGPoint {
        markupView.convert(event.locationInWindow, from: nil)
    }

    /// The image area currently visible in the scroll view (image points).
    var visibleImageArea: CGRect {
        let r = markupView.visibleRect
        return r.isEmpty ? model.visibleImageRect : r.intersection(model.visibleImageRect)
    }
}

// MARK: - Subviews

/// A flipped, layer-backed container.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Shows the capture. Normally the image is the layer's contents: uploaded once and scaled by
/// Core Animation. Images too large for a single GPU texture (long scrolling captures) are drawn
/// instead, so AppKit can tile them.
final class BaseImageView: NSView {
    private let image: CGImage
    private let usesLayerContents: Bool
    static let maxLayerContentsPixels = 8192

    init(image: CGImage) {
        self.image = image
        usesLayerContents = max(image.width, image.height) <= Self.maxLayerContentsPixels
        super.init(frame: .zero)
        wantsLayer = true
        if usesLayerContents {
            layerContentsRedrawPolicy = .never
            layer?.contents = image
            layer?.contentsGravity = .resize
            layer?.minificationFilter = .trilinear
            layer?.magnificationFilter = .linear
        } else {
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { usesLayerContents }
    override func updateLayer() { layer?.contents = image }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !usesLayerContents, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        AnnotationRenderer.drawImage(image, in: bounds, ctx: ctx)
    }

    /// Crisp pixels when zoomed far in (layer-contents mode only).
    func setPixelated(_ pixelated: Bool) {
        guard usesLayerContents else { return }
        layer?.magnificationFilter = pixelated ? .nearest : .linear
    }
}

/// A transparent, layer-backed view whose drawing is supplied by the canvas.
final class AnnotationLayerView: NSView {
    var drawer: ((CGContext, CGRect) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawer?(ctx, dirtyRect)
    }

    /// Only subviews (the inline text editor) take clicks; the canvas handles everything else.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// The classic transparency checkerboard, tuned for light and dark appearances.
enum Checkerboard {
    static func color(for appearance: NSAppearance) -> CGColor {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let a: CGFloat = dark ? 0.22 : 0.98
        let b: CGFloat = dark ? 0.30 : 0.86
        let tile: CGFloat = 8
        let image = NSImage(size: NSSize(width: tile * 2, height: tile * 2), flipped: false) { _ in
            NSColor(white: a, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: tile * 2, height: tile * 2).fill()
            NSColor(white: b, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: tile, height: tile).fill()
            NSRect(x: tile, y: tile, width: tile, height: tile).fill()
            return true
        }
        return NSColor(patternImage: image).cgColor
    }
}
