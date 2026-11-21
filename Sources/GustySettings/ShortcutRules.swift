import AppKit
import Carbon.HIToolbox
import GustyCore

/// Why a recorded key combination can't be used as a global shortcut.
enum ShortcutRejection: Equatable, Sendable {
    /// No ⌘, ⌥ or ⌃ (and not a function key): it would fire while typing.
    case needsModifier
    /// ⌘ plus a single key belongs to app menus (Copy, Paste, Quit…). Taking it globally would break them.
    case commandOnly
    /// ⌥ or ⌥⇧ (without ⌘ or ⌃) on a letter, number or symbol key types a character — é, ü, ñ, —, °.
    /// Taking it globally would stop the user typing that character in every app.
    case typesCharacter

    var message: String {
        switch self {
        case .needsModifier: "Include ⌘ or ⌃."
        case .commandOnly: "⌘ with a single key is used by app menus. Add ⌥, ⌃ or ⇧."
        case .typesCharacter: "⌥ with a letter, number or symbol types a special character. Add ⌘ or ⌃."
        }
    }
}

/// What a key press means while a shortcut recorder is listening.
enum RecorderInput: Equatable, Sendable {
    /// A bare modifier key or a key repeat: keep listening.
    case ignore
    /// Esc: stop recording and keep the old shortcut.
    case cancel
    /// Plain Tab / ⇧Tab: stop recording and let the key move keyboard focus.
    case cancelAndPassThrough
    /// Delete or Forward Delete without modifiers: remove the shortcut.
    case clear
    case reject(KeyCombo, ShortcutRejection)
    case accept(KeyCombo)
}

/// A macOS system shortcut that overlaps a GustyShot shortcut.
enum SystemShortcutConflict: Equatable, Sendable {
    /// One of the macOS Screenshot shortcuts (⇧⌘3, ⇧⌘4, ⇧⌘5 and their ⌃ "copy" variants).
    case screenshot
    /// Another enabled shortcut from System Settings › Keyboard › Keyboard Shortcuts.
    case other
}

/// The result of giving `combo` to an action: the new bindings plus every action that lost it.
struct ShortcutAssignment: Equatable, Sendable {
    var bindings: [HotkeyAction: KeyCombo]
    /// Actions that had the same combo and are now unbound, in `HotkeyAction.allCases` order.
    var displaced: [HotkeyAction]
}

/// One hotkey to hand to `RegisterEventHotKey`.
struct PlannedHotkey: Equatable, Sendable {
    var action: HotkeyAction
    var combo: KeyCombo
}

/// Pure rules for global shortcuts — validation, key interpretation, conflict resolution.
/// Nothing here touches `UserDefaults`, Carbon registration or UI, so it is fully unit-testable.
enum ShortcutRules {
    private static let cmd = UInt32(cmdKey)
    private static let shift = UInt32(shiftKey)
    private static let option = UInt32(optionKey)
    private static let control = UInt32(controlKey)
    static let relevantModifiers = cmd | shift | option | control

    // MARK: Validation

    /// `nil` when `combo` is acceptable as a global shortcut.
    static func rejection(for combo: KeyCombo) -> ShortcutRejection? {
        guard combo.isValidGlobalHotkey else { return .needsModifier }
        let modifiers = combo.modifiers & relevantModifiers
        if modifiers == cmd, !KeyCombo.functionKeyCodes.contains(combo.keyCode) {
            return .commandOnly
        }
        if modifiers & (cmd | control) == 0, modifiers & option != 0,
           characterKeyCodes.contains(combo.keyCode) {
            return .typesCharacter
        }
        return nil
    }

    /// Keys that type a letter, number or symbol, so ⌥ / ⌥⇧ on them types a special character or
    /// starts an accent (dead key). Space, arrows, Return, Delete, keypad and function keys don't.
    static let characterKeyCodes: Set<UInt32> = Set([
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
        kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
        kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
        kVK_ANSI_Y, kVK_ANSI_Z,
        kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7,
        kVK_ANSI_8, kVK_ANSI_9,
        kVK_ANSI_Minus, kVK_ANSI_Equal, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_Backslash,
        kVK_ANSI_Semicolon, kVK_ANSI_Quote, kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Slash, kVK_ANSI_Grave,
        kVK_ISO_Section, kVK_JIS_Yen, kVK_JIS_Underscore,
    ].map(UInt32.init))

    // MARK: Recorder input

