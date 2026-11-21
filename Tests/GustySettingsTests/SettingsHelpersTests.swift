import AppKit
import Testing
import GustyCore
@testable import GustySettings

@Suite struct SettingsTabTests {
    @Test func tabsAreInToolbarOrder() {
        let expected: [SettingsTab] = [.general, .capture, .shortcuts, .privacy, .about]
        #expect(SettingsTab.allCases == expected)
    }

    @Test func metadataMatchesTheDesign() {
        #expect(SettingsTab.allCases.map(\.title) == ["General", "Capture", "Shortcuts", "Privacy", "About"])
        #expect(SettingsTab.allCases.map(\.symbolName) == ["gearshape", "camera.viewfinder", "command", "hand.raised", "info.circle"])
    }

    /// Recording options live in the capture toolbar, so there's no Recording tab.
    @Test func noRecordingTab() {
        #expect(SettingsTab(rawValue: "recording") == nil)
        #expect(!SettingsTab.allCases.map(\.title).contains("Recording"))
    }

    @Test func savedTabFallsBackToGeneral() {
        #expect(SettingsTab.restored("recording") == .general)
        #expect(SettingsTab.restored(nil) == .general)
        #expect(SettingsTab.restored("") == .general)
        #expect(SettingsTab.restored("Privacy") == .general)
        #expect(SettingsTab.restored("privacy") == .privacy)
        for tab in SettingsTab.allCases {
            #expect(SettingsTab.restored(tab.rawValue) == tab)
        }
    }

    @Test func identifiersAreUniqueAndRoundTrip() {
        let ids = SettingsTab.allCases.map(\.id)
        #expect(Set(ids).count == ids.count)
        for tab in SettingsTab.allCases {
            #expect(SettingsTab(rawValue: tab.rawValue) == tab)
        }
    }

    @Test func symbolsExist() {
        for tab in SettingsTab.allCases {
            #expect(NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: nil) != nil, "\(tab.symbolName)")
        }
    }
}

@Suite struct FileNamePreviewTests {
    let date: Date = {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 20; c.hour = 21; c.minute = 13; c.second = 32
        c.timeZone = TimeZone.current
        return Calendar(identifier: .gregorian).date(from: c) ?? Date(timeIntervalSince1970: 0)
    }()

    @Test func previewAppliesTemplateAndExtension() {
        #expect(FileNamePreview.example(template: FileNamer.defaultTemplate, format: .png, date: date) == "GustyShot 2026-11-20 at 21.13.32.png")
        #expect(FileNamePreview.example(template: "{kind} {app}", format: .jpeg, date: date) == "Window Finder.jpg")
        #expect(FileNamePreview.example(template: "", format: .heic, date: date) == "GustyShot 2026-11-20 at 21.13.32.heic")
    }

    @Test func previewSanitizesLikeRealSaving() {
        #expect(FileNamePreview.example(template: "a/b:c", format: .png, date: date) == "a-b-c.png")
    }

    @Test func findsUnknownTokens() {
        #expect(FileNamePreview.unknownTokens(in: FileNamer.defaultTemplate).isEmpty)
        #expect(FileNamePreview.unknownTokens(in: "{date} {month} {month} {Time}") == ["{month}", "{Time}"])
        #expect(FileNamePreview.unknownTokens(in: "{ {date}") .isEmpty)
        #expect(FileNamePreview.unknownTokens(in: "open { brace") .isEmpty)
        #expect(FileNamePreview.unknownTokens(in: "{a{b}") == ["{b}"])
    }

    @Test func insertsTokensWithSensibleSpacing() {
        #expect(FileNamePreview.inserting("{date}", into: "") == "{date}")
        #expect(FileNamePreview.inserting("{date}", into: "Shot") == "Shot {date}")
        #expect(FileNamePreview.inserting("{date}", into: "Shot ") == "Shot {date}")
        #expect(FileNamePreview.inserting("{time}", into: "Shot-") == "Shot-{time}")
    }

    @Test func everyTokenHasHelp() {
        for token in FileNamer.tokens {
            #expect(FileNamePreview.help(for: token) != token, "\(token)")
        }
    }
}

@Suite struct SettingsFormatTests {
    @Test func optionsKeepTheStoredValueVisible() {
        #expect(SettingsFormat.options([3, 5, 10], including: 5) == [3, 5, 10])
        #expect(SettingsFormat.options([3, 5, 10], including: 7) == [3, 5, 7, 10])
        #expect(SettingsFormat.options([3, 5, 10], including: 1) == [1, 3, 5, 10])
    }

    @Test func retentionKeepsForeverLast() {
        #expect(SettingsFormat.retentionOptions(including: 30) == [7, 30, 90, 0])
        #expect(SettingsFormat.retentionOptions(including: 0) == [7, 30, 90, 0])
        #expect(SettingsFormat.retentionOptions(including: 14) == [7, 14, 30, 90, 0])
        #expect(SettingsFormat.retentionLabel(0) == "Forever")
        #expect(SettingsFormat.retentionLabel(1) == "1 day")
        #expect(SettingsFormat.retentionLabel(30) == "30 days")
    }

    @Test func formatsNumbers() {
        #expect(SettingsFormat.seconds(10) == "10 s")
        #expect(SettingsFormat.seconds(10, spoken: true) == "10 seconds")
        #expect(SettingsFormat.seconds(1, spoken: true) == "1 second")
        #expect(SettingsFormat.percent(0.9) == "90%")
        #expect(SettingsFormat.captureCount(0) == "No captures")
        #expect(SettingsFormat.captureCount(1) == "1 capture")
        #expect(SettingsFormat.captureCount(12) == "12 captures")
    }

