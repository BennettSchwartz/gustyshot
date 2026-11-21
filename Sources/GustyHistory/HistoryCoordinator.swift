import AppKit
import AVFoundation
import GustyCore
import ImageIO
import UniformTypeIdentifiers

/// View state for the browser: filter, search, selection.
@MainActor
final class HistoryBrowserModel: ObservableObject {
    @Published var filter: HistoryFilter = .all
    @Published var query = ""
    @Published var selection = GridSelection()
    /// Set when keyboard navigation moves the cursor, so the grid scrolls it into view.
    @Published var scrollTarget: UUID?
    /// Columns in the grid right now (reported by the view; used for ↑/↓).
    var columns = 1

    private struct MemoKey: Equatable {
        let items: [HistoryItem]
        let filter: HistoryFilter
        let query: String
        let day: Date
    }
    private var memo: (key: MemoKey, sections: [HistorySection])?

    /// Filtered, searched, day-grouped items (memoized; recomputed when inputs change).
    func sections(from items: [HistoryItem], now: Date = Date()) -> [HistorySection] {
        let calendar = Calendar.current
        let key = MemoKey(items: items, filter: filter, query: query, day: calendar.startOfDay(for: now))
        if let memo, memo.key == key { return memo.sections }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = HistorySearch(now: now, calendar: calendar)
        let visible = items.filter { filter.includes($0) && (trimmed.isEmpty || search.matches($0, query: trimmed)) }
        let sections = HistoryGrouping.sections(for: visible, now: now, calendar: calendar)
        memo = (key, sections)
        return sections
    }
}

/// A `CGImage` that may cross into a background task (it's immutable).
struct ImageBox: @unchecked Sendable {
    let image: CGImage
}

extension HistoryItem {
    /// Identifies the item's current files. Saving from the editor replaces an item's files under
    /// the same id (with a new date), so a thumbnail is cached and reloaded by this, not the id.
    var thumbnailKey: String { "\(id.uuidString)@\(date.timeIntervalSinceReferenceDate)" }
}

/// Loads tile thumbnails off the main thread and caches them.
@MainActor
final class ThumbnailLoader {
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 600
    }

    func cached(_ item: HistoryItem) -> NSImage? {
        cache.object(forKey: item.thumbnailKey as NSString)
    }

    func load(_ item: HistoryItem, from store: HistoryStore) async -> NSImage? {
        if let hit = cached(item) { return hit }
        let thumbnailURL = store.thumbnailURL(for: item)
        let fileURL = store.url(for: item)
        let isVideo = item.isVideo
        let box = await Task.detached(priority: .utility) { () -> ImageBox? in
            if let thumbnailURL, let image = Self.decode(thumbnailURL, maxPixel: 480) { return ImageBox(image: image) }
            if isVideo { return await Self.firstFrame(of: fileURL, maxPixel: 480) }
            return Self.decode(fileURL, maxPixel: 480).map(ImageBox.init)
        }.value
        guard let box, !Task.isCancelled else { return nil }
        let image = NSImage(cgImage: box.image, size: .zero)
        cache.setObject(image, forKey: item.thumbnailKey as NSString)
        return image
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private nonisolated static func decode(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated static func firstFrame(of url: URL, maxPixel: Int) async -> ImageBox? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return ImageBox(image: image)
    }
}

/// Performs every browser action (open, copy, pin, reveal, export, delete, drag, selection).
@MainActor
final class HistoryCoordinator {
    let store: HistoryStore
    let model: HistoryBrowserModel
    let thumbnails = ThumbnailLoader()
    weak var window: NSWindow?

    /// Hooks provided by the window controller.
    var onToggleQuickLook: () -> Void = {}
    var onSelectionChanged: () -> Void = {}

    private static let log = Log.make("history")

    init(store: HistoryStore, model: HistoryBrowserModel) {
        self.store = store
        self.model = model
    }

    // MARK: Derived state

    func sections() -> [HistorySection] { model.sections(from: store.items) }

    /// Visible items in display order.
    func orderedItems() -> [HistoryItem] { sections().flatMap(\.items) }

    /// Selected items that are currently visible, in display order.
    func selectedItems() -> [HistoryItem] {
        let selected = model.selection.selected
        return orderedItems().filter { selected.contains($0.id) }
    }

