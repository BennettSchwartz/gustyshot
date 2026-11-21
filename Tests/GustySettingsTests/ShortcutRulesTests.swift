import AppKit
import Carbon.HIToolbox
import Testing
import GustyCore
@testable import GustySettings

private let optShift = UInt32(optionKey) | UInt32(shiftKey)
private let cmdShift = UInt32(cmdKey) | UInt32(shiftKey)
private let optShiftCmd = optShift | UInt32(cmdKey)

private func combo(_ key: Int, _ modifiers: UInt32) -> KeyCombo {
    KeyCombo(keyCode: UInt32(key), modifiers: modifiers)
}

@Suite struct ShortcutValidationTests {
    @Test func acceptsCombosWithStrongModifiers() {
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_4, optShiftCmd)) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_A, UInt32(controlKey))) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_S, cmdShift)) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_K, UInt32(cmdKey) | UInt32(optionKey))) == nil)
    }

    @Test func rejectsCombosThatWouldFireWhileTyping() {
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_A, 0)) == .needsModifier)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_A, UInt32(shiftKey))) == .needsModifier)
        #expect(ShortcutRules.rejection(for: combo(kVK_Space, 0)) == .needsModifier)
    }

    @Test func functionKeysNeedNoModifier() {
        #expect(ShortcutRules.rejection(for: combo(kVK_F5, 0)) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_F13, UInt32(shiftKey))) == nil)
    }

    @Test func commandWithSingleKeyIsReservedForAppMenus() {
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_C, UInt32(cmdKey))) == .commandOnly)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_Q, UInt32(cmdKey))) == .commandOnly)
        // …but ⌘ with a function key is fine.
        #expect(ShortcutRules.rejection(for: combo(kVK_F6, UInt32(cmdKey))) == nil)
    }

    @Test func optionOnCharacterKeysTypesCharacters() {
        let option = UInt32(optionKey)
        // Dead keys (é, ü, ñ, `) and special characters (™, —, …).
        for key in [kVK_ANSI_E, kVK_ANSI_U, kVK_ANSI_N, kVK_ANSI_Grave, kVK_ANSI_2, kVK_ANSI_Semicolon] {
            #expect(ShortcutRules.rejection(for: combo(key, option)) == .typesCharacter)
        }
        // ⌥⇧ types characters too (°, —, Á).
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_9, optShift)) == .typesCharacter)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_Minus, optShift)) == .typesCharacter)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_Y, optShift)) == .typesCharacter)
    }

    @Test func optionIsFineWithCommandControlOrNonCharacterKeys() {
        let option = UInt32(optionKey)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_E, option | UInt32(cmdKey))) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_E, option | UInt32(controlKey))) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_ANSI_9, optShift | UInt32(controlKey))) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_Space, option)) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_F5, option)) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_LeftArrow, optShift)) == nil)
        #expect(ShortcutRules.rejection(for: combo(kVK_Return, option)) == nil)
    }

    @Test func defaultShortcutsCanAlwaysBeRecordedAgain() {
        for action in HotkeyAction.allCases {
            guard let combo = action.defaultCombo else { continue }
            #expect(ShortcutRules.rejection(for: combo) == nil, "\(action) default \(combo.displayString)")
        }
    }

    @Test func rejectionMessagesMentionTheFix() {
        #expect(ShortcutRejection.needsModifier.message.contains("⌘ or ⌃"))
        #expect(ShortcutRejection.commandOnly.message.contains("⌥"))
        #expect(ShortcutRejection.typesCharacter.message.contains("⌘ or ⌃"))
        #expect(ShortcutRejection.typesCharacter.message.contains("special character"))
    }
}