    @Test func pickerChoicesAndRanges() {
        #expect(SettingsFormat.autoCloseRange == 5...60)
        #expect(SettingsFormat.selfTimerChoices == [3, 5, 10])
        #expect(SettingsFormat.retentionChoices == [7, 30, 90, 0])
        for format in ImageFormat.allCases { #expect(!SettingsFormat.formatDescription(format).isEmpty) }
    }

    @Test func afterCaptureNoteOnlyWhenEverythingIsOff() {
        #expect(SettingsFormat.afterCaptureNote(showThumbnail: true, copy: false, save: false, openEditor: false, historyEnabled: true) == nil)
        #expect(SettingsFormat.afterCaptureNote(showThumbnail: false, copy: false, save: false, openEditor: false, historyEnabled: true)?.contains("History") == true)
        #expect(SettingsFormat.afterCaptureNote(showThumbnail: false, copy: false, save: false, openEditor: false, historyEnabled: false)?.contains("aren’t kept") == true)
    }

    @Test func detectsSaveFolderFallback() {
        let def = URL(fileURLWithPath: "/Users/me/Pictures/GustyShot")
        #expect(SettingsFormat.saveFolderFellBack(isCustom: true, current: def, defaultFolder: def))
        #expect(!SettingsFormat.saveFolderFellBack(isCustom: false, current: def, defaultFolder: def))
        #expect(!SettingsFormat.saveFolderFellBack(isCustom: true, current: URL(fileURLWithPath: "/Volumes/Shots"), defaultFolder: def))
    }

    @Test func networkStatusComesFromEntitlements() {
        #expect(NetworkStatus.evaluate(sandboxed: true, networkClient: false, networkServer: false) == .blockedBySandbox)
        #expect(NetworkStatus.evaluate(sandboxed: true, networkClient: true, networkServer: false) == .allowed)
        #expect(NetworkStatus.evaluate(sandboxed: false, networkClient: false, networkServer: false) == .notSandboxed)
    }

    @Test func networkStatementMatchesTheStatus() {
        #expect(NetworkStatus.blockedBySandbox.statement == "macOS blocks all network access for GustyShot.")
        #expect(NetworkStatus.notSandboxed.statement.contains("outside the App Sandbox"))
        #expect(NetworkStatus.notSandboxed.statement.contains("doesn’t block"))
        #expect(NetworkStatus.allowed.statement.contains("allows network access"))
        let all: [NetworkStatus] = [.blockedBySandbox, .notSandboxed, .allowed]
        #expect(Set(all.map(\.statement)).count == all.count)
        #expect(all.allSatisfy { !$0.statement.contains("\u{2014}") })
    }
}

@Suite struct SettingsLayoutTests {
    let visible = CGRect(x: 0, y: 40, width: 1440, height: 860)

    @Test func keepsTheTitleBarInPlace() {
        let current = CGRect(x: 200, y: 300, width: 560, height: 500)
        let frame = SettingsLayout.windowFrame(current: current, frameWidth: 560, chromeHeight: 88, idealContentHeight: 300, visibleFrame: visible)
        #expect(frame.maxY == current.maxY)
        #expect(frame.height == 388)
        #expect(frame.minX == 200)
        #expect(frame.width == 560)
    }

    @Test func neverTallerThanTheScreen() {
        let current = CGRect(x: 200, y: 300, width: 560, height: 500)
        let frame = SettingsLayout.windowFrame(current: current, frameWidth: 560, chromeHeight: 88, idealContentHeight: 2000, visibleFrame: visible)
        #expect(frame.height == visible.height)
        #expect(frame.minY >= visible.minY)
        #expect(frame.maxY <= visible.maxY)
    }

    @Test func movesBackOnScreen() {
        let offRight = CGRect(x: 1300, y: 600, width: 560, height: 300)
        let frame = SettingsLayout.windowFrame(current: offRight, frameWidth: 560, chromeHeight: 88, idealContentHeight: 600, visibleFrame: visible)
        #expect(frame.maxX <= visible.maxX)
        #expect(frame.minY >= visible.minY)
    }

    @Test func respectsMinimumHeight() {
        let current = CGRect(x: 0, y: 100, width: 560, height: 500)
        let frame = SettingsLayout.windowFrame(current: current, frameWidth: 560, chromeHeight: 88, idealContentHeight: 20, visibleFrame: nil)
        #expect(frame.height == SettingsLayout.minContentHeight + 88)
    }

    @Test func nearlyEqualIgnoresSubpixelNoise() {
        #expect(SettingsLayout.isNearlyEqual(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0.2, y: 0, width: 10, height: 10.3)))
        #expect(!SettingsLayout.isNearlyEqual(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: 10, height: 12)))
    }
}

@Suite struct EditingKeysTests {
    @Test func mapsStandardShortcuts() {
        #expect(EditingKeys.action(for: "w", flags: [.command]) == #selector(NSWindow.performClose(_:)))
        #expect(EditingKeys.action(for: "c", flags: [.command]) == #selector(NSText.copy(_:)))
        #expect(EditingKeys.action(for: "V", flags: [.command]) == #selector(NSText.paste(_:)))
        #expect(EditingKeys.action(for: "z", flags: [.command]) == Selector(("undo:")))
        #expect(EditingKeys.action(for: "z", flags: [.command, .shift]) == Selector(("redo:")))
    }

    @Test func ignoresOtherCombos() {
        #expect(EditingKeys.action(for: "w", flags: [.command, .option]) == nil)
        #expect(EditingKeys.action(for: "c", flags: []) == nil)
        #expect(EditingKeys.action(for: "k", flags: [.command]) == nil)
    }
}
