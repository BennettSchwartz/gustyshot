import AppKit
import GustyCore

/// The editor window. There is no main menu in this menu-bar app, so standard key equivalents
/// (⌘C, ⌘S, ⌘Z…) are routed here before anything else sees them.
final class EditorWindow: NSWindow {
    var keyEquivalentHandler: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let handler = keyEquivalentHandler, handler(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The editor's menus. The app has no menu bar, so these — the canvas's context menu and the
/// toolbar's Zoom and Save menus — are where its commands and their shortcuts can be found.
@MainActor
enum EditorCommands {
    /// Right-click menu. Items have no target: they go up the responder chain to the editor's
    /// window controller, which validates them (Duplicate and Delete need a selection).
    static func canvasMenu() -> NSMenu {
        let menu = NSMenu(title: "Canvas")
        menu.addItem(item("Duplicate", #selector(EditorWindowController.duplicate(_:)), "d"))
        menu.addItem(item("Delete", #selector(EditorWindowController.delete(_:)), String(UnicodeScalar(NSBackspaceCharacter)!), modifiers: []))
        menu.addItem(.separator())
        menu.addItem(item("Copy Image", #selector(EditorWindowController.copy(_:)), "c"))
        menu.addItem(.separator())
        zoomItems(target: nil).forEach(menu.addItem)
        return menu
    }

    static func zoomMenu(target: AnyObject) -> NSMenu {
        let menu = NSMenu(title: "Zoom")
        zoomItems(target: target).forEach(menu.addItem)
        return menu
    }

    static func saveMenu(target: AnyObject) -> NSMenu {
        let menu = NSMenu(title: "Save")
        menu.addItem(item("Save", #selector(EditorWindowController.saveDocument(_:)), "s", target: target))
        menu.addItem(item("Save As…", #selector(EditorWindowController.saveDocumentAs(_:)), "s", modifiers: [.command, .shift], target: target))
        return menu
    }

    private static func zoomItems(target: AnyObject?) -> [NSMenuItem] {
        [
            item("Zoom In", #selector(EditorWindowController.zoomIn(_:)), "+", target: target),
            item("Zoom Out", #selector(EditorWindowController.zoomOut(_:)), "-", target: target),
            item("Zoom to Fit", #selector(EditorWindowController.zoomToFit(_:)), "0", target: target),
            item("Actual Size", #selector(EditorWindowController.zoomToActualSize(_:)), "1", target: target),
        ]
    }

    private static func item(_ title: String, _ action: Selector, _ key: String, modifiers: NSEvent.ModifierFlags = .command,
                             target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        return item
    }
}

/// Toolbar button that starts a file drag of the finished image, for dropping into Mail,
/// Messages, Slack, the Finder… A plain click explains what it's for.
@MainActor
final class DragOutButton: NSButton, NSDraggingSource {
    var fileProvider: (() -> URL?)?
    var previewProvider: (() -> NSImage?)?
    var prepare: (() -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 28))
        bezelStyle = .toolbar
        setButtonType(.momentaryPushIn)
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "rectangle.and.hand.point.up.left", accessibilityDescription: "Drag Image")
        toolTip = "Drag the image into another app or the Finder"
        setAccessibilityLabel("Drag Image")
        setAccessibilityHelp("Drag this button into another app to drop the image as a PNG file. To share without dragging, use Share or Copy.")
        target = self
        action = #selector(explain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        prepare?()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        prepare?()
        highlight(true)
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                highlight(false)
                if bounds.contains(convert(next.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            let p = next.locationInWindow
            if hypot(p.x - start.x, p.y - start.y) > 3 {
                highlight(false)
                startDrag(with: next)
                return
            }
        }
        highlight(false)
    }

    private func startDrag(with event: NSEvent) {
        guard let url = fileProvider?() else {
            NSSound.beep()
            return
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = previewProvider?() ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage()
        let size = preview.size == .zero ? NSSize(width: 64, height: 64) : preview.size
        let origin = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: origin.x - size.width / 2, y: origin.y - size.height / 2, width: size.width, height: size.height), contents: preview)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    @objc private func explain() {
        Toast.show("Drag this button into another app to drop the image", symbol: "hand.point.up.left")
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Holds the format pop-up shown in the Save As panel and keeps the panel's file type in sync.
@MainActor
final class SaveFormatAccessory: NSObject {
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private weak var panel: NSSavePanel?
    private(set) var format: ImageFormat

    init(panel: NSSavePanel, initial: ImageFormat) {
        self.panel = panel
        self.format = initial
        let label = NSTextField(labelWithString: "Format:")
        label.alignment = .right
        for f in ImageFormat.allCases {
            popup.addItem(withTitle: f.displayName)
            popup.lastItem?.representedObject = f.rawValue
        }
        popup.selectItem(at: ImageFormat.allCases.firstIndex(of: initial) ?? 0)
        popup.setAccessibilityLabel("Format")
        let stack = NSStackView(views: [label, popup])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        super.init()
        popup.target = self
        popup.action = #selector(formatChanged)
        panel.accessoryView = stack
        panel.allowedContentTypes = [initial.utType]
    }

    @objc private func formatChanged() {
        guard let raw = popup.selectedItem?.representedObject as? String, let f = ImageFormat(rawValue: raw) else { return }
        format = f
        guard let panel else { return }
        panel.allowedContentTypes = [f.utType]
        // Keep the typed name, swap the extension.
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + f.fileExtension
    }
}