    static let modifierKeyCodes: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function,
    ]

    /// Interprets a key-down while recording.
    static func interpret(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags, isRepeat: Bool = false) -> RecorderInput {
        let code = Int(keyCode)
        if isRepeat || modifierKeyCodes.contains(code) { return .ignore }
        let flags = modifierFlags.intersection([.command, .option, .control, .shift])
        switch code {
        case kVK_Escape:
            return .cancel
        case kVK_Tab where flags.subtracting(.shift).isEmpty:
            return .cancelAndPassThrough
        case kVK_Delete where flags.isEmpty, kVK_ForwardDelete where flags.isEmpty:
            return .clear
        default:
            let combo = KeyCombo(keyCode: keyCode, modifierFlags: flags)
            if let reason = rejection(for: combo) { return .reject(combo, reason) }
            return .accept(combo)
        }
    }

    /// Recorder title while modifiers are held, e.g. "⌥⇧…".
    static func liveTitle(for flags: NSEvent.ModifierFlags) -> String? {
        let mask = KeyCombo.carbonModifiers(from: flags)
        guard mask != 0 else { return nil }
        return KeyCombo(keyCode: 0, modifiers: mask).modifierSymbols + "…"
    }

    // MARK: Bindings & conflicts

    /// Snapshot of every bound action, read through `lookup` (inject `Prefs.hotkey(for:)` in the app).
    static func bindings(lookup: (HotkeyAction) -> KeyCombo?) -> [HotkeyAction: KeyCombo] {
        var map: [HotkeyAction: KeyCombo] = [:]
        for action in HotkeyAction.allCases {
            if let combo = lookup(action) { map[action] = combo }
        }
        return map
    }

    /// Gives `combo` to `action`, unbinding any other action that had it.
    static func assign(_ combo: KeyCombo, to action: HotkeyAction, in bindings: [HotkeyAction: KeyCombo]) -> ShortcutAssignment {
        let displaced = HotkeyAction.allCases.filter { $0 != action && bindings[$0] == combo }
        var updated = bindings
        for other in displaced { updated[other] = nil }
        updated[action] = combo
        return ShortcutAssignment(bindings: updated, displaced: displaced)
    }

    /// The hotkeys to register, in a stable order. Combos that would swallow ordinary typing are
    /// skipped (they can only come from hand-edited preferences), and if two actions share a combo
    /// only the first keeps it — Carbon allows one registration per combo per process.
    static func registrationPlan(_ bindings: [HotkeyAction: KeyCombo]) -> [PlannedHotkey] {
        var seen = Set<KeyCombo>()
        var plan: [PlannedHotkey] = []
        for action in HotkeyAction.allCases {
            guard let combo = bindings[action], combo.isValidGlobalHotkey else { continue }
            let normalized = KeyCombo(keyCode: combo.keyCode, modifiers: combo.modifiers & relevantModifiers)
            guard seen.insert(normalized).inserted else { continue }
            plan.append(PlannedHotkey(action: action, combo: normalized))
        }
        return plan
    }

    // MARK: System shortcuts

    /// The macOS Screenshot shortcuts (System Settings › Keyboard › Keyboard Shortcuts › Screenshots).
    static let screenshotCombos: Set<KeyCombo> = [
        KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: cmd | shift),
        KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmd | shift),
        KeyCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: cmd | shift),
        KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: cmd | shift | control),
        KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmd | shift | control),
    ]

    /// Whether macOS itself uses `combo`. `enabledSystemCombos` is the set of enabled system
    /// shortcuts, or `nil` when it couldn't be read — then the Screenshot shortcuts are assumed on.
    static func systemConflict(for combo: KeyCombo, enabledSystemCombos: Set<KeyCombo>?) -> SystemShortcutConflict? {
        let normalized = KeyCombo(keyCode: combo.keyCode, modifiers: combo.modifiers & relevantModifiers)
        guard let enabled = enabledSystemCombos else {
            return screenshotCombos.contains(normalized) ? .screenshot : nil
        }
        guard enabled.contains(normalized) else { return nil }
        return screenshotCombos.contains(normalized) ? .screenshot : .other
    }
}

/// Carbon hotkey identity: a four-character signature plus a stable per-action number.
enum HotkeyIdentity {
    static let signature: OSType = fourCharCode("GsHk")

    static func fourCharCode(_ string: String) -> OSType {
        string.utf8.prefix(4).reduce(OSType(0)) { ($0 << 8) | OSType($1) }
    }

    /// The ID of the ⌃⌘⎋ stop-recording shortcut, well clear of the action IDs.
    static let stopRecordingID: UInt32 = 0x5354_4F50

    /// 1-based index in `HotkeyAction.allCases` (0 is never used, so an empty ID can't match).
    static func id(for action: HotkeyAction) -> UInt32 {
        UInt32((HotkeyAction.allCases.firstIndex(of: action) ?? 0) + 1)
    }

    static func action(for id: UInt32) -> HotkeyAction? {
        let index = Int(id) - 1
        let all = HotkeyAction.allCases
        return all.indices.contains(index) ? all[index] : nil
    }
}

/// Reads the shortcuts macOS has registered system-wide (Mission Control, Spotlight, Screenshots…)
/// with the public `CopySymbolicHotKeys` API. Needs no permission.
enum SystemShortcuts {
    static func enabledCombos() -> Set<KeyCombo>? {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]] else { return nil }
        // An empty list means the system's shortcuts couldn't be read (macOS always defines some),
        // so report "unknown" rather than "no conflicts".
        let combos = parse(entries)
        return combos.isEmpty ? nil : combos
    }

    /// Pure parser for `CopySymbolicHotKeys` dictionaries (modifiers are Carbon flags).
    static func parse(_ entries: [[String: Any]]) -> Set<KeyCombo> {
        var result = Set<KeyCombo>()
        for entry in entries {
            guard let enabled = entry[kHISymbolicHotKeyEnabled as String] as? Bool, enabled,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int, code >= 0, code < 0xFFFF,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { continue }
            let mask = UInt32(truncatingIfNeeded: modifiers) & ShortcutRules.relevantModifiers
            result.insert(KeyCombo(keyCode: UInt32(code), modifiers: mask))
        }
        return result
    }
}
