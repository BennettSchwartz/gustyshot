import AppKit
import SwiftUI
import GustyCore

/// Keeps the document centred when it's smaller than the visible area.
final class CenteringClipView: NSClipView {
    /// Clicks on the empty area around the image go to the canvas (deselect / commit text).
    weak var canvas: CanvasView?

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        let insets = contentInsets
        let availableWidth = rect.width - insets.left - insets.right
        let availableHeight = rect.height - insets.top - insets.bottom
        if availableWidth > doc.frame.width {
            rect.origin.x = doc.frame.midX - availableWidth / 2 - insets.left
        }
        if availableHeight > doc.frame.height {
            rect.origin.y = doc.frame.midY - availableHeight / 2 - insets.top
        }
        return rect
    }

    override func mouseDown(with event: NSEvent) {
        if let canvas { canvas.mouseDown(with: event) } else { super.mouseDown(with: event) }
    }

    // A drag that starts in the margin keeps going to the canvas until the button is released.
    override func mouseDragged(with event: NSEvent) {
        if let canvas { canvas.mouseDragged(with: event) } else { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if let canvas { canvas.mouseUp(with: event) } else { super.mouseUp(with: event) }
    }
}

/// The editor's main area: zoomable scroll view, editing overlay and the floating style bar.
@MainActor
final class CanvasContainerView: NSView {
    let canvas: CanvasView
    let scrollView = NSScrollView()
    let overlay = CanvasOverlayView()
    private let styleBarHost: NSHostingView<StyleBar>
    private let model: EditorModel
    /// Space kept free under the image for the floating style bar.
    private let bottomReserve: CGFloat = 72
    private var hasFitInitially = false

    nonisolated static let minMagnification: CGFloat = 0.05
    nonisolated static let maxMagnification: CGFloat = 16

    init(model: EditorModel) {
        self.model = model
        canvas = CanvasView(model: model)
        styleBarHost = NSHostingView(rootView: StyleBar(model: model))
        super.init(frame: .zero)

        let clip = CenteringClipView()
        clip.canvas = canvas
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.documentView = canvas
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = Self.minMagnification
        scrollView.maxMagnification = Self.maxMagnification
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .underPageBackgroundColor
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        overlay.canvas = canvas
        canvas.overlay = overlay
        overlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlay)

        styleBarHost.sizingOptions = [.intrinsicContentSize]
        styleBarHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(styleBarHost)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlay.topAnchor.constraint(equalTo: topAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            styleBarHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            styleBarHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            styleBarHost.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            styleBarHost.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])

        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(magnificationChanged), name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
        canvas.onLayoutChange = { [weak self] previous in self?.documentSizeChanged(from: previous) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let insets = NSEdgeInsets(top: safeAreaInsets.top, left: 0, bottom: bottomReserve, right: 0)
        if scrollView.contentInsets.top != insets.top || scrollView.contentInsets.bottom != insets.bottom {
            scrollView.contentInsets = insets
            scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: -bottomReserve, right: 0)
        }
        if !hasFitInitially, bounds.width > 0, bounds.height > 0 {
            hasFitInitially = true
            zoomToFit(maximum: 1, animated: false)
        }
        overlay.needsDisplay = true
    }

    @objc private func clipBoundsChanged() {
        overlay.needsDisplay = true
    }

    @objc private func magnificationChanged() {
        canvas.magnificationDidChange()
    }

    /// After a crop or backdrop change: if the whole canvas was in view before, keep it in view
    /// (never zooming past 100% unless the user had already zoomed in); then re-centre.
    private func documentSizeChanged(from previous: CGSize) {
        let current = canvas.frame.size
        if hasFitInitially, previous != current, previous.width > 0, previous.height > 0 {
            let m = scrollView.magnification
            let insets = scrollView.contentInsets
            let available = CGSize(width: scrollView.bounds.width - insets.left - insets.right,
                                   height: scrollView.bounds.height - insets.top - insets.bottom)
            let wasFitting = previous.width * m <= available.width + 1 && previous.height * m <= available.height + 1
            if wasFitting {
                let target = min(max(fitMagnification(), Self.minMagnification), max(m, 1))
                if abs(target - m) > 0.001 {
                    scrollView.magnification = target
                    canvas.magnificationDidChange()
                }
            }
        }
        let clip = scrollView.contentView
        clip.setBoundsOrigin(clip.constrainBoundsRect(clip.bounds).origin)
        scrollView.reflectScrolledClipView(clip)
        overlay.needsDisplay = true
    }

    // MARK: Zoom

    /// The magnification that fits the whole canvas in the visible area (with a margin).
    func fitMagnification() -> CGFloat {
        let size = canvas.frame.size
        guard size.width > 0, size.height > 0 else { return 1 }
        let insets = scrollView.contentInsets
        let available = CGSize(width: scrollView.bounds.width - insets.left - insets.right - 48,
                               height: scrollView.bounds.height - insets.top - insets.bottom - 32)
        guard available.width > 0, available.height > 0 else { return 1 }
        return min(available.width / size.width, available.height / size.height)
    }

    func zoomToFit(maximum: CGFloat = CanvasContainerView.maxMagnification, animated: Bool = true) {
        let m = min(max(fitMagnification(), Self.minMagnification), maximum)
        setMagnification(m, animated: animated)
    }

    func zoomToActualSize() { setMagnification(1, animated: true) }

    func zoom(by factor: CGFloat) {
        let target = min(max(scrollView.magnification * factor, Self.minMagnification), Self.maxMagnification)
        setMagnification(target, animated: true)
    }

    private func setMagnification(_ value: CGFloat, animated: Bool) {
        let clip = scrollView.contentView
        let center = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        let point = canvas.convert(center, from: clip)
        if animated, !Motion.reduced {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.duration(0.2)
                ctx.allowsImplicitAnimation = true
                scrollView.animator().setMagnification(value, centeredAt: point)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.canvas.magnificationDidChange() }
            }
        } else {
            scrollView.setMagnification(value, centeredAt: point)
            canvas.magnificationDidChange()
        }
        announceForAccessibility("Zoom \(Int((value * 100).rounded())) percent")
    }
}
