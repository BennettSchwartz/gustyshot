import Testing
@testable import GustyCapture

/// The capture toolbar's overlay shows no hints on screen; VoiceOver help is the only place its
/// keys are named.
@MainActor
@Suite struct CaptureToolbarHelpTests {
    @Test func everyModeNamesItsKeys() {
        for mode in CaptureToolbarMode.allCases {
            let help = CaptureToolbarSession.spokenHelp(mode: mode, screenCount: 2)
            #expect(help.contains("Escape"), "\(help)")
            #expect(help.contains("Return"), "\(help)")
            #expect(!help.contains("\u{2014}"), "\(help)")
        }
    }

    @Test func screenModesNameArrowsOnlyWithSeveralScreens() {
        #expect(CaptureToolbarSession.spokenHelp(mode: .recordScreen, screenCount: 2).contains("arrow keys"))
        #expect(CaptureToolbarSession.spokenHelp(mode: .captureScreen, screenCount: 3).contains("arrow keys"))
        #expect(!CaptureToolbarSession.spokenHelp(mode: .recordScreen, screenCount: 1).contains("arrow"))
        #expect(!CaptureToolbarSession.spokenHelp(mode: .captureScreen, screenCount: 1).contains("arrow"))
    }

    @Test func recordModesSayReturnRecords() {
        #expect(CaptureToolbarSession.spokenHelp(mode: .recordArea, screenCount: 1).contains("Return records"))
        #expect(CaptureToolbarSession.spokenHelp(mode: .recordScreen, screenCount: 1).contains("Return records"))
        #expect(CaptureToolbarSession.spokenHelp(mode: .captureArea, screenCount: 1).contains("Return captures"))
        #expect(CaptureToolbarSession.spokenHelp(mode: .captureScreen, screenCount: 1).contains("Return captures"))
    }
}
