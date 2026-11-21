import AppKit
import Combine
import GustyCore
import Quartz
import SwiftUI

/// The capture history browser window.
@MainActor
public enum HistoryWindow {
    private static var controller: HistoryWindowController?

    /// Brings the history window forward, creating it if needed.
    public static func show() {
        if let controller {
            controller.present()
            return
        }
        let controller = HistoryWindowController()
        controller.onClose = { [weak controller] in
            // Free the grid and its thumbnails once the window is gone (frame is autosaved).
            if let controller, HistoryWindow.controller === controller { HistoryWindow.controller = nil }
        }
        self.controller = controller
        controller.present()
    }
}

/// A standard titled window that also routes ⌘W / ⌘F itself (GustyShot is a menu bar app and
/// may not have a main menu) and hands Quick Look control to its controller.
final class HistoryNSWindow: NSWindow {
    weak var historyController: HistoryWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" {
            performClose(nil)
            return true
        }
        if flags == .command, key == "f" {
            historyController?.focusSearch()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // Quick Look calls these on the main thread; the declarations themselves are nonisolated.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { historyController?.takePreviewPanelControl(panel) }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { historyController?.releasePreviewPanelControl(panel) }
    }
}

/// A Quick Look item with a readable title (history files are named by UUID).
final class HistoryPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL!
    let previewItemTitle: String!

    init(url: URL, title: String) {
        previewItemURL = url
        previewItemTitle = title
    }
}

@MainActor
final class HistoryWindowController: NSWindowController {
    let coordinator: HistoryCoordinator
    var onClose: (() -> Void)?

    private var filterControl: NSSegmentedControl?
    private var searchItem: NSSearchToolbarItem?
    private var cancellables: Set<AnyCancellable> = []
    private var previewItems: [HistoryPreviewItem] = []

    private enum ToolbarID {
        static let filter = NSToolbarItem.Identifier("gusty.history.filter")
        static let search = NSToolbarItem.Identifier("gusty.history.search")
        static let clear = NSToolbarItem.Identifier("gusty.history.clear")
    }

    private static let autosaveName = "GustyShotHistoryWindow"

    init() {
        let store = HistoryStore.shared
        let model = HistoryBrowserModel()
        coordinator = HistoryCoordinator(store: store, model: model)

        let window = HistoryNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = "Capture History"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        window.contentMinSize = NSSize(width: 560, height: 400)

        let hosting = NSHostingController(rootView: HistoryBrowserView(store: store, model: model, coordinator: coordinator))
        hosting.sizingOptions = [.minSize]
        hosting.sceneBridgingOptions = []
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 940, height: 660))

        super.init(window: window)

        window.delegate = self
        window.historyController = self
        coordinator.window = window
        coordinator.onToggleQuickLook = { [weak self] in self?.toggleQuickLook() }
        coordinator.onSelectionChanged = { [weak self] in self?.selectionDidChange() }

        let toolbar = NSToolbar(identifier: "gusty.history.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        if !window.setFrameUsingName(Self.autosaveName) { window.center() }
        window.setFrameAutosaveName(Self.autosaveName)

        observe(store: store, model: model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func present() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func observe(store: HistoryStore, model: HistoryBrowserModel) {
        store.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.window?.subtitle = items.isEmpty ? "" : HistoryText.countSubtitle(items.count)
                    let before = self.coordinator.model.selection
                    self.coordinator.model.selection.prune(keeping: Set(items.map(\.id)))
                    if before != self.coordinator.model.selection { self.selectionDidChange() }
                    self.window?.toolbar?.validateVisibleItems()
                }
            }
            .store(in: &cancellables)

        model.$filter
            .receive(on: DispatchQueue.main)
            .sink { [weak self] filter in
                MainActor.assumeIsolated {
                    self?.filterControl?.selectedSegment = filter.rawValue
                }
            }
            .store(in: &cancellables)
    }

    // MARK: Toolbar actions

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        coordinator.model.filter = HistoryFilter(rawValue: sender.selectedSegment) ?? .all
        selectionDidChange()
    }

    @objc private func clearHistory(_ sender: Any?) {
        coordinator.confirmClearHistory()
    }

    func focusSearch() {
        searchItem?.beginSearchInteraction()
    }

    // MARK: Quick Look

    private func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard !coordinator.selectedItems().isEmpty else { return NSSound.beep() }
        panel.makeKeyAndOrderFront(nil)
    }

    private func selectionDidChange() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible,
              panel.dataSource === self else { return }
        refreshPreviewItems()
        panel.reloadData()
    }

    private func refreshPreviewItems() {
        let store = coordinator.store
        previewItems = coordinator.selectedItems().map { item in
            HistoryPreviewItem(url: store.url(for: item), title: HistoryText.displayTitle(for: item))
        }
    }

    func takePreviewPanelControl(_ panel: QLPreviewPanel) {
        refreshPreviewItems()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    func releasePreviewPanelControl(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        previewItems = []
    }
}