@Suite struct RecorderInputTests {
    @Test func escapeCancels() {
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Escape), modifierFlags: []) == .cancel)
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Escape), modifierFlags: [.command]) == .cancel)
    }

    @Test func deleteClearsOnlyWithoutModifiers() {
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Delete), modifierFlags: []) == .clear)
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ForwardDelete), modifierFlags: []) == .clear)
        let optDelete = ShortcutRules.interpret(keyCode: UInt16(kVK_Delete), modifierFlags: [.option, .shift])
        #expect(optDelete == .accept(combo(kVK_Delete, optShift)))
    }

    @Test func plainTabMovesFocus() {
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Tab), modifierFlags: []) == .cancelAndPassThrough)
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Tab), modifierFlags: [.shift]) == .cancelAndPassThrough)
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Tab), modifierFlags: [.control]) == .accept(combo(kVK_Tab, UInt32(controlKey))))
    }

    @Test func modifierKeysAndRepeatsAreIgnored() {
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Shift), modifierFlags: [.shift]) == .ignore)
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_Command), modifierFlags: [.command]) == .ignore)
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_4), modifierFlags: [.option], isRepeat: true) == .ignore)
    }

    @Test func acceptsAndRejectsCombos() {
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_4), modifierFlags: [.option, .shift, .command]) == .accept(combo(kVK_ANSI_4, optShiftCmd)))
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_4), modifierFlags: [.option, .shift]) == .reject(combo(kVK_ANSI_4, optShift), .typesCharacter))
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_4), modifierFlags: [.shift]) == .reject(combo(kVK_ANSI_4, UInt32(shiftKey)), .needsModifier))
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_V), modifierFlags: [.command]) == .reject(combo(kVK_ANSI_V, UInt32(cmdKey)), .commandOnly))
        #expect(ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_E), modifierFlags: [.option]) == .reject(combo(kVK_ANSI_E, UInt32(optionKey)), .typesCharacter))
    }

    @Test func ignoresCapsLockAndFunctionFlags() {
        let ctrlOpt = UInt32(controlKey) | UInt32(optionKey)
        let input = ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [.control, .option, .capsLock, .function])
        #expect(input == .accept(combo(kVK_ANSI_R, ctrlOpt)))
        // Caps Lock doesn't sneak an ⌥ combo past the character check.
        let typed = ShortcutRules.interpret(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [.option, .shift, .capsLock])
        #expect(typed == .reject(combo(kVK_ANSI_R, optShift), .typesCharacter))
    }

    @Test func liveTitleShowsHeldModifiers() {
        #expect(ShortcutRules.liveTitle(for: []) == nil)
        #expect(ShortcutRules.liveTitle(for: [.option, .shift]) == "⌥⇧…")
        #expect(ShortcutRules.liveTitle(for: [.command, .control]) == "⌃⌘…")
    }
}

@Suite struct ShortcutConflictTests {
    private let area = combo(kVK_ANSI_4, optShift)
    private let window = combo(kVK_ANSI_5, optShift)

    @Test func assigningAFreeComboDisplacesNothing() {
        let result = ShortcutRules.assign(combo(kVK_ANSI_9, optShift), to: .selfTimer, in: [.captureArea: area])
        #expect(result.displaced.isEmpty)
        #expect(result.bindings[.selfTimer] == combo(kVK_ANSI_9, optShift))
        #expect(result.bindings[.captureArea] == area)
    }

    @Test func assigningATakenComboUnbindsTheOtherAction() {
        let result = ShortcutRules.assign(window, to: .captureArea, in: [.captureArea: area, .captureWindow: window])
        #expect(result.displaced == [.captureWindow])
        #expect(result.bindings[.captureArea] == window)
        #expect(result.bindings[.captureWindow] == nil)
    }

    @Test func reassigningTheSameComboIsANoOp() {
        let bindings: [HotkeyAction: KeyCombo] = [.captureArea: area, .captureWindow: window]
        let result = ShortcutRules.assign(area, to: .captureArea, in: bindings)
        #expect(result.displaced.isEmpty)
        #expect(result.bindings == bindings)
    }

