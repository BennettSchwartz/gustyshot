import AppKit
import GustyCore
import SwiftUI

/// The borderless panel that holds one pinned image. It *is* included in captures (pins are real
/// content the user may want to screenshot) and can become key for Esc / ⌘C / ⌘W.
final class PinPanel: FloatingPanel {
    weak var controller: PinController?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, canBecomeKey: true, excludeFromCapture: false)
        hasShadow = true
        animationBehavior = .none
        title = "Pinned Screenshot"
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    // Borderless windows have no close button, so route the standard close commands ourselves.
    override func performClose(_ sender: Any?) { controller?.close() }
    override func cancelOperation(_ sender: Any?) { controller?.close() }
}

/// Draws the pinned image with rounded corners and a hairline border, and handles moving,
/// zooming, keyboard commands, the context menu and accessibility.
final class PinContentView: NSView {
    weak var controller: PinController?

    private let image: CGImage
    private let imageView: PinImageView
    private let model: PinModel
    private let controlsHost: FirstMouseHostingView<PinControlsView>
    private let badgeHost: PassthroughHostingView<PinZoomBadge>
    private var trackingArea: NSTrackingArea?
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    private static let controlInset: CGFloat = 6

    init(image: CGImage, model: PinModel, perform: @escaping (PinAction) -> Void) {
        self.image = image
        self.model = model
        imageView = PinImageView(image: image)
        controlsHost = FirstMouseHostingView(rootView: PinControlsView(model: model, perform: perform))
        badgeHost = PassthroughHostingView(rootView: PinZoomBadge(model: model))
        super.init(frame: .zero)

        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay

        controlsHost.sizingOptions = [.intrinsicContentSize]
        badgeHost.sizingOptions = [.intrinsicContentSize]
        controlsHost.setAccessibilityElement(false)
        badgeHost.setAccessibilityElement(false)
        addSubview(imageView)
        addSubview(controlsHost)
        addSubview(badgeHost)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Layers

    override func updateLayer() {
        guard let layer else { return }
        layer.masksToBounds = true
        layer.cornerRadius = PinGeometry.cornerRadius
        layer.cornerCurve = .continuous
        // The border is composited above the sublayers (the image). updateLayer runs with the
        // view's appearance current, so the dynamic colour resolves for Light, Dark and
        // Increase Contrast.
        layer.borderColor = NSColor.separatorColor.cgColor
        layer.borderWidth = 1 / max(window?.backingScaleFactor ?? 2, 1)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds
        // Show crisp pixels once each image pixel covers two or more screen pixels.
        let backing = window?.backingScaleFactor ?? 2
        imageView.showsPixels = bounds.width * backing / CGFloat(max(image.width, 1)) >= 2

        let inset = Self.controlInset
        let controls = controlsHost.fittingSize
        controlsHost.frame = CGRect(x: inset, y: inset, width: controls.width, height: controls.height)
        let badge = badgeHost.fittingSize
        badgeHost.frame = CGRect(
            x: bounds.maxX - badge.width - inset,
            y: bounds.maxY - badge.height - inset,
            width: badge.width,
            height: badge.height
        )

        let controlsFit = bounds.width >= controls.width + 2 * inset && bounds.height >= controls.height + 2 * inset
        let badgeFits = bounds.width >= badge.width + 2 * inset
            && bounds.height >= badge.height + (controlsFit ? controls.height + 3 * inset : 2 * inset)
        if model.controlsFit != controlsFit { model.controlsFit = controlsFit }
        if model.badgeFits != badgeFits { model.badgeFits = badgeFits }
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { controller?.setHovered(true) }
    override func mouseExited(with event: NSEvent) { controller?.setHovered(false) }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.control), let menu = controller?.makeMenu() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        if event.clickCount == 2 {
            dragStart = nil
            controller?.toggleActualSize(anchor: NSEvent.mouseLocation)
            return
        }
        guard let window else { return }
        dragStart = (NSEvent.mouseLocation, window.frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window, controller?.isLocked == false else { return }
        let point = NSEvent.mouseLocation
        window.setFrameOrigin(CGPoint(x: start.origin.x + point.x - start.mouse.x, y: start.origin.y + point.y - start.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    override func scrollWheel(with event: NSEvent) {
        // Ignore inertial scrolling so a flick doesn't keep zooming after the fingers lift.
        guard event.momentumPhase.isEmpty else { return }
        let factor = PinGeometry.scrollZoomFactor(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
        guard factor != 1 else { return }
        controller?.zoom(by: factor, anchor: NSEvent.mouseLocation)
    }

    override func magnify(with event: NSEvent) {
        controller?.zoom(by: 1 + event.magnification, anchor: NSEvent.mouseLocation)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.makeMenu()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // Esc
            controller?.close()
            return
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        if flags.isEmpty, let delta = PinGeometry.nudge(for: event.keyCode, shift: event.modifierFlags.contains(.shift)) {
            controller?.nudge(by: delta)
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, let controller else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case ([.command], "w"):
            controller.close()
            return true
        case ([.command], "c"):
            controller.copyImage()
            return true
        case ([.command, .shift], "s"):
            controller.saveAs()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    /// Edit › Copy from the app's main menu reaches us through the responder chain.
    @objc func copy(_ sender: Any?) {
        controller?.copyImage()
    }

    override func cancelOperation(_ sender: Any?) {
        controller?.close()
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { controller?.accessibilityLabel }
    override func accessibilityValue() -> Any? {
        guard let controller else { return nil }
        var parts = ["Zoom \(PinGeometry.percentString(controller.zoom))"]
        if controller.isLocked { parts.append("position locked") }
        return parts.joined(separator: ", ")
    }
    override func accessibilityChildren() -> [Any]? { [] }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let controller else { return nil }
        let locked = controller.isLocked
        var actions = PinAction.allCases.map { action in
            NSAccessibilityCustomAction(name: action.title(locked: locked)) { [weak controller] in
                controller?.perform(action)
                return true
            }
        }
        actions.append(NSAccessibilityCustomAction(name: "Save As…") { [weak controller] in
            controller?.saveAs()
            return true
        })
        actions.append(NSAccessibilityCustomAction(name: "Zoom In") { [weak controller] in
            controller?.zoomStep(in: true)
            return true
        })
        actions.append(NSAccessibilityCustomAction(name: "Zoom Out") { [weak controller] in
            controller?.zoomStep(in: false)
            return true
        })
        return actions
    }
}

/// The image itself, drawn by Core Animation (scaled on the GPU, never re-encoded).
private final class PinImageView: NSView {
    private let image: CGImage
    var showsPixels = false {
        didSet { if showsPixels != oldValue { needsDisplay = true } }
    }

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        guard let layer else { return }
        layer.contents = image
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        layer.magnificationFilter = showsPixels ? .nearest : .linear
    }
}
