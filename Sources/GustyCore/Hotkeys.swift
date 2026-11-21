import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut: a virtual key code plus Carbon modifier flags.
///
/// Stored with Carbon values because global hotkeys are registered with `RegisterEventHotKey`,
/// which needs no Accessibility permission (unlike event taps).
public struct KeyCombo: Codable, Hashable, Sendable {
    /// Virtual key code (`kVK_*`).
    public var keyCode: UInt32
    /// Carbon modifier mask (`cmdKey | shiftKey | optionKey | controlKey`).
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public init(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        self.init(keyCode: UInt32(keyCode), modifiers: KeyCombo.carbonModifiers(from: modifierFlags))
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    public var modifierFlags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        return f
    }

    /// True when the combo has at least one of ⌘ ⌥ ⌃ (or is a function key) — required for a usable global hotkey.
    public var isValidGlobalHotkey: Bool {
        let strong = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        return modifiers & strong != 0 || KeyCombo.functionKeyCodes.contains(keyCode)
    }

    /// True when pressing the combo in a text field types a character: ⌥ (with or without ⇧) but
    /// no ⌘ or ⌃, on a letter, digit, punctuation, keypad or Space key. On a US keyboard ⌥⇧2 types
    /// € and ⌥⇧8 types °; on a German one ⌥⇧7 is the backslash. A global hotkey on such a combo
    /// swallows that character in every app, so it makes a poor shortcut.
    public var typesCharacters: Bool {
        let commandOrControl = UInt32(cmdKey) | UInt32(controlKey)
        guard modifiers & commandOrControl == 0, modifiers & UInt32(optionKey) != 0 else { return false }
        return KeyCombo.characterKeyCodes.contains(keyCode)
    }

    /// Modifier glyphs in the HIG order: ⌃ ⌥ ⇧ ⌘.
    public var modifierSymbols: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    /// e.g. "⌥⇧⌘4". Uses the US key names; good enough for display everywhere.
    public var displayString: String { modifierSymbols + KeyCombo.keyName(for: keyCode) }

    /// Accessible description, e.g. "Option Shift Command 4".
    public var spokenDescription: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("Control") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("Option") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("Shift") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("Command") }
        parts.append(KeyCombo.keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    /// For showing the shortcut in an `NSMenuItem` (display only; the hotkey itself is global).
    public var menuKeyEquivalent: String {
        if let special = KeyCombo.menuSpecialKeys[keyCode], let scalar = UnicodeScalar(special) {
            return String(Character(scalar))
        }
        return KeyCombo.keyName(for: keyCode).lowercased()
    }

    public static let functionKeyCodes: Set<UInt32> = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4), UInt32(kVK_F5), UInt32(kVK_F6),
        UInt32(kVK_F7), UInt32(kVK_F8), UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
        UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16), UInt32(kVK_F17), UInt32(kVK_F18),
        UInt32(kVK_F19), UInt32(kVK_F20),
    ]

    /// Keys that type a character (letters, digits, punctuation, keypad, Space), by position.
    static let characterKeyCodes: Set<UInt32> = {
        let codes: [Int] = [
            kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
            kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
            kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
            kVK_ANSI_Y, kVK_ANSI_Z,
            kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7,
            kVK_ANSI_8, kVK_ANSI_9,
            kVK_ANSI_Minus, kVK_ANSI_Equal, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_Backslash,
            kVK_ANSI_Semicolon, kVK_ANSI_Quote, kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Slash, kVK_ANSI_Grave,
            kVK_ISO_Section, kVK_JIS_Yen, kVK_JIS_Underscore, kVK_JIS_KeypadComma, kVK_Space,
            kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
            kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
            kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadMinus,
            kVK_ANSI_KeypadDivide, kVK_ANSI_KeypadEquals,
        ]
        return Set(codes.map { UInt32($0) })
    }()

    private static let menuSpecialKeys: [UInt32: Int] = [
        UInt32(kVK_F1): NSF1FunctionKey, UInt32(kVK_F2): NSF2FunctionKey, UInt32(kVK_F3): NSF3FunctionKey,
        UInt32(kVK_F4): NSF4FunctionKey, UInt32(kVK_F5): NSF5FunctionKey, UInt32(kVK_F6): NSF6FunctionKey,
        UInt32(kVK_F7): NSF7FunctionKey, UInt32(kVK_F8): NSF8FunctionKey, UInt32(kVK_F9): NSF9FunctionKey,
        UInt32(kVK_F10): NSF10FunctionKey, UInt32(kVK_F11): NSF11FunctionKey, UInt32(kVK_F12): NSF12FunctionKey,
        UInt32(kVK_LeftArrow): NSLeftArrowFunctionKey, UInt32(kVK_RightArrow): NSRightArrowFunctionKey,
        UInt32(kVK_UpArrow): NSUpArrowFunctionKey, UInt32(kVK_DownArrow): NSDownArrowFunctionKey,
        UInt32(kVK_Return): 0x0D, UInt32(kVK_Tab): 0x09, UInt32(kVK_Space): 0x20,
        UInt32(kVK_Delete): 0x08, UInt32(kVK_ForwardDelete): NSDeleteFunctionKey, UInt32(kVK_Escape): 0x1B,
        UInt32(kVK_Home): NSHomeFunctionKey, UInt32(kVK_End): NSEndFunctionKey,
        UInt32(kVK_PageUp): NSPageUpFunctionKey, UInt32(kVK_PageDown): NSPageDownFunctionKey,
    ]

    private static let keyNames: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D",
        UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H",
        UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_P): "P",
        UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
        UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
        UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7",
        UInt32(kVK_ANSI_8): "8", UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=", UInt32(kVK_ANSI_LeftBracket): "[",
        UInt32(kVK_ANSI_RightBracket): "]", UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";",
        UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
        UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Grave): "`",
        UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥", UInt32(kVK_Space): "Space", UInt32(kVK_Delete): "⌫",
        UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Escape): "⎋", UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘",
        UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟", UInt32(kVK_LeftArrow): "←",
        UInt32(kVK_RightArrow): "→", UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
    ]

    public static func keyName(for keyCode: UInt32) -> String {
        keyNames[keyCode] ?? "Key \(keyCode)"
    }
}