    @Test func displacesEveryDuplicateInStableOrder() {
        let shared = combo(kVK_ANSI_P, optShift)
        let bindings: [HotkeyAction: KeyCombo] = [.openHistory: shared, .captureText: shared, .captureArea: area]
        let result = ShortcutRules.assign(shared, to: .pinFromClipboard, in: bindings)
        #expect(result.displaced == [.captureText, .openHistory])
        #expect(result.bindings.values.filter { $0 == shared }.count == 1)
    }

    @Test func bindingsSnapshotUsesInjectedLookup() {
        let map = ShortcutRules.bindings { $0 == .captureArea ? area : nil }
        #expect(map == [.captureArea: area])
        let defaults = ShortcutRules.bindings { $0.defaultCombo }
        #expect(defaults[.captureArea] == combo(kVK_ANSI_4, optShiftCmd))
        #expect(defaults[.selfTimer] == nil)
    }

    @Test func registrationPlanSkipsInvalidAndDuplicateCombos() {
        let bindings: [HotkeyAction: KeyCombo] = [
            .captureArea: area,
            .captureWindow: area,                         // duplicate: first in allCases order wins
            .captureText: combo(kVK_ANSI_T, 0),           // would swallow typing
            .recordScreen: combo(kVK_ANSI_8, optShift),
        ]
        let plan = ShortcutRules.registrationPlan(bindings)
        #expect(plan.map(\.action) == [.captureArea, .recordScreen])
    }

    @Test func registrationPlanFollowsActionOrder() {
        let plan = ShortcutRules.registrationPlan(ShortcutRules.bindings { $0.defaultCombo })
        let order = HotkeyAction.allCases.filter { $0.defaultCombo != nil }
        #expect(plan.map(\.action) == order)
    }
}

@Suite struct SystemShortcutTests {
    @Test func screenshotCombosWarnWhenSystemStateIsUnknown() {
        #expect(ShortcutRules.systemConflict(for: combo(kVK_ANSI_4, cmdShift), enabledSystemCombos: nil) == .screenshot)
        #expect(ShortcutRules.systemConflict(for: combo(kVK_ANSI_5, cmdShift), enabledSystemCombos: nil) == .screenshot)
        #expect(ShortcutRules.systemConflict(for: combo(kVK_ANSI_3, cmdShift | UInt32(controlKey)), enabledSystemCombos: nil) == .screenshot)
        #expect(ShortcutRules.systemConflict(for: combo(kVK_ANSI_4, optShift), enabledSystemCombos: nil) == nil)
    }

    @Test func respectsTheEnabledSystemShortcuts() {
        let shiftCmd4 = combo(kVK_ANSI_4, cmdShift)
        // Turned off in System Settings: no warning.
        #expect(ShortcutRules.systemConflict(for: shiftCmd4, enabledSystemCombos: []) == nil)
        #expect(ShortcutRules.systemConflict(for: shiftCmd4, enabledSystemCombos: [shiftCmd4]) == .screenshot)
        let ctrlCmdSpace = combo(kVK_Space, UInt32(cmdKey) | UInt32(controlKey))
        #expect(ShortcutRules.systemConflict(for: ctrlCmdSpace, enabledSystemCombos: [ctrlCmdSpace]) == .other)
    }

    @Test func parsesSymbolicHotKeyDictionaries() {
        let entries: [[String: Any]] = [
            ["kHISymbolicHotKeyCode": kVK_ANSI_4, "kHISymbolicHotKeyModifiers": 768, "kHISymbolicHotKeyEnabled": true],
            ["kHISymbolicHotKeyCode": kVK_ANSI_5, "kHISymbolicHotKeyModifiers": 768, "kHISymbolicHotKeyEnabled": false],
            ["kHISymbolicHotKeyCode": 0xFFFF, "kHISymbolicHotKeyModifiers": 768, "kHISymbolicHotKeyEnabled": true],
            // Extra high bits (e.g. the fn flag) are masked away.
            ["kHISymbolicHotKeyCode": kVK_F11, "kHISymbolicHotKeyModifiers": 0x800000 | Int(cmdKey), "kHISymbolicHotKeyEnabled": true],
            ["kHISymbolicHotKeyCode": kVK_ANSI_3],
        ]
        let parsed = SystemShortcuts.parse(entries)
        #expect(parsed == [combo(kVK_ANSI_4, cmdShift), combo(kVK_F11, UInt32(cmdKey))])
    }
}

