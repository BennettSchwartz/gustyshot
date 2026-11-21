import Testing
@testable import GustyCapture

/// The frozen picker shows no hints on screen; VoiceOver help is the only place its keys are named.
@MainActor
@Suite struct FrozenPickerHelpTests {
    private let cases: [(CaptureSelection.Mode, Bool)] = [
        (.area, false), (.window, true), (.areaOrWindow, false), (.areaOrWindow, true),
    ]

    @Test func everyModeNamesItsKeys() {
        for (mode, windowMode) in cases {
            let help = FrozenPickerSession.spokenHelp(mode: mode, windowMode: windowMode)
            #expect(help.contains("Escape"), "\(help)")
            #expect(help.contains("Return"), "\(help)")
            #expect(!help.contains("\u{2014}"), "\(help)")
        }
    }

    @Test func areaOrWindowExplainsSpace() {
        #expect(FrozenPickerSession.spokenHelp(mode: .areaOrWindow, windowMode: false).contains("Space switches to window"))
        #expect(FrozenPickerSession.spokenHelp(mode: .areaOrWindow, windowMode: true).contains("Space switches to area"))
        #expect(FrozenPickerSession.spokenHelp(mode: .area, windowMode: false).contains("Hold Space"))
    }
}
