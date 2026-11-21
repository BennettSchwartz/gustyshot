import AppKit

/// The in-place text field for text annotations. It lives inside the canvas's markup view, so it
/// zooms with the image and lines up exactly with the rendered text (same font, padding and box).
@MainActor
final class InlineTextEditor: NSTextView, NSTextViewDelegate {
    /// Called with the full text after every edit.
    var onChange: ((String) -> Void)?
    /// Called when Esc ends editing; the text is kept (⌘Z undoes it). ⌘Return is handled by the
    /// editor window.
    var onCommit: (() -> Void)?

    // Both have defaults (and the manager is lazy) because `NSTextView.init(frame:)` re-enters
    // through `init(frame:textContainer:)` below, which initializes stored properties again.
    private var style = AnnotationStyle()
    /// Typing has its own undo history so ⌘Z while typing doesn't undo canvas edits.
    private lazy var typingUndoManager = UndoManager()

    init(annotation: Annotation) {
        // Builds the text system, then calls `init(frame:textContainer:)` on self.
        super.init(frame: CGRect(origin: annotation.rect.origin, size: TextLayout.boxSize(text: annotation.text, fontSize: CGFloat(annotation.style.fontSize))))
        style = annotation.style
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isFieldEditor = false
        drawsBackground = false
        usesFindBar = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainer?.widthTracksTextView = false
        textContainer?.heightTracksTextView = false
        textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.lineFragmentPadding = 0
        focusRingType = .none
        string = annotation.text
        applyStyle()
        delegate = self
        setAccessibilityLabel("Text annotation")
        setAccessibilityHelp("Type your text. Press Escape or Command-Return to finish.")
    }

    /// NSTextView's designated initializer. Without this override, `super.init(frame:)` above
    /// would trap ("unimplemented initializer") the moment the Text tool is used.
    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var undoManager: UndoManager? { typingUndoManager }
    override var isFlipped: Bool { true }

    /// Picks up style changes made from the style bar while typing.
    func sync(with annotation: Annotation?) {
        guard let annotation else { return }
        let moved = frame.origin != annotation.rect.origin
        if annotation.style != style || moved {
            style = annotation.style
            setFrameOrigin(annotation.rect.origin)
            applyStyle()
        }
    }

    private func applyStyle() {
        let fontSize = CGFloat(style.fontSize)
        let pad = TextLayout.padding(fontSize: fontSize)
        textContainerInset = NSSize(width: pad.width, height: pad.height)
        let font = TextLayout.font(size: fontSize)
        let color = (style.filled ? style.color.withAlpha(1).contrasting : style.color).nsColor
        self.font = font
        textColor = color
        insertionPointColor = color
        typingAttributes = [.font: font, .foregroundColor: color]
        if let storage = textStorage, storage.length > 0 {
            storage.setAttributes([.font: font, .foregroundColor: color], range: NSRange(location: 0, length: storage.length))
        }
        resizeToFit()
    }

    private func resizeToFit() {
        setFrameSize(TextLayout.boxSize(text: string, fontSize: CGFloat(style.fontSize)))
        scrollRangeToVisible(selectedRange())
    }

    func textDidChange(_ notification: Notification) {
        resizeToFit()
        onChange?(string)
    }

    /// Esc leaves the text box and keeps what was typed (it is never thrown away without undo).
    override func cancelOperation(_ sender: Any?) {
        onCommit?()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCommit?()
            return true
        }
        return false
    }
}
