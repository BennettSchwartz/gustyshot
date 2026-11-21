import AppKit
import Combine
import Foundation

/// One entry in the capture history.
public struct HistoryItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var date: Date
    public var kind: CaptureKind
    /// File name inside `HistoryStore.directory`.
    public var fileName: String
    public var thumbnailName: String?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var scale: Double
    public var isVideo: Bool
    /// Where the user's saved copy lives, if it was saved (may no longer exist).
    public var savedPath: String?
    public var duration: Double?

    public init(
        id: UUID,
        date: Date,
        kind: CaptureKind,
        fileName: String,
        thumbnailName: String? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        scale: Double,
        isVideo: Bool,
        savedPath: String? = nil,
        duration: Double? = nil
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.fileName = fileName
        self.thumbnailName = thumbnailName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.isVideo = isVideo
        self.savedPath = savedPath
        self.duration = duration
    }
}

/// Keeps a private copy of recent captures in the app's container
/// (`~/Library/Containers/<bundle id>/Data/Library/Application Support/GustyShot/History`).
/// Nothing leaves the Mac.
@MainActor
public final class HistoryStore: ObservableObject {
    public static let shared = HistoryStore()

    /// Newest first.
    @Published public private(set) var items: [HistoryItem] = []

    public let directory: URL
    private let indexURL: URL
    /// Items whose files are still being written by `record` (they aren't in `items` yet).
    private var pendingIDs: Set<UUID> = []
    /// Saved paths that arrived (`setSavedURL`) while their item was still pending.
    private var pendingSavedPaths: [UUID: String] = [:]

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GustyShot/History", isDirectory: true)
        self.directory = base
        self.indexURL = base.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        load()
    }

    public func url(for item: HistoryItem) -> URL { directory.appendingPathComponent(item.fileName) }

    public func thumbnailURL(for item: HistoryItem) -> URL? {
        item.thumbnailName.map { directory.appendingPathComponent($0) }
    }

    /// The user's saved copy, when it still exists *and* GustyShot may read it. Inside the
    /// sandbox every file's metadata is visible, so a plain existence check would also pass for a
    /// file whose access grant ended (a Save As destination after a relaunch, or the custom save
    /// folder before its bookmark is resolved).
    public func savedURL(for item: HistoryItem) -> URL? {
        // `isReadableFile` (access(2)) honours the sandbox, and unlike opening the file it never
        // downloads an iCloud placeholder.
        guard let p = item.savedPath, FileManager.default.isReadableFile(atPath: p) else { return nil }
        return URL(fileURLWithPath: p)
    }

    /// Loads the full-resolution capture back (for re-opening in the editor or pinning). The
    /// capture keeps the item's id, so `setSavedURL(_:forItemWithID:)` finds the item again.
    public func capture(for item: HistoryItem) -> Capture? {
        guard !item.isVideo, let loaded = ImageEncoder.load(url(for: item)) else { return nil }
        return Capture(image: loaded.image, scale: CGFloat(item.scale), kind: item.kind, date: item.date, id: item.id)
    }

    public func thumbnail(for item: HistoryItem) -> NSImage? {
        guard let u = thumbnailURL(for: item) else { return nil }
        return NSImage(contentsOf: u)
    }

    /// Records a still capture. Encoding happens off the main thread; `items` updates when done.
    public func record(_ capture: Capture, savedURL: URL?) {
        guard Prefs.historyEnabled else { return }
        let dir = directory
        pendingIDs.insert(capture.id)
        Task.detached(priority: .utility) {
            let id = capture.id
            let file = "\(id.uuidString).png"
            let thumbFile = "\(id.uuidString)-thumb.png"
            do {
                try ImageEncoder.write(capture.image, to: dir.appendingPathComponent(file), format: .png, scale: capture.scale)
                var thumbName: String?
                if let t = ImageOps.thumbnail(capture.image, maxPixel: 480) {
                    try? ImageEncoder.write(t, to: dir.appendingPathComponent(thumbFile), format: .png)
                    thumbName = thumbFile
                }
                let item = HistoryItem(
                    id: id, date: capture.date, kind: capture.kind, fileName: file, thumbnailName: thumbName,
                    pixelWidth: capture.image.width, pixelHeight: capture.image.height, scale: Double(capture.scale),
                    isVideo: false, savedPath: savedURL?.path, duration: nil
                )
                await MainActor.run { self.insert(item) }
            } catch {
                Log.core.error("History write failed: \(error.localizedDescription, privacy: .private)")
                await MainActor.run { self.recordFailed(id) }
            }
        }
    }

    /// Records a screen recording by copying the file into history.
    public func record(_ recording: RecordingResult, savedURL: URL?) {
        guard Prefs.historyEnabled else { return }
        let dir = directory
        pendingIDs.insert(recording.id)
        Task.detached(priority: .utility) {
            let id = recording.id
            let ext = recording.url.pathExtension.isEmpty ? "mp4" : recording.url.pathExtension
            let file = "\(id.uuidString).\(ext)"
            do {
                let source = savedURL ?? recording.url
                try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(file))
                var thumbName: String?
                if let frame = recording.thumbnail, let t = ImageOps.thumbnail(frame, maxPixel: 480) {
                    let thumbFile = "\(id.uuidString)-thumb.png"
                    try? ImageEncoder.write(t, to: dir.appendingPathComponent(thumbFile), format: .png)
                    thumbName = thumbFile
                }
                let item = HistoryItem(
                    id: id, date: recording.date, kind: .recording, fileName: file, thumbnailName: thumbName,
                    pixelWidth: Int(recording.pixelSize.width), pixelHeight: Int(recording.pixelSize.height), scale: 1,
                    isVideo: true, savedPath: savedURL?.path, duration: recording.duration
                )
                await MainActor.run { self.insert(item) }
            } catch {
                Log.core.error("History copy failed: \(error.localizedDescription, privacy: .private)")
                await MainActor.run { self.recordFailed(id) }
            }
        }
    }

    /// Updates the saved-file path after the user saves an item later (e.g. from Quick Access).
    /// Works even while `record` is still writing the item: the path is applied when it lands.
    public func setSavedURL(_ url: URL, forItemWithID id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else {
            if pendingIDs.contains(id) { pendingSavedPaths[id] = url.path }
            return
        }
        items[i].savedPath = url.path
        persist()
    }

    public func remove(_ item: HistoryItem) {
        deleteFiles(of: item)
        items.removeAll { $0.id == item.id }
        persist()
    }

    /// Deletes every item, plus the temporary copies GustyShot made of them for other apps.
    public func removeAll() {
        items.forEach(deleteFiles)
        items.removeAll()
        persist()
        CaptureExporter.removeHistoryShareCopies()
    }

    /// Drops items older than the retention period. The app calls it at launch, periodically and
    /// when the retention setting changes; it also runs after each insert.
    public func prune() {
        let days = Prefs.historyRetentionDays
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let old = items.filter { $0.date < cutoff }
        guard !old.isEmpty else { return }
        old.forEach(deleteFiles)
        items.removeAll { $0.date < cutoff }
        persist()
    }

    private func insert(_ item: HistoryItem) {
        var item = item
        pendingIDs.remove(item.id)
        if let path = pendingSavedPaths.removeValue(forKey: item.id) { item.savedPath = path }
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        items.sort { $0.date > $1.date }
        persist()
        prune()
    }

    private func recordFailed(_ id: UUID) {
        pendingIDs.remove(id)
        pendingSavedPaths[id] = nil
    }

    /// Deletes the item's history files and any temporary copies of it (drag file, share copy).
    private func deleteFiles(of item: HistoryItem) {
        try? FileManager.default.removeItem(at: url(for: item))
        if let t = thumbnailURL(for: item) { try? FileManager.default.removeItem(at: t) }
        CaptureExporter.removeTemporaryFiles(forCaptureID: item.id)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) else { return }
        items = decoded.filter { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.fileName).path) }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
