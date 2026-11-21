import AppKit
import GustyCore

/// The panel that holds one Quick Access card.
///
/// Clicking a card never takes keyboard focus from the app the user is working in (that would
/// send their next ⌘V to the card instead of their document). The card becomes key only when
/// keyboard focus is asked for explicitly — `QuickAccess.focusLatest()` or ↑/↓ from another
/// card — and then handles Esc, Return, ⌘C, ⌘S, ⌘W and Tab between its buttons.
final class QuickAccessPanel: FloatingPanel {
    weak var card: QuickAccessCard?

    /// True from an explicit focus request until the panel resigns key.
    private var acceptsKeyFocus = false

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, canBecomeKey: true)
    }

    override var canBecomeKey: Bool { acceptsKeyFocus }

    /// Makes the card key without activating GustyShot (the panel is non-activating).
    func focus() {
        acceptsKeyFocus = true
        makeKeyAndOrderFront(nil)
    }

    override func becomeKey() {
        super.becomeKey()
        card?.keyFocusChanged(true)
    }

    override func resignKey() {
        super.resignKey()
        acceptsKeyFocus = false
        card?.keyFocusChanged(false)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        guard flags.isEmpty, let card else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53:        // Esc
            card.perform(.close)
        case 36, 76:    // Return, Enter
            card.perform(card.model.defaultAction)
        case 126:       // ↑: the next older card
            card.focusNeighbour(offset: -1)
        case 125:       // ↓: the next newer card
            card.focusNeighbour(offset: 1)
        default:
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow, let card else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w":
            card.perform(.close)
        case "c":
            card.perform(.copy)
        case "s":
            // Already saved: there is nothing more to save.
            if card.model.isSaved { NSSound.beep() } else { card.perform(.save) }
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // Borderless panels have no close button; route the standard close commands to the card.
    override func cancelOperation(_ sender: Any?) { card?.perform(.close) }
    override func performClose(_ sender: Any?) { card?.perform(.close) }

    /// Edit › Copy reaches the key panel through the responder chain.
    @objc func copy(_ sender: Any?) { card?.perform(.copy) }
}
