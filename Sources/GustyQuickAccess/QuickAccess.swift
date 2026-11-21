import AppKit
import GustyCore

/// Floating post-capture thumbnails.
///
/// Cards stack at the bottom-left (or bottom-right, per `Prefs.quickAccessSide`) of the visible
/// frame of the screen under the pointer, newest at the bottom, at most five at a time. Each card
/// lives in its own `FloatingPanel` (non-activating, on every Space, excluded from captures).
@MainActor
public final class QuickAccess {
    public static let shared = QuickAccess()

    /// Oldest first; the last card is drawn at the bottom of the stack.
    private var cards: [QuickAccessCard] = []
    private var screen: NSScreen?
    /// The side the current stack was laid out on (kept stable while cards are showing).
    private(set) var side: QuickAccessSide = Prefs.quickAccessSide
    private var screenObserver: NSObjectProtocol?
    private var editorObserver: NSObjectProtocol?
    private var voiceOverObservation: NSKeyValueObservation?
    /// Captures handed to the editor from a card, by capture id, to bring back when it closes.
    private var awaitingEditor: [UUID: (capture: Capture, savedURL: URL?)] = [:]

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout(animated: false) }
        }
        editorObserver = NotificationCenter.default.addObserver(
            forName: .gustyEditorDidClose,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.editorDidClose(note) }
        }
        // Cards don't close on a timer while VoiceOver runs (see `QuickAccessCard`).
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor in self?.voiceOverDidChange() }
        }
    }

    /// Shows a thumbnail for a still capture. `savedURL` is the file it was saved to, if any.
    public func show(_ capture: Capture, savedURL: URL?) {
        add(QuickAccessCard(capture: capture, savedURL: savedURL, stack: self))
    }

    /// Shows a thumbnail for a finished recording. `savedURL` is its location in the save folder,
    /// or nil while it still lives at `recording.url`.
    public func show(recording: RecordingResult, savedURL: URL?) {
        add(QuickAccessCard(recording: recording, savedURL: savedURL, stack: self))
    }

    /// Opens the editor for a card's capture and remembers it, so the thumbnail comes back when
    /// the editor closes.
    func handOffToEditor(_ capture: Capture, savedURL: URL?) {
        awaitingEditor[capture.id] = (capture, savedURL)
        AppRouter.shared.openEditor(capture, savedURL)
    }

    private func editorDidClose(_ note: Notification) {
        guard let id = note.userInfo?[EditorCloseInfo.captureID] as? UUID,
              let original = awaitingEditor.removeValue(forKey: id) else { return }
        let fileURL = note.userInfo?[EditorCloseInfo.fileURL] as? URL
        let savedEdits = (note.userInfo?[EditorCloseInfo.savedEdits] as? Bool) ?? false
        // Saved edits: show what was saved. Otherwise the original, as it was.
        if savedEdits, let fileURL, let loaded = ImageEncoder.load(fileURL) {
            let edited = Capture(image: loaded.image, scale: loaded.scale, kind: .edited,
                                 date: original.capture.date, appName: original.capture.appName)
            show(edited, savedURL: fileURL)
        } else {
            show(original.capture, savedURL: original.savedURL)
        }
    }

    /// Closes every card.
    public func dismissAll() {
        let all = cards
        cards.removeAll()
        let visible = visibleFrame
        for card in all { card.dismiss(visible: visible, side: side) }
    }

    /// True while at least one card is showing (e.g. to enable a "Show Latest Capture" command).
    public var hasCards: Bool { !cards.isEmpty }

    /// Gives the newest card keyboard focus without activating GustyShot, so keyboard and
    /// VoiceOver users can reach it. Returns false when no card is showing.
    @discardableResult
    public func focusLatest() -> Bool {
        guard let newest = cards.last else { return false }
        newest.focus()
        return true
    }

    /// Moves keyboard focus from `card` to the card `offset` places newer (positive) or older.
    func focusCard(offset: Int, from card: QuickAccessCard) {
        guard let index = cards.firstIndex(where: { $0 === card }) else { return }
        let target = index + offset
        guard cards.indices.contains(target) else { return }
        cards[target].focus()
    }

    private func voiceOverDidChange() {
        let isRunning = NSWorkspace.shared.isVoiceOverEnabled
        for card in cards { card.voiceOverChanged(isRunning) }
    }

    // MARK: Stack management

    private func add(_ card: QuickAccessCard) {
        if cards.isEmpty { side = Prefs.quickAccessSide }
        screen = NSScreen.underMouse
        cards.append(card)

        // Drop the oldest cards beyond the limit or that wouldn't fit on this screen.
        let fitting = QuickAccessLayout.fittingCount(for: cards.map(\.panelSize), in: visibleFrame)
        let keep = min(QuickAccessMetrics.maxCards, fitting)
        if cards.count > keep {
            let overflow = cards.prefix(cards.count - keep)
            cards.removeFirst(cards.count - keep)
            for old in overflow { old.dismiss(visible: visibleFrame, side: side) }
        }
        layout(animated: true, appearing: card)
    }

    /// Removes one card (animated) and closes the gap.
    func remove(_ card: QuickAccessCard) {
        guard let index = cards.firstIndex(where: { $0 === card }) else {
            card.dismiss(visible: visibleFrame, side: side)
            return
        }
        cards.remove(at: index)
        card.dismiss(visible: visibleFrame, side: side)
        layout(animated: true)
    }

    private var visibleFrame: CGRect {
        if let screen, NSScreen.screens.contains(screen) { return screen.visibleFrame }
        let fallback = NSScreen.underMouse
        screen = fallback
        return fallback.visibleFrame
    }

    private func layout(animated: Bool, appearing: QuickAccessCard? = nil) {
        guard !cards.isEmpty else { return }
        let visible = visibleFrame
        let frames = QuickAccessLayout.frames(for: cards.map(\.panelSize), in: visible, side: side)
        for (card, frame) in zip(cards, frames) {
            if card === appearing {
                card.present(at: frame, visible: visible, side: side)
            } else {
                card.move(to: frame, animated: animated)
            }
        }
    }
}
