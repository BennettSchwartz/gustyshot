import AppKit
import GustyCore
import QuartzCore

/// A click-through dashed outline drawn just *outside* the capture region, so the user can see
/// what's being captured while scrolling the content underneath. Excluded from captures.
@MainActor
final class RegionOutlineWindow {
    /// How far the outline window extends beyond the region on each side, in points.
    static let outset: CGFloat = 4

    let window: FloatingPanel
    private let outlineView: RegionOutlineView

    init(around region: CGRect) {
        let frame = region.insetBy(dx: -Self.outset, dy: -Self.outset)
        window = FloatingPanel(contentRect: frame)   // excluded from capture by default
        window.ignoresMouseEvents = true             // scrolling passes straight through
        window.level = .floating
        outlineView = RegionOutlineView(frame: NSRect(origin: .zero, size: frame.size))
        outlineView.autoresizingMask = [.width, .height]
        window.contentView = outlineView
        window.setAccessibilityElement(false)
    }

    func show() {
        window.alphaValue = 0
        window.orderFrontRegardless()
        outlineView.setMarching(!Motion.reduced)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.duration(0.18)
            window.animator().alphaValue = 1
        }
    }
}

/// White dashes over a dark halo: legible on light and dark content alike.
final class RegionOutlineView: NSView {
    private let halo = CAShapeLayer()
    private let dashes = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        halo.fillColor = nil
        halo.strokeColor = NSColor.black.withAlphaComponent(highContrast ? 0.85 : 0.5).cgColor
        halo.lineWidth = highContrast ? 4 : 3
        dashes.fillColor = nil
        dashes.strokeColor = NSColor.white.cgColor
        dashes.lineWidth = highContrast ? 2 : 1.5
        dashes.lineDashPattern = [6, 4]
        layer?.addSublayer(halo)
        layer?.addSublayer(dashes)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // Centre the stroke in the outset band so it never covers captured pixels.
        let inset = RegionOutlineWindow.outset / 2
        let path = CGPath(rect: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [halo, dashes] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }

    /// "Marching ants" — skipped when Reduce Motion is on.
    func setMarching(_ on: Bool) {
        dashes.removeAnimation(forKey: "march")
        guard on else { return }
        let march = CABasicAnimation(keyPath: "lineDashPhase")
        march.fromValue = 0
        march.toValue = -10
        march.duration = 0.7
        march.repeatCount = .infinity
        dashes.add(march, forKey: "march")
    }
}
