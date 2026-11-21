import AppKit
import GustyCore
import SwiftUI

/// SwiftUI wrapper around `ShortcutRecorderButton`.
struct ShortcutRecorder: NSViewRepresentable {
    let action: HotkeyAction
    let combo: KeyCombo?
    var onRecord: (KeyCombo) -> Void
    var onClear: () -> Void
    var onReject: (ShortcutRejection) -> Void
    var onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        configure(button)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        configure(button)
    }

    static func dismantleNSView(_ button: ShortcutRecorderButton, coordinator: ()) {
        // Detach callbacks first: this runs during a SwiftUI update, where models mustn't publish.
        button.onRecordingChange = nil
        button.onRecord = nil
        button.onClear = nil
        button.onReject = nil
        button.cancelRecording()
    }

    private func configure(_ button: ShortcutRecorderButton) {
        button.actionTitle = action.title
        button.combo = combo
        button.onRecord = onRecord
        button.onClear = onClear
        button.onReject = onReject
        button.onRecordingChange = onRecordingChange
    }
}

/// A push button that shows a shortcut (or "Record Shortcut") and, when clicked, listens for the
/// next key combination.
///
/// Keys are read with `NSEvent.addLocalMonitorForEvents`, which only sees events sent to
/// GustyShot's own windows while it is the active app — no Input Monitoring permission involved.
/// Global hotkeys are suspended while recording so typing the current combo doesn't start a capture.
@MainActor
final class ShortcutRecorderButton: NSButton {
    var combo: KeyCombo? {
        didSet { if oldValue != combo { refreshAppearance() } }
    }
    var actionTitle = "" {
        didSet { if oldValue != actionTitle { refreshAppearance() } }
    }
    var onRecord: ((KeyCombo) -> Void)?
    var onClear: (() -> Void)?
    var onReject: ((ShortcutRejection) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private(set) var isRecording = false
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var liveTitle: String?

    /// Only one recorder listens at a time.
    private static weak var active: ShortcutRecorderButton?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        controlSize = .regular
        font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        lineBreakMode = .byTruncatingTail
        target = self
        action = #selector(clicked)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { isRecording || super.acceptsFirstResponder }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, isRecording { cancelRecording() }
        return resigned
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, isRecording { cancelRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: Recording

    @objc private func clicked() {
        if isRecording { cancelRecording() } else { startRecording() }
    }

    func startRecording() {
        guard !isRecording, let window else { return }
        if let other = Self.active, other !== self { other.cancelRecording() }
        Self.active = self

        isRecording = true
        liveTitle = nil
        window.makeFirstResponder(self)
        HotkeyCenter.shared.setSuspended(true)

        // Local monitors run on the main thread, before the event reaches any view.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let passThrough = MainActor.assumeIsolated { self?.handle(event) ?? true }
            return passThrough ? event : nil
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRecording() }
        }

        refreshAppearance()
        onRecordingChange?(true)
        announceForAccessibility("Type the new shortcut for \(actionTitle). Escape cancels, Delete removes it.")
    }

    /// Stops listening and keeps the current shortcut.
    func cancelRecording() {
        guard isRecording else { return }
        endRecording()
    }

    private func endRecording() {
        stopMonitoring()
        isRecording = false
        liveTitle = nil
        if Self.active === self { Self.active = nil }
        // Resume after any binding change has been written, so the new combo is registered.
        HotkeyCenter.shared.setSuspended(false)
        refreshAppearance()
        onRecordingChange?(false)
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    /// Handles an event while recording. Returns whether the event should continue to its target.
    private func handle(_ event: NSEvent) -> Bool {
        guard isRecording else { return true }
        switch event.type {
        case .keyDown:
            switch ShortcutRules.interpret(keyCode: event.keyCode, modifierFlags: event.modifierFlags, isRepeat: event.isARepeat) {
            case .ignore:
                return false
            case .cancel:
                cancelRecording()
                return false
            case .cancelAndPassThrough:
                cancelRecording()
                return true
            case .clear:
                stopMonitoring()
                onClear?()
                endRecording()
                announceForAccessibility("\(actionTitle) shortcut removed")
                return false
            case .reject(_, let reason):
                NSSound.beep()
                onReject?(reason)
                announceForAccessibility(reason.message)
                return false
            case .accept(let newCombo):
                stopMonitoring()
                onRecord?(newCombo)
                endRecording()
                announceForAccessibility("\(actionTitle): \(newCombo.spokenDescription)")
                return false
            }
        case .flagsChanged:
            liveTitle = ShortcutRules.liveTitle(for: event.modifierFlags)
            refreshAppearance()
            return true
        case .leftMouseDown, .rightMouseDown:
            // A click anywhere else ends recording; a click on the button itself toggles it off.
            let inside = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
            if !inside { cancelRecording() }
            return true
        default:
            return true
        }
    }

    // MARK: Appearance & accessibility

    private func refreshAppearance() {
        let text: String
        let color: NSColor
        if isRecording {
            text = liveTitle ?? "Type Shortcut…"
            color = .labelColor
            bezelColor = .controlAccentColor
        } else if let combo {
            text = combo.displayString
            color = .labelColor
            bezelColor = nil
        } else {
            text = "Record Shortcut"
            color = .secondaryLabelColor
            bezelColor = nil
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: text, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: isRecording ? NSColor.alternateSelectedControlTextColor : color,
            .paragraphStyle: paragraph,
        ])
        toolTip = isRecording
            ? "Type the new shortcut. Esc cancels, Delete removes it."
            : "Click to record a new shortcut for \(actionTitle)"
        setAccessibilityLabel("\(actionTitle) shortcut")
        setAccessibilityValue(isRecording ? "Recording" : (combo?.spokenDescription ?? "None"))
        setAccessibilityHelp(isRecording
            ? "Type the new shortcut. Escape cancels, Delete removes it."
            : "Press to record a new shortcut.")
    }
}