/// Every action that can be bound to a global shortcut and/or appears in the menu bar menu.
public enum HotkeyAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case captureArea
    case captureWindow
    case captureFullscreen
    case capturePreviousArea
    case captureText
    case captureScrolling
    case selfTimer
    case recordScreen
    case pinFromClipboard
    case openHistory

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .captureArea: "Capture Area"
        case .captureWindow: "Capture Window"
        case .captureFullscreen: "Capture Full Screen"
        case .capturePreviousArea: "Capture Previous Area"
        case .captureText: "Capture Text"
        case .captureScrolling: "Capture Scrolling Area"
        case .selfTimer: "Capture Full Screen with Timer"
        case .recordScreen: "Capture & Record Options"
        case .pinFromClipboard: "Pin Clipboard Image"
        case .openHistory: "Show History"
        }
    }

    public var symbolName: String {
        switch self {
        case .captureArea: "rectangle.dashed"
        case .captureWindow: "macwindow"
        case .captureFullscreen: "display"
        case .capturePreviousArea: "arrow.counterclockwise.square"
        case .captureText: "text.viewfinder"
        case .captureScrolling: "arrow.up.and.down.text.horizontal"
        case .selfTimer: "timer"
        case .recordScreen: "camera.viewfinder"
        case .pinFromClipboard: "pin"
        case .openHistory: "clock.arrow.circlepath"
        }
    }

    /// Defaults are ⌥⇧⌘ plus a digit. They avoid the system's ⇧⌘3/4/5 and ⌃⇧⌘3/4, so nothing
    /// needs turning off in System Settings, and because they include ⌘ they never type a
    /// character. (⌥ or ⌥⇧ alone would: ⌥⇧2 is € and ⌥⇧8 is ° on a US keyboard, and ⌥⇧7 is the
    /// backslash on a German one; a global hotkey would swallow those characters everywhere.)
    public var defaultCombo: KeyCombo? {
        let optShiftCmd = UInt32(optionKey) | UInt32(shiftKey) | UInt32(cmdKey)
        switch self {
        case .captureText: return KeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: optShiftCmd)
        case .captureFullscreen: return KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: optShiftCmd)
        case .captureArea: return KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: optShiftCmd)
        case .captureWindow: return KeyCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: optShiftCmd)
        case .capturePreviousArea: return KeyCombo(keyCode: UInt32(kVK_ANSI_6), modifiers: optShiftCmd)
        case .captureScrolling: return KeyCombo(keyCode: UInt32(kVK_ANSI_7), modifiers: optShiftCmd)
        case .recordScreen: return KeyCombo(keyCode: UInt32(kVK_ANSI_8), modifiers: optShiftCmd)
        case .selfTimer, .pinFromClipboard, .openHistory: return nil
        }
    }
}
