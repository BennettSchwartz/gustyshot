import AppKit
import Combine
import SwiftUI
import GustyCore

private extension NSToolbarItem.Identifier {
    static let toolsMarkup = Self("annotate.tools.markup")
    static let undo = Self("annotate.undo")
    static let redo = Self("annotate.redo")
    static let copy = Self("annotate.copy")
    static let pin = Self("annotate.pin")
    static let dragOut = Self("annotate.dragOut")
    static let share = Self("annotate.share")
    static let save = Self("annotate.save")
    static let zoom = Self("annotate.zoom")
    static let backdrop = Self("annotate.backdrop")
}

/// One editor window: a standard titled, resizable window with a unified toolbar (drawn by the
/// system in Liquid Glass), the zoomable canvas, a floating style bar and a backdrop inspector.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSToolbarItemValidation,
    NSMenuItemValidation, EditorModelObserver {

    let model: EditorModel
    private(set) var fileURL: URL?
    /// True once this window has saved its edits at least once.
    private(set) var savedEdits = false
    var onClose: (() -> Void)?

    private let container: CanvasContainerView
    private let exporter: EditorExporter
    private let splitController = NSSplitViewController()
    private var inspectorItem: NSSplitViewItem?
    private var toolGroups: [(group: NSToolbarItemGroup, tools: [EditorTool])] = []
    private var cancellables: Set<AnyCancellable> = []
    private var saveAccessory: SaveFormatAccessory?
    private var isSaving = false
    private weak var shareButton: NSButton?
    private var isPreparingShare = false
    /// This window's History entry: every Save updates the same one.
    private let historyID = UUID()

    /// One group for every tool. When the window is too narrow, macOS collapses a group into a
    /// pop-up showing its selected item — with separate groups, all but one would show up empty.
    private static let toolSections: [(NSToolbarItem.Identifier, String, [EditorTool])] = [
        (.toolsMarkup, "Tools", [.select, .arrow, .line, .rectangle, .ellipse,
                                 .pen, .highlighter, .text, .step, .redact, .spotlight, .crop]),
    ]

    var canvas: CanvasView { container.canvas }

    init(capture: Capture, sourceURL: URL?) {
        model = EditorModel(capture: capture)
        fileURL = sourceURL
        container = CanvasContainerView(model: model)
        exporter = EditorExporter(model: model)
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: true)
        super.init(window: window)
        exporter.canvas = container.canvas
        configure(window)
        model.addObserver(self)
        model.$isEdited
            .sink { [weak self] edited in self?.updateDocumentEdited(edited) }
            .store(in: &cancellables)
        updateTitle()
        syncToolSelection()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Window setup

    private func configure(_ window: EditorWindow) {
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = NSSize(width: 520, height: 380)
        window.keyEquivalentHandler = { [weak self] event in
            MainActor.assumeIsolated { self?.handleKeyEquivalent(event) ?? false }
        }

        let canvasController = NSViewController()
        canvasController.view = container
        let mainItem = NSSplitViewItem(viewController: canvasController)
        mainItem.minimumThickness = 360
        splitController.addSplitViewItem(mainItem)

        let inspector = NSHostingController(rootView: BackdropInspector(model: model))
        inspector.sizingOptions = []
        let inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        inspectorItem.isCollapsed = true
        inspectorItem.canCollapse = true
        splitController.addSplitViewItem(inspectorItem)
        self.inspectorItem = inspectorItem
        window.contentViewController = splitController

        let toolbar = NSToolbar(identifier: "GustyShotAnnotationEditor")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.setFrame(initialFrame(), display: false)
        window.initialFirstResponder = container.canvas
        window.setAccessibilityLabel("Annotation editor")
    }

    /// Opens big enough for the whole toolbar to show without collapsing (at least 1280 × 760),
    /// larger for big captures, and never more than ~92% of the screen.
    private func initialFrame() -> NSRect {
        let screen = NSScreen.underMouse
        let visible = screen.visibleFrame
        let image = model.capture.pointSize
        let toolbarHeight: CGFloat = 52
        let chrome = CGSize(width: 64, height: toolbarHeight + 72 + 40)
        let width = min(max(image.width + chrome.width, 1280), visible.width * 0.92)
        let height = min(max(image.height + chrome.height, 760), visible.height * 0.92)
        return NSRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(), width: width, height: height)
    }

    func present() {
        guard let window else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(container.canvas)
        exporter.scheduleTemporaryFile(after: 1.5)
    }

    // MARK: Title

    /// The file's name as the Finder shows it (honouring "Show all filename extensions").
    private var documentName: String {
        guard let fileURL else { return "Untitled Capture" }
        return FileManager.default.displayName(atPath: fileURL.path)
    }

    private func updateTitle() {
        guard let window else { return }
        window.title = documentName
        window.representedURL = fileURL
        let size = model.outputPixelSize
        window.subtitle = "\(Int(size.width)) × \(Int(size.height)) px"
    }

    // MARK: Model observation

    func editorContentDidChange(from old: EditorContent, to new: EditorContent) {
        if old.cropRect != new.cropRect || old.backdrop != new.backdrop { updateTitle() }
        exporter.scheduleTemporaryFile()
    }

    func editorToolDidChange() { syncToolSelection() }

    func editorCropDidChange() {
        syncToolSelection()
        updateDocumentEdited(model.isEdited)
    }

    /// The close button's "unsaved" dot also covers a crop frame that hasn't been applied yet.
    private func updateDocumentEdited(_ edited: Bool) {
        window?.isDocumentEdited = edited || model.hasPendingCrop
    }

    private func syncToolSelection() {
        for (group, tools) in toolGroups {
            for (i, tool) in tools.enumerated() where i < group.subitems.count {
                group.setSelected(tool == model.tool, at: i)
            }
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.toolSections.map(\.0) + [
            .flexibleSpace, .undo, .redo, .zoom, .flexibleSpace,
            .pin, .dragOut, .share, .copy, .save,
            .inspectorTrackingSeparator, .flexibleSpace, .backdrop,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if let section = Self.toolSections.first(where: { $0.0 == id }) {
            return makeToolGroup(id: id, label: section.1, tools: section.2)
        }
        switch id {
        case .undo:
            return makeItem(id, label: "Undo", symbol: "arrow.uturn.backward", help: "Undo (⌘Z)", action: #selector(undoAction(_:)))
        case .redo:
            return makeItem(id, label: "Redo", symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)", action: #selector(redoAction(_:)))
        case .copy:
            // A labelled button beside Save: the two ways most people finish.
            let item = makeItem(id, label: "Copy", symbol: "doc.on.doc", help: "Copy (⌘C)", action: #selector(copyAction(_:)))
            item.image = nil
            item.title = "Copy"
            return item
        case .pin:
            return makeItem(id, label: "Pin", symbol: "pin", help: "Pin", action: #selector(pinAction(_:)))
        case .dragOut:
            let item = NSToolbarItem(itemIdentifier: id)
            let button = DragOutButton()
            // Keyboard and VoiceOver presses (performClick / AXPress) can't drag, so they open the share
            // picker instead. A plain mouse click stays inert because DragOutButton.mouseDown never sends the action.
            button.target = self
            button.action = #selector(shareAction(_:))
            button.fileProvider = { [weak self] in self?.exporter.temporaryFileNow() }
            button.previewProvider = { [weak self] in self?.exporter.dragPreview }
            button.prepare = { [weak self] in self?.exporter.prepareTemporaryFile() }
            item.view = button
            item.label = "Drag"
            item.paletteLabel = "Drag Image"
            item.toolTip = button.toolTip
            // A menu can't drag either: the toolbar's overflow menu offers the same action.
            let menuForm = NSMenuItem(title: "Share…", action: #selector(shareAction(_:)), keyEquivalent: "")
            menuForm.target = self
            item.menuFormRepresentation = menuForm
            return item
        case .share:
            // A plain button rather than the system share item: the picker needs a file, and this
            // prepares it off the main thread first instead of rendering while the window waits.
            let item = NSToolbarItem(itemIdentifier: id)
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 36, height: 28))
            button.bezelStyle = .toolbar
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
            button.target = self
            button.action = #selector(shareAction(_:))
            button.toolTip = "Share"
            button.setAccessibilityLabel("Share")
            shareButton = button
            item.view = button
            item.label = "Share"
            item.paletteLabel = "Share"
            item.toolTip = button.toolTip
            let menuForm = NSMenuItem(title: "Share…", action: #selector(shareAction(_:)), keyEquivalent: "")
            menuForm.target = self
            item.menuFormRepresentation = menuForm
            return item
        case .save:
            // Click saves; the arrow beside it offers Save As… (there's no File menu to find it in).
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Save"
            item.paletteLabel = "Save"
            item.toolTip = "Save (⌘S)"
            item.title = "Save"
            item.isBordered = true
            item.target = self
            item.action = #selector(saveAction(_:))
            item.menu = EditorCommands.saveMenu(target: self)
            item.showsIndicator = true
            item.style = .prominent
            return item
        case .zoom:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Zoom"
            item.paletteLabel = "Zoom"
            item.toolTip = "Zoom"
            item.image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: "Zoom")
            item.isBordered = true
            item.menu = EditorCommands.zoomMenu(target: self)
            item.showsIndicator = true
            item.autovalidates = false   // menu only, always available
            return item
        case .backdrop:
            return makeItem(id, label: "Backdrop", symbol: "photo.artframe", help: "Show or hide backdrop options", action: #selector(toggleBackdrop(_:)))
        default:
            return nil
        }
    }

    private func makeItem(_ id: NSToolbarItem.Identifier, label: String, symbol: String, help: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = self
        item.action = action
        return item
    }

    private func makeToolGroup(id: NSToolbarItem.Identifier, label: String, tools: [EditorTool]) -> NSToolbarItemGroup {
        let images = tools.map { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: $0.name) ?? NSImage() }
        let group = NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne, labels: tools.map(\.name),
                                       target: self, action: #selector(toolGroupChanged(_:)))
        group.label = label
        group.paletteLabel = label
        group.controlRepresentation = .automatic
        for (i, item) in group.subitems.enumerated() where i < tools.count {
            item.toolTip = tools[i].help
            item.label = tools[i].name
        }
        toolGroups.removeAll { $0.group.itemIdentifier == id }
        toolGroups.append((group, tools))
        for (i, tool) in tools.enumerated() { group.setSelected(tool == model.tool, at: i) }
        return group
    }

    @objc private func toolGroupChanged(_ sender: Any?) {
        var chosen: EditorTool?
        if let group = sender as? NSToolbarItemGroup, let entry = toolGroups.first(where: { $0.group === group }),
           entry.tools.indices.contains(group.selectedIndex) {
            chosen = entry.tools[group.selectedIndex]
        } else if let item = sender as? NSToolbarItem {
            for entry in toolGroups {
                if let i = entry.group.subitems.firstIndex(where: { $0 === item }), entry.tools.indices.contains(i) { chosen = entry.tools[i] }
            }
        }
        guard let tool = chosen else { syncToolSelection(); return }
        if canvas.isEditingText { canvas.finishTextEditing(commit: true) }
        model.tool = tool
        syncToolSelection()
        window?.makeFirstResponder(canvas)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .undo:
            let name = model.undoManager.undoActionName
            item.toolTip = name.isEmpty ? "Undo (⌘Z)" : "Undo \(name) (⌘Z)"
            return model.undoManager.canUndo || canvas.isEditingText || model.isCropping
        case .redo:
            let name = model.undoManager.redoActionName
            item.toolTip = name.isEmpty ? "Redo (⇧⌘Z)" : "Redo \(name) (⇧⌘Z)"
            return model.undoManager.canRedo
        case .backdrop:
            item.toolTip = (inspectorItem?.isCollapsed ?? true) ? "Show backdrop options" : "Hide backdrop options"
            return true
        default:
            return !isSaving || item.itemIdentifier != .save
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(duplicate(_:)), #selector(delete(_:)):
            return model.selectedAnnotation != nil && !model.isCropping
        case #selector(saveAction(_:)), #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return !isSaving
        case #selector(shareAction(_:)):
            return !isPreparingShare
        default:
            return true
        }
    }

    // MARK: Actions

    @objc func undoAction(_ sender: Any?) { performUndo() }
    @objc func redoAction(_ sender: Any?) { performRedo() }
    @objc func copyAction(_ sender: Any?) { copyImage() }
    @objc func saveAction(_ sender: Any?) { Task { await save() } }

    @objc func pinAction(_ sender: Any?) {
        finishTransientEditing()
        Task {
            guard let capture = await exporter.renderedCapture() else {
                Toast.showError(GustyError.encodingFailed)
                return
            }
            AppRouter.shared.pin(capture)
        }
    }

    @objc func toggleBackdrop(_ sender: Any?) {
        splitController.toggleInspector(sender)
    }

    /// Renders and writes the PNG in the background, then shows the share picker.
    @objc func shareAction(_ sender: Any?) {
        guard !isPreparingShare else { return }
        finishTransientEditing()
        isPreparingShare = true
        Task {
            let url = await exporter.temporaryFile()
            isPreparingShare = false
            guard let url else {
                Toast.showError(GustyError.encodingFailed)
                return
            }
            showSharePicker(for: url)
        }
    }

    private func showSharePicker(for url: URL) {
        guard let window, window.isVisible else { return }
        let picker = NSSharingServicePicker(items: [url])
        if let button = shareButton, button.window === window, !button.isHiddenOrHasHiddenAncestor {
            picker.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else if let content = window.contentView {
            // Share was chosen from the toolbar's overflow menu: show the picker below the toolbar.
            let top = content.isFlipped ? content.safeAreaInsets.top : content.bounds.maxY - content.safeAreaInsets.top
            picker.show(relativeTo: NSRect(x: content.bounds.maxX - 48, y: top, width: 1, height: 1), of: content, preferredEdge: .minY)
        }
    }

    @objc func zoomIn(_ sender: Any?) { container.zoom(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { container.zoom(by: 0.8) }
    @objc func zoomToFit(_ sender: Any?) { container.zoomToFit() }
    @objc func zoomToActualSize(_ sender: Any?) { container.zoomToActualSize() }

    // Responder-chain versions, so an app-level Edit/File menu works too.
    @objc func undo(_ sender: Any?) { performUndo() }
    @objc func redo(_ sender: Any?) { performRedo() }
    @objc func copy(_ sender: Any?) { copyImage() }
    @objc func saveDocument(_ sender: Any?) { Task { await save() } }
    @objc func saveDocumentAs(_ sender: Any?) { saveAs() }
    @objc func duplicate(_ sender: Any?) {
        guard !model.isCropping else { return }
        model.duplicateSelection()
    }

    @objc func delete(_ sender: Any?) {
        guard !model.isCropping, canvas.gesture == nil else { return }
        model.deleteSelection()
    }

    private func performUndo() {
        if canvas.isEditingText {
            canvas.finishTextEditing(commit: true)
        }
        if model.isCropping {
            model.cancelCrop()
            return
        }
        canvas.cancelGesture()
        model.undo()
    }

    private func performRedo() {
        if canvas.isEditingText { canvas.finishTextEditing(commit: true) }
        if model.isCropping { model.cancelCrop() }
        canvas.cancelGesture()
        model.redo()
    }

    /// Commits typing and applies a pending crop before exporting, so what you see is what you get.
    private func finishTransientEditing() {
        if canvas.isEditingText { canvas.finishTextEditing(commit: true) }
        if model.isCropping { model.applyCrop() }
        canvas.cancelGesture()
    }

    private func copyImage() {
        finishTransientEditing()
        Task {
            if await exporter.copyToClipboard() {
                Toast.show("Copied", symbol: "doc.on.doc")
            } else {
                Toast.showError(GustyError.encodingFailed)
            }
        }
    }

    // MARK: Keyboard

    /// Standard shortcuts, handled at the window because the app has no menu bar of its own.
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard let window, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), !flags.contains(.control) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)

        // While typing, shortcuts belong to the text (⌘← and ⌘→ move to the line's start and end,
        // ⌘⌫ deletes to the line start…), except the few that act on the whole document.
        if let textView = window.firstResponder as? NSTextView {
            switch (key, shift, option) {
            case ("\r", false, false):
                guard canvas.isEditingText else { break }
                canvas.finishTextEditing(commit: true)
                return true
            case ("c", false, false): return NSApp.sendAction(#selector(NSText.copy(_:)), to: textView, from: self)
            case ("x", false, false): return NSApp.sendAction(#selector(NSText.cut(_:)), to: textView, from: self)
            case ("v", false, false): return NSApp.sendAction(#selector(NSText.paste(_:)), to: textView, from: self)
            case ("a", false, false): return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: textView, from: self)
            case ("z", false, false): textView.undoManager?.undo(); return true
            case ("z", true, false): textView.undoManager?.redo(); return true
            case ("s", _, false), ("w", false, false), ("d", false, false):
                break   // Save, Save As, Close and Duplicate finish the text first (below).
            case ("=", _, false), ("+", _, false), ("-", false, false), ("0", false, false), ("1", false, false):
                break   // Zooming leaves the text alone.
            default:
                return false   // The text view handles it (keyDown → its key bindings).
            }
        }

        // Document commands end the typing session first (zooming doesn't need to).
        let isZoom = ["=", "+", "-", "0", "1"].contains(key)
        if canvas.isEditingText, !isZoom { canvas.finishTextEditing(commit: true) }

        switch (key, shift, option) {
        case ("c", false, false): copyImage()
        case ("s", false, false): Task { await save() }
        case ("s", true, false): saveAs()
        case ("w", false, false): window.performClose(nil)
        case ("z", false, false): performUndo()
        case ("z", true, false): performRedo()
        case ("d", false, false):
            guard !model.isCropping else { return true }
            model.duplicateSelection()
        case ("=", _, false), ("+", _, false): container.zoom(by: 1.25)
        case ("-", false, false): container.zoom(by: 0.8)
        case ("0", false, false): container.zoomToFit()
        case ("1", false, false): container.zoomToActualSize()
        case ("\r", false, false):
            if model.isCropping { model.applyCrop() } else { return false }
        case ("\u{8}", false, false), ("\u{7f}", false, false):
            model.deleteSelection()
        default:
            return false
        }
        return true
    }

    // MARK: Saving

    /// Saves over the source file, or creates a new one in the save folder. Returns success.
    @discardableResult
    func save() async -> Bool {
        guard !isSaving else { return false }
        finishTransientEditing()
        isSaving = true
        defer { isSaving = false }
        let snapshot = model.content
        do {
            let result = try await exporter.save(overwriting: fileURL)
            didSave(result.capture, to: result.url, snapshot: snapshot)
            return true
        } catch {
            Toast.showError(error)
            return false
        }
    }

    /// Asks for a location and format in a Save panel, then writes the image there.
    func saveAs() {
        guard let window, !isSaving else { return }
        finishTransientEditing()
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = fileURL?.deletingLastPathComponent() ?? SaveLocation.currentFolder()
        let initial: ImageFormat
        if let ext = fileURL?.pathExtension.lowercased() {
            initial = ["jpg", "jpeg"].contains(ext) ? .jpeg : (ext == "heic" ? .heic : (ext == "png" ? .png : Prefs.imageFormat))
        } else {
            initial = Prefs.imageFormat
        }
        let accessory = SaveFormatAccessory(panel: panel, initial: initial)
        saveAccessory = accessory
        let suggested = fileURL?.deletingPathExtension().lastPathComponent
            ?? FileNamer.baseName(template: Prefs.fileNameTemplate, date: model.capture.date, kind: .edited, appName: model.capture.appName)
        panel.nameFieldStringValue = suggested + "." + initial.fileExtension
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                let format = accessory.format
                self.saveAccessory = nil
                guard response == .OK, let url = panel.url else { return }
                Task { await self.write(to: url, format: format) }
            }
        }
    }

    private func write(to url: URL, format: ImageFormat) async {
        isSaving = true
        defer { isSaving = false }
        let snapshot = model.content
        do {
            let capture = try await exporter.save(to: url, format: format)
            didSave(capture, to: url, snapshot: snapshot)
        } catch {
            Toast.showError(error)
        }
    }

    private func didSave(_ capture: Capture, to url: URL, snapshot: EditorContent) {
        fileURL = url
        savedEdits = true
        if model.content == snapshot { model.markSaved() }
        updateTitle()
        HistoryStore.shared.record(EditorExporter.historyCapture(from: capture, id: historyID, date: Date()), savedURL: url)
        Toast.show("Saved", symbol: "checkmark.circle")
    }

    // MARK: Closing

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        model.undoManager
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if canvas.isEditingText { canvas.finishTextEditing(commit: true) }
        canvas.cancelGesture()
        // A crop frame that hasn't been applied counts: Save applies it, as Copy and Share do,
        // and Cancel leaves it on screen as it was.
        guard model.hasUnsavedChanges else { return true }
        guard !isSaving else { return false }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save the changes you made to “\(documentName)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        let dontSave = alert.addButton(withTitle: "Don’t Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = [.command]
        dontSave.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn:
                    Task {
                        if await self.save() { self.window?.close() }
                    }
                case .alertSecondButtonReturn:
                    self.window?.close()
                default:
                    break
                }
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        exporter.discardTemporaryFiles()
        model.undoManager.removeAllActions()
        cancellables.removeAll()
        let handler = onClose
        onClose = nil
        handler?()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        canvas.refreshCursor()
    }
}
