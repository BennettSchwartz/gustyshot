import AppKit

/// Saving, temporary files and the clipboard — the single place that turns captures into files.
public enum CaptureExporter {
    /// Saves using the user's format, file-name template and folder. Returns the written file.
    ///
    /// Safe to call from several tasks at once: the file name is claimed with an exclusive create
    /// after encoding, so two captures taken in the same second get "Name.png" and "Name 2.png"
    /// instead of one overwriting the other.
    @discardableResult
    public static func save(_ capture: Capture, in folder: URL? = nil) throws -> URL {
        let format = Prefs.imageFormat
        let dir = folder ?? SaveLocation.currentFolder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = FileNamer.baseName(template: Prefs.fileNameTemplate, date: capture.date, kind: capture.kind, appName: capture.appName)
        let data = try ImageEncoder.encode(capture.image, format: format, quality: Prefs.jpegQuality, scale: capture.scale)
        return try writeNewFile(data, in: dir, baseName: base, fileExtension: format.fileExtension)
    }

    /// Writes `data` to `folder/baseName.ext`, or `baseName 2.ext`, `baseName 3.ext`… when that
    /// name is taken. Each name is claimed with an exclusive create (`O_EXCL`), so concurrent
    /// writers can never pick the same name and replace each other's file.
    public static func writeNewFile(_ data: Data, in folder: URL, baseName: String, fileExtension: String) throws -> URL {
        let fm = FileManager.default
        var index = 1
        while true {
            let name = index == 1 ? baseName : "\(baseName) \(index)"
            let url = folder.appendingPathComponent(name).appendingPathExtension(fileExtension)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // Taken (possibly just now, by a save running in parallel): try the next name.
                guard index < 10_000 else { throw error }
                index += 1
            } catch {
                // The exclusive create succeeded, so a partial file left by a failed write is ours.
                try? fm.removeItem(at: url)
                throw error
            }
        }
    }

    /// Overwrites an existing file in place, keeping its format (from its extension).
    public static func overwrite(_ url: URL, with capture: Capture) throws {
        let ext = url.pathExtension.lowercased()
        let format: ImageFormat = ["jpg", "jpeg"].contains(ext) ? .jpeg : (ext == "heic" ? .heic : .png)
        try ImageEncoder.write(capture.image, to: url, format: format, quality: Prefs.jpegQuality, scale: capture.scale)
    }

    /// Writes the capture (PNG unless `format` says otherwise) to a private temporary folder — for
    /// drag-and-drop, sharing and Quick Look. A file already written for this capture is reused.
    public static func temporaryFile(for capture: Capture, format: ImageFormat = .png) throws -> URL {
        let dir = temporaryDirectory().appendingPathComponent(capture.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = FileNamer.baseName(template: Prefs.fileNameTemplate, date: capture.date, kind: capture.kind, appName: capture.appName)
        let url = dir.appendingPathComponent(base).appendingPathExtension(format.fileExtension)
        if !FileManager.default.fileExists(atPath: url.path) {
            try ImageEncoder.write(capture.image, to: url, format: format, quality: Prefs.jpegQuality, scale: capture.scale)
        }
        return url
    }

    /// Moves a finished recording from its temporary location into the save folder.
    public static func moveRecordingToSaveFolder(_ url: URL, date: Date) throws -> URL {
        let dir = SaveLocation.currentFolder()
        let base = FileNamer.baseName(template: Prefs.fileNameTemplate, date: date, kind: .recording)
        let dest = FileNamer.uniqueURL(in: dir, baseName: base, fileExtension: url.pathExtension.isEmpty ? "mp4" : url.pathExtension)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }

    /// Copies a finished recording into the save folder and returns the copy, leaving the original
    /// where it is. Quick Access saves this way after it has handed the original out (dragged into
    /// an app or copied), so a drop target or a paste still finds it. On the same APFS volume the
    /// copy is a clone and takes no time or space; the temporary-file sweep removes the original.
    public static func copyRecordingToSaveFolder(_ url: URL, date: Date) throws -> URL {
        let dir = SaveLocation.currentFolder()
        let base = FileNamer.baseName(template: Prefs.fileNameTemplate, date: date, kind: .recording)
        let dest = FileNamer.uniqueURL(in: dir, baseName: base, fileExtension: url.pathExtension.isEmpty ? "mp4" : url.pathExtension)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    public static func temporaryDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GustyShot", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Deletes temporary files older than `age` (a day by default), except the ones in `kept`, such
    /// as a recording whose thumbnail is still waiting to save it. The app calls this at launch and
    /// periodically while it runs.
    public static func cleanTemporaryFiles(olderThan age: TimeInterval = 86_400, keeping kept: Set<URL> = [],
                                           in directory: URL = temporaryDirectory()) {
        let fm = FileManager.default
        let keptPaths = Set(kept.map(\.standardizedFileURL.path))
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where !keptPaths.contains(item.standardizedFileURL.path) {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(date) > age { try? fm.removeItem(at: item) }
        }
    }

    /// The folder holding the friendly-named copy of a history item that History hands to other
    /// apps (drag, copy, share).
    public static func historyShareDirectory(for id: UUID) -> URL {
        temporaryDirectory().appendingPathComponent("History-\(id.uuidString)", isDirectory: true)
    }

    /// Deletes the temporary copies made for one capture: its drag-and-drop file (see
    /// `temporaryFile(for:)`) and its History share copy. Called when it leaves history.
    public static func removeTemporaryFiles(forCaptureID id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: temporaryDirectory().appendingPathComponent(id.uuidString, isDirectory: true))
        try? fm.removeItem(at: historyShareDirectory(for: id))
    }

    /// Deletes every History share copy (for "Clear History").
    public static func removeHistoryShareCopies() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: temporaryDirectory(), includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("History-") {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: Clipboard

    /// Puts the image on the clipboard as PNG + TIFF, sized in points so it pastes at the right size.
    /// Encodes on the main actor; prefer the `async` variant for large captures.
    @MainActor
    public static func copyToClipboard(_ capture: Capture) {
        copyToClipboard(image: capture.image, scale: capture.scale)
    }

    /// Same content as `copyToClipboard(_:)`, but encodes off the main actor so large captures
    /// don't block the UI; only the pasteboard write happens on the main actor. Returns whether
    /// the clipboard was written.
    @MainActor
    @discardableResult
    public static func copyToClipboard(_ capture: Capture) async -> Bool {
        let data = await Task.detached(priority: .userInitiated) { ClipboardImage(capture) }.value
        return data.write(to: .general)
    }

    @MainActor
    public static func copyToClipboard(image: CGImage, scale: CGFloat) {
        ClipboardImage(image: image, scale: scale).write(to: .general)
    }

    /// Copies a file (e.g. a recording) so it can be pasted into Finder, Mail, Messages, etc.
    @MainActor
    public static func copyFile(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }

    @MainActor
    public static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Reads an image from the clipboard (for "Pin Clipboard Image"), assuming 1x unless the
    /// image carries DPI metadata.
    @MainActor
    public static func imageFromClipboard() -> Capture? {
        let pb = NSPasteboard.general
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: type),
               let src = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                var scale: CGFloat = 1
                if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                   let dpi = props[kCGImagePropertyDPIWidth] as? Double, dpi > 72 {
                    scale = CGFloat((dpi / 72).rounded())
                }
                return Capture(image: image, scale: scale, kind: .pasted)
            }
        }
        if let url = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first,
           let loaded = ImageEncoder.load(url) {
            return Capture(image: loaded.image, scale: loaded.scale, kind: .pasted)
        }
        return nil
    }
}

/// An image encoded for the clipboard: PNG plus a TIFF sized in points, so it pastes at its real
/// size. Encoding a large capture takes a while, so build this off the main actor and `write` it
/// on the main actor.
public struct ClipboardImage: Sendable {
    public var png: Data?
    public var tiff: Data?

    public init(image: CGImage, scale: CGFloat) {
        let scale = max(scale, 1)
        png = try? ImageEncoder.encode(image, format: .png, scale: scale)
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        tiff = rep.tiffRepresentation
    }

    public init(_ capture: Capture) {
        self.init(image: capture.image, scale: capture.scale)
    }

    /// Replaces the pasteboard's contents. Returns false (leaving the pasteboard alone) when
    /// neither representation could be encoded.
    @MainActor
    @discardableResult
    public func write(to pasteboard: NSPasteboard = .general) -> Bool {
        guard png != nil || tiff != nil else { return false }
        let item = NSPasteboardItem()
        if let png { item.setData(png, forType: .png) }
        if let tiff { item.setData(tiff, forType: .tiff) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
