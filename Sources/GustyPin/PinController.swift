import AppKit
import GustyCore
import UniformTypeIdentifiers

/// Owns one pinned image: its panel, zoom, opacity, lock state and actions.
@MainActor
final class PinController: NSObject {
    let capture: Capture
    let model = PinModel()
    let accessibilityLabel: String
    private let panel: PinPanel
    private var contentView: PinContentView?

    private(set) var zoom: CGFloat
    private var opacity: CGFloat = 1
    private var zoomFeedbackTask: Task<Void, Never>?
    private(set) var isClosed = false

    /// Called once after the pin closes so `Pins` can forget it.
    var onClose: ((PinController) -> Void)?

    var isLocked: Bool { model.isLocked }

    init(capture: Capture) {
        self.capture = capture
        accessibilityLabel = PinGeometry.accessibilityLabel(pixelSize: capture.pixelSize)

        let sourceScreen = capture.sourceRect.flatMap { ScreenGeometry.screen(for: $0) }
        let screen = sourceScreen ?? NSScreen.underMouse
        let fit = PinGeometry.fitZoom(pointSize: capture.pointSize, screen: screen.visibleFrame.size)
        zoom = PinGeometry.clampZoom(fit, pointSize: capture.pointSize, fit: fit)
        let frame = PinGeometry.initialFrame(
            size: PinGeometry.size(for: capture.pointSize, zoom: zoom),
            sourceRect: capture.sourceRect,
            sourceIsOnScreen: sourceScreen != nil,
            fallbackVisibleFrame: screen.visibleFrame
        )
        panel = PinPanel(contentRect: frame)
        super.init()

        model.zoom = zoom
        let content = PinContentView(image: capture.image, model: model) { [weak self] action in
            self?.perform(action)
        }
        content.controller = self
        content.frame = CGRect(origin: .zero, size: frame.size)
        content.autoresizingMask = [.width, .height]
        panel.controller = self
        panel.contentView = content
        panel.initialFirstResponder = content
        panel.setAccessibilityLabel(accessibilityLabel)
        contentView = content
    }

    // MARK: Lifecycle

