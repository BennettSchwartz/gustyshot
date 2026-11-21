import Carbon.HIToolbox
import Testing
@testable import GustyCore
@testable import GustySettings

@Suite struct StandardShortcutsTests {
    let cmdShift = UInt32(cmdKey) | UInt32(shiftKey)
    var defaults: [HotkeyAction: KeyCombo] { ShortcutRules.bindings { $0.defaultCombo } }

    @Test func applyingMapsThreeFourFive() {
        let updated = StandardShortcuts.applying(to: defaults)
        #expect(updated[.captureFullscreen] == KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: cmdShift))
        #expect(updated[.captureArea] == KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmdShift))
        #expect(updated[.recordScreen] == KeyCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: cmdShift))
        #expect(StandardShortcuts.isApplied(updated))
        #expect(!StandardShortcuts.isApplied(defaults))
        // Untouched actions keep their bindings.
        #expect(updated[.captureWindow] == defaults[.captureWindow])
        #expect(updated[.captureText] == defaults[.captureText])
    }

    @Test func applyingDisplacesWhoeverHeldACombo() {
        var bindings = defaults
        bindings[.captureWindow] = KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmdShift)
        let updated = StandardShortcuts.applying(to: bindings)
        #expect(updated[.captureWindow] == nil)
        #expect(updated[.captureArea] == KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmdShift))
        #expect(Set(updated.values).count == updated.count, "no combo bound twice")
    }

    @Test func applyingIsIdempotent() {
        let once = StandardShortcuts.applying(to: defaults)
        #expect(StandardShortcuts.applying(to: once) == once)
    }

    @Test func systemState() {
        let four = KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cmdShift)
        let unrelated = KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey))
        #expect(StandardShortcuts.systemState(enabledSystemCombos: nil) == .unknown)
        #expect(StandardShortcuts.systemState(enabledSystemCombos: [unrelated]) == .off)
        #expect(StandardShortcuts.systemState(enabledSystemCombos: [unrelated, four]) == .on)
    }

    @Test func displayList() {
        #expect(StandardShortcuts.displayList == "⇧⌘3, ⇧⌘4 and ⇧⌘5")
    }
}