// MARK: - NSWindowDelegate

extension HistoryWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self {
            panel.orderOut(nil)
        }
        coordinator.thumbnails.removeAll()
        // Defer so the window finishes closing before its controller is released, and keep it
        // if the window was reopened in the meantime.
        Task { @MainActor [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            self.onClose?()
        }
    }
}

// MARK: - NSToolbarDelegate

extension HistoryWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ToolbarID.filter, .flexibleSpace, ToolbarID.clear, ToolbarID.search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ToolbarID.filter, ToolbarID.clear, ToolbarID.search, .flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case ToolbarID.filter:
            let control = NSSegmentedControl(
                labels: HistoryFilter.allCases.map(\.title),
                trackingMode: .selectOne,
                target: self,
                action: #selector(filterChanged(_:))
            )
            control.selectedSegment = coordinator.model.filter.rawValue
            control.segmentStyle = .automatic
            control.setAccessibilityLabel("Show")
            control.setToolTip("Show all captures", forSegment: HistoryFilter.all.rawValue)
            control.setToolTip("Show only screenshots", forSegment: HistoryFilter.screenshots.rawValue)
            control.setToolTip("Show only recordings", forSegment: HistoryFilter.recordings.rawValue)
            filterControl = control
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = control
            item.label = "Show"
            item.paletteLabel = "Show"
            return item

        case ToolbarID.search:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Search"
            item.paletteLabel = "Search"
            item.searchField.placeholderString = "Search"
            item.searchField.sendsSearchStringImmediately = true
            item.searchField.delegate = self
            item.searchField.setAccessibilityLabel("Search history")
            item.searchField.toolTip = "Search by kind or date, such as “window” or “yesterday”"
            searchItem = item
            return item

        case ToolbarID.clear:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Clear History…"
            item.paletteLabel = "Clear History"
            item.toolTip = "Remove every capture from history"
            item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Clear History…")
            item.isBordered = true
            item.target = self
            item.action = #selector(clearHistory(_:))
            return item

        default:
            return nil
        }
    }
}

extension HistoryWindowController: NSToolbarItemValidation {
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        item.itemIdentifier == ToolbarID.clear ? !coordinator.store.items.isEmpty : true
    }
}

// MARK: - Search

extension HistoryWindowController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        coordinator.model.query = field.stringValue
        selectionDidChange()
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        coordinator.model.query = ""
        selectionDidChange()
    }
}

// MARK: - Quick Look data source

extension HistoryWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewItems.indices.contains(index) ? previewItems[index] : nil
    }

    /// With a single item previewed, arrow keys move the grid selection (like Finder).
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, previewItems.count <= 1 else { return false }
        let direction: GridNavigation.Direction
        switch event.keyCode {
        case 123: direction = .left
        case 124: direction = .right
        case 125: direction = .down
        case 126: direction = .up
        default: return false
        }
        coordinator.move(direction, extend: false)
        return true
    }
}