    /// The latest copy of an item (its saved path may have changed since the view captured it).
    private func current(_ item: HistoryItem) -> HistoryItem {
        store.items.first { $0.id == item.id } ?? item
    }

    func savedFileExists(_ item: HistoryItem) -> Bool {
        store.savedURL(for: current(item)) != nil
    }

    // MARK: Selection

    func click(_ item: HistoryItem) {
        let flags = NSEvent.modifierFlags
        model.selection.click(
            item.id,
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            ordered: orderedItems().map(\.id)
        )
        onSelectionChanged()
    }

    func move(_ direction: GridNavigation.Direction, extend: Bool) {
        let sections = sections()
        let ordered = sections.flatMap(\.items).map(\.id)
        guard !ordered.isEmpty else { return }
        let target: Int
        if let origin = model.selection.navigationOrigin(in: ordered) {
            target = GridNavigation.move(
                from: origin,
                direction: direction,
                sectionCounts: sections.map(\.items.count),
                columns: model.columns
            )
        } else {
            target = 0
        }
        model.selection.moveCursor(to: ordered[target], extend: extend, ordered: ordered)
        model.scrollTarget = ordered[target]
        onSelectionChanged()
    }

    func selectAll() {
        model.selection.selectAll(orderedItems().map(\.id))
        onSelectionChanged()
    }

    func clearSelection() {
        model.selection.clear()
        onSelectionChanged()
    }

    func toggleQuickLook() {
        onToggleQuickLook()
    }

    // MARK: Opening

    func openSelection() {
        let items = selectedItems()
        guard !items.isEmpty else { return NSSound.beep() }
        for item in items.prefix(12) { open(item) }
    }

    /// Images open in the editor; recordings open in the default video player.
    func open(_ item: HistoryItem) {
        let item = current(item)
        if item.isVideo {
            let url = store.savedURL(for: item) ?? store.url(for: item)
            guard FileManager.default.fileExists(atPath: url.path) else { return showMissingFile() }
            NSWorkspace.shared.open(url)
            return
        }
        let savedURL = store.savedURL(for: item)
        withCapture(of: item) { capture in
            AppRouter.shared.openEditor(capture, savedURL)
        }
    }

    func pin(_ item: HistoryItem) {
        guard !item.isVideo else { return }
        withCapture(of: item) { capture in
            AppRouter.shared.pin(capture)
        }
    }

