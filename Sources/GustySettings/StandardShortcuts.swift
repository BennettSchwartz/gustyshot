import AppKit
import Carbon.HIToolbox
import GustyCore

/// Taking over the familiar ⇧⌘3 / ⇧⌘4 / ⇧⌘5 from the built-in Screenshot tool.
///
/// macOS handles its own Screenshot shortcuts before any app sees them, so GustyShot can only
/// answer them once the user turns the system ones off (System Settings › Keyboard › Keyboard
/// Shortcuts › Screenshots). A sandboxed app can't change that setting itself, so we detect it,
/// explain it, and link to the right pane.
enum StandardShortcuts {
    private static let cmdShift = UInt32(cmdKey) | UInt32(shiftKey)

    /// ⇧⌘3 full screen, ⇧⌘4 area (Space switches to a window, like macOS), ⇧⌘5 recording.
    static let assignments: [(action: HotkeyAction, combo: KeyCombo)] = [
        (.captureFullscreen, KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: cmdShift)),
        (.captureArea, KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmdShift)),
        (.recordScreen, KeyCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: cmdShift)),
    ]

    static var combos: [KeyCombo] { assignments.map(\.combo) }

    /// The bindings after taking the standard shortcuts (anything that held one of them loses it).
    static func applying(to bindings: [HotkeyAction: KeyCombo]) -> [HotkeyAction: KeyCombo] {
        assignments.reduce(bindings) { ShortcutRules.assign($1.combo, to: $1.action, in: $0).bindings }
    }

    static func isApplied(_ bindings: [HotkeyAction: KeyCombo]) -> Bool {
        assignments.allSatisfy { bindings[$0.action] == $0.combo }
    }

    /// Whether macOS still answers any of ⇧⌘3/4/5, given the enabled system shortcuts
    /// (`nil` when they couldn't be read).
    static func systemState(enabledSystemCombos: Set<KeyCombo>?) -> SystemScreenshotShortcuts.State {
        guard let enabled = enabledSystemCombos else { return .unknown }
        return combos.contains(where: enabled.contains) ? .on : .off
    }

    @MainActor
    static func apply(announce: Bool = true) {
        let current = ShortcutRules.bindings { Prefs.hotkey(for: $0) }
        let updated = applying(to: current)
        for action in HotkeyAction.allCases where updated[action] != current[action] {
            Prefs.setHotkey(updated[action], for: action)
        }
        if announce { announceForAccessibility("GustyShot now uses Shift Command 3, 4 and 5") }
    }

    /// "⇧⌘3, ⇧⌘4 and ⇧⌘5"
    static var displayList: String {
        let names = combos.map(\.displayString)
        return names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }
}

/// Live state of macOS's own Screenshot shortcuts. Polls while a window that shows it is open,
/// because macOS posts no notification when the user flips them in System Settings.
@MainActor
final class SystemScreenshotShortcuts: ObservableObject {
    enum State: Equatable, Sendable {
        /// macOS still answers at least one of ⇧⌘3/4/5.
        case on
        /// All three are free for GustyShot.
        case off
        /// The setting couldn't be read (e.g. the sandbox refused); assume the user may need to check.
        case unknown
    }

    @Published private(set) var state: State
    private var timer: Timer?

    init() { state = StandardShortcuts.systemState(enabledSystemCombos: SystemShortcuts.enabledCombos()) }

    func refresh() {
        let fresh = StandardShortcuts.systemState(enabledSystemCombos: SystemShortcuts.enabledCombos())
        guard fresh != state else { return }
        state = fresh
        if fresh == .off { announceForAccessibility("The macOS Screenshot shortcuts are off") }
    }

    func setMonitoring(_ on: Bool) {
        if on {
            refresh()
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    func openKeyboardSettings() { SystemSettingsLink.open(SystemSettingsLink.keyboardShortcuts) }
}