@Suite struct HotkeyIdentityTests {
    @Test func idsRoundTripForEveryAction() {
        for action in HotkeyAction.allCases {
            let id = HotkeyIdentity.id(for: action)
            #expect(id > 0)
            #expect(HotkeyIdentity.action(for: id) == action)
        }
        #expect(Set(HotkeyAction.allCases.map(HotkeyIdentity.id(for:))).count == HotkeyAction.allCases.count)
    }

    @Test func unknownIDsMapToNothing() {
        #expect(HotkeyIdentity.action(for: 0) == nil)
        #expect(HotkeyIdentity.action(for: UInt32(HotkeyAction.allCases.count + 1)) == nil)
    }

    @Test func fourCharCodePacksBigEndian() {
        #expect(HotkeyIdentity.fourCharCode("ABCD") == 0x4142_4344)
        #expect(HotkeyIdentity.signature == HotkeyIdentity.fourCharCode("GsHk"))
    }
}

@Suite struct ShortcutMessageTests {
    private let area = combo(kVK_ANSI_4, optShift)

    @Test func noMessagesForAHealthyShortcut() {
        #expect(ShortcutRules.messages(combo: area, note: nil, isRecording: false, registrationFailed: false, systemConflict: nil).isEmpty)
    }

    @Test func explainsReassignment() {
        let took = ShortcutRules.messages(combo: area, note: .tookFrom([.captureWindow]), isRecording: false, registrationFailed: false, systemConflict: nil)
        #expect(took.map(\.text) == ["Removed from “Capture Window”."])
        let moved = ShortcutRules.messages(combo: nil, note: .movedTo(.captureArea), isRecording: false, registrationFailed: false, systemConflict: nil)
        #expect(moved.map(\.text) == ["Shortcut moved to “Capture Area”."])
    }

    @Test func warnsAboutFailuresAndSystemShortcuts() {
        let failed = ShortcutRules.messages(combo: area, note: nil, isRecording: false, registrationFailed: true, systemConflict: nil)
        #expect(failed.map(\.kind) == [.failed])
        #expect(failed.first?.style == .warning)
        #expect(failed.first?.text.contains("Another app") == true)

        let screenshot = ShortcutRules.messages(combo: combo(kVK_ANSI_4, cmdShift), note: nil, isRecording: false, registrationFailed: false, systemConflict: .screenshot)
        #expect(screenshot.map(\.kind) == [.systemScreenshot])
        #expect(screenshot.first?.text.contains("Keyboard Shortcuts › Screenshots") == true)
    }

    @Test func recordingHidesStaleWarnings() {
        let messages = ShortcutRules.messages(combo: area, note: .rejected(.needsModifier), isRecording: true, registrationFailed: true, systemConflict: .other)
        #expect(messages.map(\.kind) == [.rejected])
    }

    @Test func messagesStayShort() {
        let screenshot = ShortcutRules.messages(combo: combo(kVK_ANSI_4, cmdShift), note: nil, isRecording: false, registrationFailed: true, systemConflict: .screenshot)
        let other = ShortcutRules.messages(combo: area, note: nil, isRecording: false, registrationFailed: false, systemConflict: .other)
        for message in screenshot + other {
            #expect(!message.text.contains("\u{2014}"), "\(message.text)")
            #expect(!message.text.contains("System Settings"), "\(message.text)")
        }
    }

    @Test func unboundRowsNeverWarnAboutRegistration() {
        let messages = ShortcutRules.messages(combo: nil, note: nil, isRecording: false, registrationFailed: true, systemConflict: .screenshot)
        #expect(messages.isEmpty)
    }
}