    func showInFinder(_ item: HistoryItem) {
        guard let url = store.savedURL(for: current(item)) else { return showMissingFile() }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Copy

    func copySelection() {
        guard let first = selectedItems().first else { return NSSound.beep() }
        copy(first)
    }

    func copy(_ item: HistoryItem) {
        let item = current(item)
        if item.isVideo {
            guard let url = shareableURL(for: item) else { return showMissingFile() }
            CaptureExporter.copyFile(url)
            Toast.show("Copied", symbol: "doc.on.doc")
            return
        }
        withCapture(of: item) { capture in
            Task {
                if await CaptureExporter.copyToClipboard(capture) {
                    Toast.show("Copied", symbol: "doc.on.doc")
                } else {
                    Toast.showError(GustyError.encodingFailed)
                }
            }
        }
    }

    // MARK: Save As

    func saveAs(_ item: HistoryItem) {
        let item = current(item)
        let source = store.url(for: item)
        guard FileManager.default.fileExists(atPath: source.path) else { return showMissingFile() }
        let base = HistoryText.exportBaseName(for: item, template: Prefs.fileNameTemplate)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if item.isVideo {
            let ext = source.pathExtension.isEmpty ? "mp4" : source.pathExtension
            panel.title = "Save Recording"
            panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .movie]
            panel.nameFieldStringValue = "\(base).\(ext)"
        } else {
            let preferred = Prefs.imageFormat
            panel.title = "Save Screenshot"
            panel.allowedContentTypes = [preferred.utType] + ImageFormat.allCases.filter { $0 != preferred }.map(\.utType)
            panel.nameFieldStringValue = "\(base).\(preferred.fileExtension)"
        }
        let isVideo = item.isVideo
        let scale = item.scale
        let quality = Prefs.jpegQuality
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try Self.export(source: source, to: destination, isVideo: isVideo, scale: scale, quality: quality)
                    }.value
                    Toast.show("Saved \u{201C}\(destination.deletingPathExtension().lastPathComponent)\u{201D}", symbol: "checkmark.circle.fill")
                } catch {
                    Toast.showError(error)
                }
            }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            NSApp.activate()
            panel.begin(completionHandler: completion)
        }
    }

    /// Copies (same format) or re-encodes (different image format) a history file.
    nonisolated static func export(source: URL, to destination: URL, isVideo: Bool, scale: Double, quality: Double) throws {
        let fm = FileManager.default
        let format = imageFormat(forExtension: destination.pathExtension)
        let sameFormat = isVideo || imageFormat(forExtension: source.pathExtension) == format
        if sameFormat {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.copyItem(at: source, to: destination)
        } else {
            guard let loaded = ImageEncoder.load(source) else { throw GustyError.encodingFailed }
            try ImageEncoder.write(loaded.image, to: destination, format: format, quality: quality, scale: CGFloat(scale))
        }
    }

    nonisolated static func imageFormat(forExtension ext: String) -> ImageFormat {
        switch ext.lowercased() {
        case "jpg", "jpeg": .jpeg
        case "heic", "heif": .heic
        default: .png
        }
    }

    // MARK: Remove from history

    func deleteSelection() {
        delete(selectedItems())
    }

    /// Removes captures from history after confirming. Removal can't be undone, and for a capture
    /// that was never saved to the captures folder the history copy is the only one, so the
    /// alert says which case applies.
    func delete(_ items: [HistoryItem]) {
        guard !items.isEmpty else { return NSSound.beep() }
        let unsaved = items.filter { !savedFileExists($0) }.count
        let text = HistoryText.removalConfirmation(count: items.count, unsavedCount: unsaved)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.title
        alert.informativeText = text.message
        let remove = alert.addButton(withTitle: "Remove")
        remove.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.performDelete(items) }
        }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    private func performDelete(_ items: [HistoryItem]) {
        for item in items { store.remove(item) }
        model.selection.prune(keeping: Set(store.items.map(\.id)))
        onSelectionChanged()
        announceForAccessibility(items.count == 1 ? "Removed from history" : "Removed \(items.count) captures from history")
    }

    func confirmClearHistory() {
        let count = store.items.count
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear Capture History?"
        alert.informativeText = "This permanently removes \(count == 1 ? "1 capture" : "all \(count) captures") from GustyShot’s history on this Mac. Files you saved to your captures folder aren’t affected."
        let clear = alert.addButton(withTitle: "Clear History")
        clear.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.store.removeAll()
                self.thumbnails.removeAll()
                self.model.selection.clear()
                self.onSelectionChanged()
                announceForAccessibility("History cleared")
            }
        }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    // MARK: Drag & files

    func itemProvider(for item: HistoryItem) -> NSItemProvider {
        guard let url = shareableURL(for: current(item)) else { return NSItemProvider() }
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.deletingPathExtension().lastPathComponent
        return provider
    }

    /// A file to hand to other apps: the user's saved copy when it still exists, otherwise a
    /// clone of the private history file with a friendly name (APFS clones are instant).
    func shareableURL(for item: HistoryItem) -> URL? {
        if let saved = store.savedURL(for: item) { return saved }
        let source = store.url(for: item)
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return nil }
        let folder = CaptureExporter.historyShareDirectory(for: item.id)
        let name = HistoryText.exportBaseName(for: item, template: Prefs.fileNameTemplate)
        let destination = folder.appendingPathComponent(name).appendingPathExtension(source.pathExtension)
        if fm.fileExists(atPath: destination.path) { return destination }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: destination)
            return destination
        } catch {
            Self.log.error("Couldn't prepare a shareable copy: \(error.localizedDescription, privacy: .private)")
            return source
        }
    }

    // MARK: Helpers

    /// Decodes the full image off the main thread, then runs `body` on the main actor.
    private func withCapture(of item: HistoryItem, _ body: @escaping (Capture) -> Void) {
        let url = store.url(for: item)
        Task {
            let capture = await Task.detached(priority: .userInitiated) { () -> Capture? in
                guard let loaded = ImageEncoder.load(url) else { return nil }
                return Capture(
                    image: loaded.image,
                    scale: CGFloat(item.scale),
                    kind: item.kind,
                    date: item.date,
                    id: item.id
                )
            }.value
            guard let capture else { return self.showMissingFile() }
            body(capture)
        }
    }

    private func showMissingFile() {
        Toast.showError(GustyError.failed("That capture’s file can’t be found."))
    }
}
