import AppKit
import GustyCore

/// The magnifier that follows the pointer over the frozen screen: ~8× nearest-neighbour zoom of the
/// real captured pixels with a pixel grid, a box around the centre pixel and the pointer's coordinates,
/// framed by a Liquid Glass rim. The zoomed pixels sit *above* the glass (never frosted or tinted).
final class LoupeView: NSView {
    private static let padding: CGFloat = 6
    private static let labelHeight: CGFloat = 22
    private static let zoomSide = CGFloat(LoupeMath.cells) * LoupeMath.cellSize
    private static let outerRadius: CGFloat = 22
    static let size = CGSize(width: zoomSide + padding * 2, height: zoomSide + padding * 2 + labelHeight)

    private let glass = NSGlassEffectView()
    private let glassContent = NSView()
    private let zoom = NSView()
    private let pixels = CALayer()
    private let grid = CAShapeLayer()
    private let centerOuter = CAShapeLayer()
    private let centerInner = CAShapeLayer()
    private let coordinates = NSTextField(labelWithString: "")

    private var lastCenter: LoupeMath.PixelPoint?
    private var lastLabel = ""

    init() {
        super.init(frame: CGRect(origin: .zero, size: LoupeView.size))
        let pad = LoupeView.padding

        glass.style = .regular
        glass.cornerRadius = LoupeView.outerRadius
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        glassContent.frame = bounds
        glassContent.autoresizingMask = [.width, .height]
        glass.contentView = glassContent
        addSubview(glass)

        coordinates.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        coordinates.textColor = .secondaryLabelColor
        coordinates.alignment = .center
        coordinates.isSelectable = false
        coordinates.frame = CGRect(x: pad, y: ((pad + LoupeView.labelHeight - 15) / 2).rounded(),
                                   width: bounds.width - pad * 2, height: 15)
        glassContent.addSubview(coordinates)

        // Zoomed pixels: a sibling above the glass, with concentric corners.
        let side = LoupeView.zoomSide
        let root = CALayer()
        root.actions = OverlayView.noActions
        root.backgroundColor = NSColor.black.cgColor
        root.cornerRadius = LoupeView.outerRadius - pad
        root.cornerCurve = .continuous
        root.masksToBounds = true
        zoom.frame = CGRect(x: pad, y: pad + LoupeView.labelHeight, width: side, height: side)
        zoom.layer = root
        zoom.wantsLayer = true
        addSubview(zoom)

        pixels.actions = OverlayView.noActions
        pixels.magnificationFilter = .nearest
        pixels.minificationFilter = .nearest
        pixels.contentsGravity = .resize
        root.addSublayer(pixels)

        let gridPath = CGMutablePath()
        for offset in LoupeMath.gridLineOffsets() {
            gridPath.move(to: CGPoint(x: offset, y: 0)); gridPath.addLine(to: CGPoint(x: offset, y: side))
            gridPath.move(to: CGPoint(x: 0, y: offset)); gridPath.addLine(to: CGPoint(x: side, y: offset))
        }
        grid.actions = OverlayView.noActions
        grid.frame = CGRect(x: 0, y: 0, width: side, height: side)
        grid.path = gridPath
        grid.strokeColor = NSColor.black.withAlphaComponent(0.16).cgColor
        grid.lineWidth = 0.5
        root.addSublayer(grid)

        let cell = LoupeMath.centerCellFrame()
        for (layer, inset, color) in [(centerOuter, -1.0, NSColor.black.withAlphaComponent(0.75)),
                                      (centerInner, 0.0, NSColor.white)] {
            layer.actions = OverlayView.noActions
            layer.frame = grid.frame
            layer.path = CGPath(rect: cell.insetBy(dx: CGFloat(inset) + 0.5, dy: CGFloat(inset) + 0.5), transform: nil)
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = 1
            root.addSublayer(layer)
        }

        setAccessibilityElement(false)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Purely visual: clicks fall through to the overlay underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Layers in a layer-hosting view don't get the display's scale automatically; without this the
    /// grid and centre box would be blurry on Retina displays.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLayerScale()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLayerScale()
    }

    private func updateLayerScale() {
        let scale = window?.backingScaleFactor ?? 2
        for layer in [grid, centerOuter, centerInner] where layer.contentsScale != scale {
            layer.contentsScale = scale
        }
    }

    /// Shows the pixels around the pointer.
    /// - Parameter displayLocal: pointer position in display-local points (top-left origin).
    func update(image: CGImage, scale: CGFloat, displayLocal: CGPoint) {
        let center = LoupeMath.centerPixel(displayLocal: displayLocal, scale: scale,
                                           imageWidth: image.width, imageHeight: image.height)
        let label = LoupeMath.coordinateLabel(displayLocal: displayLocal)
        if label != lastLabel {
            lastLabel = label
            coordinates.stringValue = label
        }
        guard center != lastCenter else { return }
        lastCenter = center

        let sample = LoupeMath.sampleRect(center: center)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let visible = LoupeMath.visiblePortion(of: sample, imageWidth: image.width, imageHeight: image.height),
           let crop = image.cropping(to: visible.crop) {
            pixels.contents = crop
            pixels.frame = LoupeMath.frame(for: visible)
            pixels.isHidden = false
        } else {
            pixels.isHidden = true
        }
        CATransaction.commit()
    }
}
