import AppKit
import GustyCore

/// Turns the editor's document into pixels and files, off the main thread.
///
/// Renders are cached per content snapshot, so Copy, Pin, Share, drag-out and Save after the
/// same edits reuse one render. Shortly after editing pauses, the PNG used for sharing and
/// dragging is prepared in the background. Each snapshot has at most one render and one PNG job
/// in flight; everything that needs them waits for those jobs rather than starting its own, and
/// no rendering or encoding ever runs on the main thread.
@MainActor
final class EditorExporter {
    /// The shareable PNG of one content snapshot, with its drag image and the render it came from.
    struct PreparedFile: @unchecked Sendable {
        let url: URL
        let preview: NSImage?
        let capture: Capture
    }

    private let model: EditorModel
    weak var canvas: CanvasView?

    private var cached: (content: EditorContent, capture: Capture)?
    private var inFlight: (content: EditorContent, task: Task<Capture?, Never>)?
    private var writing: (content: EditorContent, task: Task<PreparedFile?, Never>)?
    private var temporary: (content: EditorContent, url: URL, preview: NSImage?)?
    private var prewarmWork: DispatchWorkItem?

    init(model: EditorModel) {
        self.model = model
    }

    // MARK: Rendering

    /// The finished image as a capture of kind `.edited`. Never blocks the main thread.
    func renderedCapture() async -> Capture? {
        let content = model.content
        if let cached, cached.content == content { return cached.capture }
        let result = await renderTask().value
        if let result { cached = (content, result) }
        if inFlight?.content == content { inFlight = nil }
        return result
    }

    /// The detached render of the current content: the one already running, or a new one.
    /// It never touches the main actor, so it's safe to wait for synchronously.
    private func renderTask() -> Task<Capture?, Never> {
        let content = model.content
        if let inFlight, inFlight.content == content { return inFlight.task }
        if let cached, cached.content == content {
            let capture = cached.capture
            return Task.detached { capture }
        }
        let document = model.document
        let sources = canvas?.sources
        let task = Task.detached(priority: .userInitiated) { () -> Capture? in
            guard let image = AnnotationRenderer.render(document, sources: sources) else { return nil }
            return EditorExporter.editedCapture(from: document.capture, image: image)
        }
        inFlight = (content, task)
        return task
    }

    // MARK: Temporary PNG (share & drag)

    /// The shareable PNG of the current content, rendered and encoded off the main thread.
    func temporaryFile() async -> URL? {
        let content = model.content
        if let url = preparedURL(for: content) { return url }
        let file = await fileTask().value
        didPrepare(file, for: content)
        return file?.url
    }

    /// For the one API that needs a file right now: starting a drag (a dragged file URL has to
    /// exist when the drag begins, and file promises can't be dropped into browsers or Electron
    /// apps). Normally the file was prepared on hover; if not, this waits for the background job
    /// — already running since hover — instead of rendering and encoding again on the main thread.
    func temporaryFileNow() -> URL? {
        let content = model.content
        if let url = preparedURL(for: content) { return url }
        let file = Self.wait(for: fileTask())
        didPrepare(file, for: content)
        return file?.url
    }

    var dragPreview: NSImage? {
        temporary?.content == model.content ? temporary?.preview : nil
    }

