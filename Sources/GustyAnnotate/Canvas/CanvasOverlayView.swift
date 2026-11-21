import AppKit

/// Editing chrome drawn above the scroll view: hover outlines, selection handles and the crop
/// frame. Being outside the zoomed document keeps handles crisp and the same size at any zoom.
/// It never takes clicks — the canvas underneath handles them.
@MainActor
final class CanvasOverlayView: NSView {
    weak var canvas: CanvasView?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Only draw over the visible part of the scroll view.
        if let scroll = canvas.enclosingScrollView {
            let clip = convert(scroll.contentView.frame, from: scroll)
            ctx.clip(to: clip)
        }
        if canvas.model.isCropping {
            drawCrop(canvas, ctx)
        } else {
            drawSelection(canvas, ctx)
        }
    }

    private func rect(_ r: CGRect, from canvas: CanvasView) -> CGRect {
        convert(r, from: canvas.markupView)
    }

    private func point(_ p: CGPoint, from canvas: CanvasView) -> CGPoint {
        convert(p, from: canvas.markupView)
    }

    private var accent: NSColor { .controlAccentColor }

    private func drawSelection(_ canvas: CanvasView, _ ctx: CGContext) {
        let model = canvas.model
        if let hover = canvas.hoverID, hover != model.selectedID, let a = model.content.annotation(hover), canvas.gesture == nil {
            let r = rect(AnnotationGeometry.frame(of: a), from: canvas).insetBy(dx: -3, dy: -3)
            ctx.setStrokeColor(accent.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.strokePath()
        }
        guard let a = model.selectedAnnotation else { return }
        let isEditingText = model.editingTextID == a.id
        let frame = rect(AnnotationGeometry.frame(of: a), from: canvas)
        if a.kind.geometry != .segment {
            let outline = frame.insetBy(dx: a.kind.geometry == .region ? 0 : -4, dy: a.kind.geometry == .region ? 0 : -4)
            ctx.saveGState()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1)
            if isEditingText { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
            ctx.addPath(CGPath(roundedRect: outline, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.strokePath()
            ctx.restoreGState()
        }
        guard canvas.gesture == nil || isResizing(canvas) else { return }
        for handle in AnnotationGeometry.handles(for: a) {
            drawHandle(at: point(handle.point, from: canvas), ctx: ctx)
        }
    }

    private func isResizing(_ canvas: CanvasView) -> Bool {
        if case .reshape = canvas.gesture { return true }
        return false
    }

    private func drawHandle(at p: CGPoint, ctx: CGContext) {
        let r = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: r)
        ctx.restoreGState()
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
    }

    private func drawCrop(_ canvas: CanvasView, _ ctx: CGContext) {
        let model = canvas.model
        let image = rect(model.imageBounds, from: canvas)
        let crop = rect(model.cropDraft, from: canvas)
        let dimAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.7 : 0.5

        // Dim what will be cut away.
        ctx.saveGState()
        ctx.addRect(image)
        ctx.addRect(crop)
        ctx.setFillColor(NSColor.black.withAlphaComponent(dimAlpha).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // Rule-of-thirds guides.
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1...2 {
            let x = crop.minX + crop.width * CGFloat(i) / 3
            let y = crop.minY + crop.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: crop.minY)); ctx.addLine(to: CGPoint(x: x, y: crop.maxY))
            ctx.move(to: CGPoint(x: crop.minX, y: y)); ctx.addLine(to: CGPoint(x: crop.maxX, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Frame and corner brackets.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 2, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(crop.insetBy(dx: 0.5, dy: 0.5))
        ctx.setLineWidth(4)
        ctx.setLineCap(.round)
        let arm = min(18, crop.width / 3, crop.height / 3)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: crop.minX, y: crop.minY), 1, 1), (CGPoint(x: crop.maxX, y: crop.minY), -1, 1),
            (CGPoint(x: crop.maxX, y: crop.maxY), -1, -1), (CGPoint(x: crop.minX, y: crop.maxY), 1, -1),
        ]
        for (c, sx, sy) in corners {
            ctx.move(to: CGPoint(x: c.x + arm * sx, y: c.y))
            ctx.addLine(to: c)
            ctx.addLine(to: CGPoint(x: c.x, y: c.y + arm * sy))
        }
        let mids = [CGPoint(x: crop.midX, y: crop.minY), CGPoint(x: crop.midX, y: crop.maxY)]
        for m in mids where crop.width > arm * 3 {
            ctx.move(to: CGPoint(x: m.x - arm / 2, y: m.y)); ctx.addLine(to: CGPoint(x: m.x + arm / 2, y: m.y))
        }
        let sides = [CGPoint(x: crop.minX, y: crop.midY), CGPoint(x: crop.maxX, y: crop.midY)]
        for s in sides where crop.height > arm * 3 {
            ctx.move(to: CGPoint(x: s.x, y: s.y - arm / 2)); ctx.addLine(to: CGPoint(x: s.x, y: s.y + arm / 2))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}