    func show() {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeFirstResponder(contentView)
        // The shadow follows the rounded content's alpha; recompute it once that has drawn.
        DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0.12 : 0.2
            panel.animator().alphaValue = opacity
        }
        announceForAccessibility("Pinned to screen")
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        zoomFeedbackTask?.cancel()
        let panel = self.panel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.reduced ? 0.1 : 0.16
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.close()
            }
        })
        onClose?(self)
        onClose = nil
    }

    // MARK: Actions

    func perform(_ action: PinAction) {
        switch action {
        case .close: close()
        case .copy: copyImage()
        case .annotate: annotate()
        case .toggleLock: toggleLock()
        }
    }

    func copyImage() {
        let capture = self.capture
        Task {
            if await CaptureExporter.copyToClipboard(capture) {
                Toast.show("Copied", symbol: "doc.on.doc")
            } else {
                Toast.showError(GustyError.encodingFailed)
            }
        }
    }

    func annotate() {
        AppRouter.shared.openEditor(capture, nil)
    }

    func toggleLock() {
        model.isLocked.toggle()
        announceForAccessibility(model.isLocked ? "Position locked" : "Position unlocked")
    }

    func setOpacity(_ value: CGFloat) {
        opacity = min(max(value, 0.1), 1)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.15)
            panel.animator().alphaValue = opacity
        }
    }

    func nudge(by delta: CGVector) {
        guard !isLocked else { return NSSound.beep() }
        let origin = panel.frame.origin
        panel.setFrameOrigin(CGPoint(x: origin.x + delta.dx, y: origin.y + delta.dy))
    }

    func setHovered(_ hovered: Bool) {
        model.isHovered = hovered
    }

    /// Presents a Save panel and writes the image in the chosen format (off the main thread).
    func saveAs() {
        let savePanel = NSSavePanel()
        let preferred = Prefs.imageFormat
        savePanel.title = "Save Pinned Image"
        savePanel.allowedContentTypes = [preferred.utType] + ImageFormat.allCases.filter { $0 != preferred }.map(\.utType)
        savePanel.nameFieldStringValue = FileNamer.baseName(
            template: Prefs.fileNameTemplate, date: capture.date, kind: capture.kind, appName: capture.appName
        ) + "." + preferred.fileExtension
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.directoryURL = SaveLocation.currentFolder()
        NSApp.activate()
        let capture = self.capture
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            let format = PinGeometry.imageFormat(forExtension: url.pathExtension)
            let quality = Prefs.jpegQuality
            Task { @MainActor in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try ImageEncoder.write(capture.image, to: url, format: format, quality: quality, scale: capture.scale)
                    }.value
                    Toast.show("Saved \u{201C}\(url.deletingPathExtension().lastPathComponent)\u{201D}", symbol: "checkmark.circle.fill")
                } catch {
                    Toast.showError(error)
                }
            }
        }
    }

    // MARK: Zoom

    /// The zoom at which the image fits 80% of the pin's current screen (≤ 100%).
    private var fitZoom: CGFloat {
        let screen = panel.screen ?? NSScreen.underMouse
        return PinGeometry.fitZoom(pointSize: capture.pointSize, screen: screen.visibleFrame.size)
    }

    func zoom(by factor: CGFloat, anchor: CGPoint) {
        let target = PinGeometry.snapped(zoom * factor, from: zoom)
        setZoom(target, anchor: anchor, animated: false)
    }

    /// 10% steps, for keyboard and VoiceOver users.
    func zoomStep(in zoomIn: Bool) {
        setZoom(zoom * (zoomIn ? 1.1 : 1 / 1.1), anchor: nil, animated: false)
    }

    /// Double-click: toggles between actual size (100%) and fit.
    func toggleActualSize(anchor: CGPoint) {
        setZoom(PinGeometry.doubleClickZoom(current: zoom, fit: fitZoom), anchor: anchor, animated: true)
    }

    /// Sets the zoom, keeping `anchor` (screen point; defaults to the centre) fixed.
    func setZoom(_ requested: CGFloat, anchor: CGPoint?, animated: Bool) {
        let newZoom = PinGeometry.clampZoom(requested, pointSize: capture.pointSize, fit: fitZoom)
        let frame = panel.frame
        let size = PinGeometry.size(for: capture.pointSize, zoom: newZoom)
        let point = anchor ?? CGPoint(x: frame.midX, y: frame.midY)
        let newFrame = PinGeometry.zoomedFrame(frame, newSize: size, anchor: point)
        zoom = newZoom
        model.zoom = newZoom
        if newFrame != frame {
            panel.setFrame(newFrame, display: true, animate: animated && !Motion.reduced)
            panel.invalidateShadow()
        }
        flashZoomFeedback()
    }

    private func flashZoomFeedback() {
        model.isZoomFeedbackVisible = true
        zoomFeedbackTask?.cancel()
        zoomFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.model.isZoomFeedbackVisible = false
        }
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Copy", symbol: "doc.on.doc", keyEquivalent: "c") { [weak self] in self?.copyImage() })
        menu.addItem(ClosureMenuItem("Save As…", symbol: "square.and.arrow.down", keyEquivalent: "S") { [weak self] in self?.saveAs() })
        menu.addItem(ClosureMenuItem("Annotate", symbol: "pencil.tip.crop.circle") { [weak self] in self?.annotate() })
        menu.addItem(.separator())

        let opacityMenu = NSMenu()
        for percent in [100, 75, 50, 25] {
            let value = CGFloat(percent) / 100
            let item = ClosureMenuItem("\(percent)%") { [weak self] in self?.setOpacity(value) }
            item.state = abs(opacity - value) < 0.01 ? .on : .off
            opacityMenu.addItem(item)
        }
        let opacityItem = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        opacityItem.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        let zoomMenu = NSMenu()
        for percent in [50, 100, 200] {
            let value = CGFloat(percent) / 100
            let item = ClosureMenuItem("\(percent)%") { [weak self] in self?.setZoom(value, anchor: nil, animated: true) }
            item.state = abs(zoom - value) < 0.005 ? .on : .off
            zoomMenu.addItem(item)
        }
        let zoomItem = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
        zoomItem.image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: nil)
        zoomItem.submenu = zoomMenu
        menu.addItem(zoomItem)

        let lockItem = ClosureMenuItem("Lock Position", symbol: "lock") { [weak self] in self?.toggleLock() }
        lockItem.state = isLocked ? .on : .off
        menu.addItem(lockItem)

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Close", symbol: "xmark", keyEquivalent: "w") { [weak self] in self?.close() })
        menu.addItem(ClosureMenuItem("Close All Pins") { Pins.closeAll() })
        return menu
    }
}