    /// Prepares the shareable PNG in the background (debounced after edits).
    func scheduleTemporaryFile(after delay: TimeInterval = 1.0) {
        prewarmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.prepareTemporaryFile() }
        }
        prewarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func prepareTemporaryFile() {
        let content = model.content
        if preparedURL(for: content) != nil { return }
        let task = fileTask()
        Task { [weak self] in
            let file = await task.value
            self?.didPrepare(file, for: content)
        }
    }

    private func preparedURL(for content: EditorContent) -> URL? {
        guard let temporary, temporary.content == content, FileManager.default.fileExists(atPath: temporary.url.path) else { return nil }
        return temporary.url
    }

    /// The detached render-and-encode job for the current content: the running one, or a new one
    /// that reuses the cached or in-flight render.
    private func fileTask() -> Task<PreparedFile?, Never> {
        let content = model.content
        if let writing, writing.content == content { return writing.task }
        let render = renderTask()
        let task = Task.detached(priority: .userInitiated) { () -> PreparedFile? in
            guard let capture = await render.value else { return nil }
            do {
                let url = try CaptureExporter.temporaryFile(for: capture)
                return PreparedFile(url: url, preview: EditorExporter.preview(for: capture.image), capture: capture)
            } catch {
                Log.make("annotate").error("Temporary image file failed: \(error.localizedDescription, privacy: .private)")
                return nil
            }
        }
        writing = (content, task)
        return task
    }

    private func didPrepare(_ file: PreparedFile?, for content: EditorContent) {
        if writing?.content == content { writing = nil }
        if inFlight?.content == content { inFlight = nil }
        guard let file else { return }
        if cached?.content != content { cached = (content, file.capture) }
        guard model.content == content, temporary?.content != content else { return }
        if let old = temporary, old.url != file.url {
            try? FileManager.default.removeItem(at: old.url.deletingLastPathComponent())
        }
        temporary = (content, file.url, file.preview)
    }

    /// Called when the window closes: stops the pending background preparation and forgets the
    /// prepared file. The file itself stays, because a drop target may still be reading it;
    /// `CaptureExporter.cleanTemporaryFiles` removes old temporary files later.
    func discardTemporaryFiles() {
        prewarmWork?.cancel()
        temporary = nil
    }

    /// Blocks the calling thread until `task` finishes. Only for the detached jobs above, which
    /// never need the main actor, so waiting on the main thread can't deadlock.
    private nonisolated static func wait<T: Sendable>(for task: Task<T, Never>) -> T {
        let box = WaitBox<T>()
        Task.detached(priority: .userInitiated) {
            box.value = await task.value
            box.done.signal()
        }
        box.done.wait()
        return box.value!
    }

    /// The finished capture (kind `.edited`). When cropping or a backdrop changed the size, the
    /// original on-screen rect no longer describes it, so it's dropped (a pin then centres itself).
    nonisolated static func editedCapture(from original: Capture, image: CGImage) -> Capture {
        var edited = original.replacingImage(image, kind: .edited)
        if image.width != original.image.width || image.height != original.image.height {
            edited.sourceRect = nil
        }
        return edited
    }

    /// The History entry for a save. It carries the editor window's own `id`, so saving again
    /// replaces that entry instead of adding another, and the time of the save as its `date`, so
    /// it's listed (and kept) as a new item rather than filed under the original capture's day.
    nonisolated static func historyCapture(from rendered: Capture, id: UUID, date: Date) -> Capture {
        Capture(image: rendered.image, scale: rendered.scale, kind: .edited, date: date,
                sourceRect: rendered.sourceRect, appName: rendered.appName, id: id)
    }

    nonisolated static func preview(for image: CGImage) -> NSImage? {
        guard let thumb = ImageOps.thumbnail(image, maxPixel: 320) else { return nil }
        let longest = CGFloat(max(thumb.width, thumb.height))
        let k = min(1, 160 / max(longest, 1))
        return NSImage(cgImage: thumb, size: NSSize(width: CGFloat(thumb.width) * k, height: CGFloat(thumb.height) * k))
    }

    // MARK: Clipboard

    /// Copies the finished image as PNG + TIFF (encoded off the main thread). Returns whether the
    /// clipboard was written.
    func copyToClipboard() async -> Bool {
        guard let capture = await renderedCapture() else { return false }
        return await CaptureExporter.copyToClipboard(capture)
    }

    // MARK: Saving

    /// Overwrites `url` (keeping its format) or, when nil, saves a new file using the user's
    /// format, naming template and folder. Returns the written URL and the capture that was saved.
    func save(overwriting url: URL?) async throws -> (url: URL, capture: Capture) {
        guard let capture = await renderedCapture() else { throw GustyError.encodingFailed }
        let written = try await Task.detached(priority: .userInitiated) { () -> URL in
            if let url {
                try CaptureExporter.overwrite(url, with: capture)
                return url
            }
            return try CaptureExporter.save(capture)
        }.value
        return (written, capture)
    }

    /// Writes to a user-chosen location in a specific format ("Save As…").
    func save(to url: URL, format: ImageFormat) async throws -> Capture {
        guard let capture = await renderedCapture() else { throw GustyError.encodingFailed }
        try await Task.detached(priority: .userInitiated) {
            try ImageEncoder.write(capture.image, to: url, format: format, quality: Prefs.jpegQuality, scale: capture.scale)
        }.value
        return capture
    }
}

private final class WaitBox<T>: @unchecked Sendable {
    var value: T?
    let done = DispatchSemaphore(value: 0)
}
