import AppKit
import CoreGraphics
import Foundation
import GustyCore
import Testing
@testable import GustyCapture

private let mainScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
/// A second display to the right of the main one, lower down.
private let sideScreen = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
private let screens: [CGRect] = [mainScreen, sideScreen]

private func window(_ id: CGWindowID, frame: CGRect, owner: String = "Notes") -> WindowCandidate {
    WindowCandidate(windowID: id, ownerPID: 100, ownerName: owner, title: "", frame: frame)
}

@Suite struct CaptureToolbarModeTests {
    @Test func modesAreScreenshotsThenRecordings() {
        let ordered: [CaptureToolbarMode] = CaptureToolbarMode.screenshotModes + CaptureToolbarMode.recordModes
        #expect(ordered == CaptureToolbarMode.allCases)
        #expect(CaptureToolbarMode.screenshotModes.allSatisfy { !$0.isRecording })
        #expect(CaptureToolbarMode.recordModes.allSatisfy { $0.isRecording })
    }

    @Test func areaAndScreenModes() {
        let area = CaptureToolbarMode.allCases.filter(\.usesArea)
        let screen = CaptureToolbarMode.allCases.filter(\.usesScreen)
        #expect(area == [.captureArea, .recordArea])
        #expect(screen == [.captureScreen, .recordScreen])
        #expect(!CaptureToolbarMode.captureWindow.usesArea && !CaptureToolbarMode.captureWindow.usesScreen)
    }

    @Test func titles() {
        let titles = CaptureToolbarMode.allCases.map(\.title)
        #expect(titles == ["Capture Area", "Capture Window", "Capture Full Screen", "Record Area", "Record Screen"])
    }

    @Test func everySymbolExists() {
        for name in CaptureToolbarView.symbolNames {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
        for mode in CaptureToolbarMode.allCases {
            #expect(CaptureToolbarView.symbolNames.contains(mode.symbolName))
        }
    }
}

@Suite struct CaptureToolbarInitialAreaTests {
    @Test func remembersAnAreaThatStillFits() throws {
        let remembered = CGRect(x: 100, y: 120, width: 640, height: 400)
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: remembered, screenFrames: screens,
                                                                   pointer: CGPoint(x: 2000, y: 100)))
        #expect(initial.rect == remembered)
        #expect(initial.screenIndex == 0)
    }

    @Test func remembersAnAreaOnAnotherScreen() throws {
        let remembered = CGRect(x: 1500, y: -150, width: 300, height: 200)
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: remembered, screenFrames: screens,
                                                                   pointer: CGPoint(x: 10, y: 10)))
        #expect(initial.rect == remembered)
        #expect(initial.screenIndex == 1)
    }

    @Test func aWholeScreenStillFits() throws {
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: mainScreen, screenFrames: screens,
                                                                   pointer: CGPoint(x: 2000, y: 100)))
        #expect(initial.rect == mainScreen)
    }

    @Test func anAreaOffTheScreensFallsBackToTheDefault() throws {
        // Partly off the main screen (e.g. the display arrangement changed).
        let remembered = CGRect(x: 1300, y: 600, width: 400, height: 400)
        let pointer = CGPoint(x: 2000, y: 100)
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: remembered, screenFrames: screens,
                                                                   pointer: pointer))
        #expect(initial.screenIndex == 1)
        #expect(initial.rect == SelectionMath.defaultSelection(in: sideScreen))
    }

    @Test func aDisconnectedScreensAreaFallsBackToTheDefault() throws {
        let remembered = CGRect(x: -1200, y: 0, width: 400, height: 300)
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: remembered, screenFrames: [mainScreen],
                                                                   pointer: CGPoint(x: 700, y: 450)))
        #expect(initial.screenIndex == 0)
        #expect(initial.rect == CGRect(x: 360, y: 225, width: 720, height: 450))
    }

    @Test func nothingRememberedUsesTheScreenUnderThePointer() throws {
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: nil, screenFrames: screens,
                                                                   pointer: CGPoint(x: 10, y: 10)))
        #expect(initial.screenIndex == 0)
        #expect(initial.rect == SelectionMath.defaultSelection(in: mainScreen))
    }

    @Test func emptyAreasAreIgnored() throws {
        let remembered = CGRect(x: 10, y: 10, width: 0, height: 50)
        let initial = try #require(CaptureToolbarLogic.initialArea(remembered: remembered, screenFrames: screens,
                                                                   pointer: CGPoint(x: 10, y: 10)))
        #expect(initial.rect == SelectionMath.defaultSelection(in: mainScreen))
    }

    @Test func noScreensNoArea() {
        #expect(CaptureToolbarLogic.initialArea(remembered: nil, screenFrames: [], pointer: .zero) == nil)
    }
}

@Suite struct CaptureToolbarLayoutTests {
    let size = CGSize(width: 600, height: 60)

    @Test func centredAboveTheDock() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible)
        #expect(frame.size == size)
        #expect(frame.midX == mainScreen.midX)
        // The glass (inside the transparent padding) sits 24 pt above the Dock.
        let glassBottom: CGFloat = frame.minY + CaptureToolbarLayout.outerPadding
        #expect(glassBottom == 94)
    }

    @Test func withTheDockHiddenOrAtTheSide() {
        let visible = CGRect(x: 80, y: 0, width: 1360, height: 875)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible)
        #expect(frame.midX == mainScreen.midX)
        let glassBottom: CGFloat = frame.minY + CaptureToolbarLayout.outerPadding
        #expect(glassBottom == 24)
    }

    @Test func onASecondaryScreen() {
        let visible = CGRect(x: 1440, y: -200, width: 1920, height: 1055)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: sideScreen, visibleFrame: visible)
        #expect(frame.midX == sideScreen.midX)
        let glassBottom: CGFloat = frame.minY + CaptureToolbarLayout.outerPadding
        #expect(glassBottom == -176)
    }

    @Test func clampedOnANarrowScreen() {
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 400)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: narrow, visibleFrame: narrow)
        // Wider than the screen: it starts at the left margin, so Close stays reachable.
        let glassLeft: CGFloat = frame.minX + CaptureToolbarLayout.outerPadding
        #expect(glassLeft == CaptureToolbarLayout.margin)
    }

    @Test func keptOnAShortScreen() {
        let short = CGRect(x: 0, y: 0, width: 800, height: 100)
        let visible = CGRect(x: 0, y: 60, width: 800, height: 40)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: short, visibleFrame: visible)
        let glassTop: CGFloat = frame.maxY - CaptureToolbarLayout.outerPadding
        #expect(glassTop == 92)
        #expect(frame.midX == short.midX)
    }

    @Test func glassFrameLeavesOutThePadding() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible)
        let glass = CaptureToolbarLayout.glassFrame(toolbarFrame: frame)
        let padding = CaptureToolbarLayout.outerPadding
        #expect(glass.minY == 94)
        #expect(glass.width == size.width - 2 * padding)
        #expect(glass.height == size.height - 2 * padding)
        #expect(glass.midX == frame.midX)
    }

    @Test func windowBadgeOnTheVisiblePartOfTheWindow() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let badge = CGSize(width: 100, height: 28)
        let centred = CaptureToolbarLayout.windowBadgeOrigin(size: badge, window: CGRect(x: 100, y: 100, width: 400, height: 300),
                                                             in: bounds)
        #expect(centred == CGPoint(x: 250, y: 236))
        // Mostly off the left edge: centred on the part that shows, kept inside the screen.
        let edge = CaptureToolbarLayout.windowBadgeOrigin(size: badge, window: CGRect(x: -380, y: 100, width: 400, height: 300),
                                                          in: bounds)
        #expect(edge.x == CaptureToolbarLayout.margin)
    }

    @Test func optionsMenuOpensAboveItsButton() {
        let button = CGRect(x: 500, y: 12, width: 90, height: 32)
        // Flipped (y down): the menu's top-left corner sits the menu's height plus the gap above the button.
        let flipped = CaptureToolbarLayout.optionsMenuOrigin(button: button, menuHeight: 300, viewHeight: 56, flipped: true)
        #expect(flipped == CGPoint(x: 500, y: -294))
        // Unflipped (y up): the same place, measured from the bottom.
        let unflipped = CaptureToolbarLayout.optionsMenuOrigin(button: button, menuHeight: 300, viewHeight: 56, flipped: false)
        #expect(unflipped == CGPoint(x: 500, y: 350))
        let menuBottom: CGFloat = unflipped.y - 300
        let buttonTop: CGFloat = 56 - button.minY
        #expect(menuBottom - buttonTop == CaptureToolbarLayout.menuGap)
    }
}

@Suite struct CaptureToolbarActionTests {
    let selection: (rect: CGRect, screenIndex: Int) = (CGRect(x: 100.4, y: 200, width: 300, height: 199.5), 0)

    private func action(_ mode: CaptureToolbarMode, selection: (rect: CGRect, screenIndex: Int)? = nil,
                        target: Int = 1, hovered: WindowCandidate? = nil) -> CaptureToolbarAction? {
        CaptureToolbarLogic.action(mode: mode, selection: selection, target: target, screenFrames: screens, hovered: hovered)
    }

    @Test func areaModesUseTheSelectionInWholePoints() {
        let rect = CGRect(x: 100, y: 200, width: 301, height: 200)
        #expect(action(.captureArea, selection: selection) == .captureArea(rect, screenIndex: 0))
        #expect(action(.recordArea, selection: selection) == .record(rect, screenIndex: 0))
    }

    @Test func screenModesUseTheTargetScreen() {
        #expect(action(.captureScreen, selection: selection) == .captureScreen(screenIndex: 1))
        #expect(action(.recordScreen, selection: selection) == .record(sideScreen, screenIndex: 1))
        #expect(action(.recordScreen, target: 0) == .record(mainScreen, screenIndex: 0))
    }

    @Test func windowModeCapturesTheHighlightedWindow() {
        let w = window(7, frame: CGRect(x: 1400, y: 100, width: 600, height: 400))
        #expect(action(.captureWindow, target: 0, hovered: w) == .captureWindow(w, screenIndex: 1))
        #expect(action(.captureWindow, selection: selection, hovered: nil) == nil)
    }

    @Test func nothingToActOn() {
        #expect(action(.captureArea) == nil)
        #expect(action(.recordArea, selection: (CGRect(x: 10, y: 10, width: 0, height: 10), 0)) == nil)
        #expect(action(.recordArea, selection: (CGRect(x: 10, y: 10, width: 10, height: 10), 5)) == nil)
        #expect(action(.captureScreen, target: 4) == nil)
        #expect(action(.recordScreen, target: -1) == nil)
    }

    @Test func primaryButtonEnabledState() {
        func enabled(_ mode: CaptureToolbarMode, hovered: WindowCandidate? = nil) -> Bool {
            CaptureToolbarLogic.canConfirm(mode: mode, selection: selection, target: 0, screenFrames: screens, hovered: hovered)
        }
        #expect(enabled(.captureArea))
        #expect(enabled(.recordArea))
        #expect(enabled(.captureScreen))
        #expect(enabled(.recordScreen))
        #expect(!enabled(.captureWindow))
        #expect(enabled(.captureWindow, hovered: window(3, frame: CGRect(x: 0, y: 0, width: 200, height: 200))))
        #expect(!CaptureToolbarLogic.canConfirm(mode: .captureArea, selection: nil, target: 0, screenFrames: screens,
                                                hovered: nil))
    }

    @Test func recordingAreaForTheCameraPreview() {
        func area(_ mode: CaptureToolbarMode) -> CGRect? {
            CaptureToolbarLogic.recordingArea(mode: mode, selection: selection, target: 1, screenFrames: screens)
        }
        #expect(area(.recordArea) == CGRect(x: 100, y: 200, width: 301, height: 200))
        #expect(area(.recordScreen) == sideScreen)
        #expect(area(.captureArea) == nil)
        #expect(area(.captureWindow) == nil)
        #expect(area(.captureScreen) == nil)
    }

    @Test func frameRateFollowsTheScreenBeingRecorded() {
        func screen(_ mode: CaptureToolbarMode, selection: (rect: CGRect, screenIndex: Int)?) -> Int {
            CaptureToolbarLogic.frameRateScreen(mode: mode, selection: selection, target: 1, screenFrames: screens)
        }
        // The area is on the main screen while the toolbar is on the side one.
        #expect(screen(.recordArea, selection: selection) == 0)
        #expect(screen(.recordScreen, selection: selection) == 1)
        #expect(screen(.recordArea, selection: nil) == 1)
        #expect(screen(.captureArea, selection: selection) == 1)
    }

    @Test func countdownScreen() {
        #expect(CaptureToolbarAction.captureScreen(screenIndex: 1).screenIndex == 1)
        #expect(CaptureToolbarAction.record(mainScreen, screenIndex: 0).screenIndex == 0)
    }

    @Test func screenMostlyShowingARect() {
        #expect(CaptureToolbarLogic.screenIndex(mostlyShowing: CGRect(x: 1300, y: 0, width: 400, height: 100), in: screens) == 1)
        #expect(CaptureToolbarLogic.screenIndex(mostlyShowing: CGRect(x: 1000, y: 0, width: 500, height: 100), in: screens) == 0)
        #expect(CaptureToolbarLogic.screenIndex(mostlyShowing: CGRect(x: -900, y: 0, width: 100, height: 100), in: screens) == nil)
    }

    @Test func screenUnderThePointer() {
        #expect(CaptureToolbarLogic.screenIndex(containing: CGPoint(x: 2000, y: 0), in: screens) == 1)
        #expect(CaptureToolbarLogic.screenIndex(containing: CGPoint(x: 5000, y: 0), in: screens) == 0)
    }

    @Test func arrowKeysCycleScreens() {
        #expect(CaptureToolbarLogic.nextScreen(after: 0, count: 2, backward: false) == 1)
        #expect(CaptureToolbarLogic.nextScreen(after: 1, count: 2, backward: false) == 0)
        #expect(CaptureToolbarLogic.nextScreen(after: 0, count: 3, backward: true) == 2)
        #expect(CaptureToolbarLogic.nextScreen(after: 0, count: 0, backward: true) == 0)
    }
}

@Suite struct CaptureToolbarMemoryTests {
    private func withMemory(_ body: (CaptureToolbarMemory, UserDefaults) -> Void) {
        let suite = "CaptureToolbarTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            Issue.record("No defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        body(CaptureToolbarMemory(defaults: defaults), defaults)
    }

    @Test func opensInRecordAreaByDefault() {
        withMemory { memory, _ in
            #expect(memory.recordMode == .recordArea)
        }
    }

    @Test func remembersTheLastRecordMode() {
        withMemory { memory, defaults in
            memory.recordMode = .recordScreen
            #expect(memory.recordMode == .recordScreen)
            #expect(defaults.string(forKey: CaptureToolbarMemory.recordModeKey) == "recordScreen")
            // Screenshot modes are never what the toolbar opens in.
            memory.recordMode = .captureWindow
            #expect(memory.recordMode == .recordScreen)
            memory.recordMode = .recordArea
            #expect(memory.recordMode == .recordArea)
        }
    }

    @Test func ignoresAStoredScreenshotOrUnknownMode() {
        #expect(CaptureToolbarLogic.recordMode(stored: nil) == .recordArea)
        #expect(CaptureToolbarLogic.recordMode(stored: "captureArea") == .recordArea)
        #expect(CaptureToolbarLogic.recordMode(stored: "somethingElse") == .recordArea)
        #expect(CaptureToolbarLogic.recordMode(stored: "recordScreen") == .recordScreen)
    }

    @Test func remembersTheArea() {
        withMemory { memory, _ in
            #expect(memory.area == nil)
            let rect = CGRect(x: -300, y: 40, width: 800, height: 600)
            memory.area = rect
            #expect(memory.area == rect)
            memory.area = nil
            #expect(memory.area == nil)
        }
    }

    @Test func usesPrivateKeys() {
        let keys = [CaptureToolbarMemory.timerKey, CaptureToolbarMemory.areaKey, CaptureToolbarMemory.recordModeKey]
        #expect(keys == ["capture.toolbarTimer", "capture.toolbarArea", "capture.toolbarRecordMode"])
    }

    @Test func timerChoices() {
        let seconds = CaptureToolbarTimer.allCases.map(\.seconds)
        #expect(seconds == [0, 3, 5, 10])
        let titles = CaptureToolbarTimer.allCases.map(\.title)
        #expect(titles == ["None", "3 Seconds", "5 Seconds", "10 Seconds"])
        #expect(CaptureToolbarTimer(storedSeconds: 5) == .five)
        #expect(CaptureToolbarTimer(storedSeconds: 7) == CaptureToolbarTimer.none)
        #expect(CaptureToolbarTimer(storedSeconds: -3) == CaptureToolbarTimer.none)
    }

    @Test func remembersTheTimer() {
        withMemory { memory, defaults in
            #expect(memory.timer == CaptureToolbarTimer.none)
            memory.timer = .ten
            #expect(memory.timer == .ten)
            #expect(defaults.integer(forKey: CaptureToolbarMemory.timerKey) == 10)
            defaults.set(4, forKey: CaptureToolbarMemory.timerKey)
            #expect(memory.timer == CaptureToolbarTimer.none)
        }
    }
}

/// The selection editing shared by the region picker and the toolbar's area modes.
@MainActor @Suite struct SelectionEditorTests {
    private func editor(selection: CGRect? = CGRect(x: 100, y: 100, width: 400, height: 300)) -> SelectionEditor {
        let editor = SelectionEditor(frames: screens, pointer: CGPoint(x: 10, y: 10))
        if let selection { editor.select(selection, screenIndex: 0) }
        return editor
    }

    @Test func aClickWithoutADragChangesNothing() {
        let e = editor()
        e.mouseDown(at: CGPoint(x: 800, y: 700), screenIndex: 0)
        e.drag(to: CGPoint(x: 801, y: 701))
        #expect(e.mouseUp(at: CGPoint(x: 801, y: 701)) == .click(screenIndex: 0))
        #expect(e.selection?.rect == CGRect(x: 100, y: 100, width: 400, height: 300))
        #expect(e.isIdle)
    }

    @Test func aClickWithNoSelectionSelectsNothing() {
        let e = editor(selection: nil)
        e.mouseDown(at: CGPoint(x: 800, y: 700), screenIndex: 0)
        #expect(e.mouseUp(at: CGPoint(x: 800, y: 700)) == .click(screenIndex: 0))
        #expect(e.selection == nil)
    }

    @Test func dragOutsideDrawsANewSelection() {
        let e = editor()
        e.mouseDown(at: CGPoint(x: 700, y: 500), screenIndex: 0)
        e.drag(to: CGPoint(x: 900, y: 650))
        #expect(e.displayed()?.isDrawing == true)
        #expect(e.mouseUp(at: CGPoint(x: 900, y: 650)) == .drew)
        #expect(e.selection?.rect == CGRect(x: 700, y: 500, width: 200, height: 150))
    }

    @Test func drawingOnAnotherScreenMovesTheSelectionThere() {
        let e = editor()
        e.mouseDown(at: CGPoint(x: 2000, y: 0), screenIndex: 1)
        e.drag(to: CGPoint(x: 2100, y: 80))
        #expect(e.mouseUp(at: CGPoint(x: 2100, y: 80)) == .drew)
        #expect(e.selection?.screenIndex == 1)
    }

    @Test func dragInsideMovesIt() {
        let e = editor()
        e.mouseDown(at: CGPoint(x: 300, y: 250), screenIndex: 0)
        e.drag(to: CGPoint(x: 350, y: 230))
        #expect(e.mouseUp(at: CGPoint(x: 350, y: 230)) == .adjusted)
        #expect(e.selection?.rect == CGRect(x: 150, y: 80, width: 400, height: 300))
    }

    @Test func dragAHandleToResize() {
        let e = editor()
        e.mouseDown(at: CGPoint(x: 500, y: 400), screenIndex: 0)   // top-right corner
        #expect(e.isResizing)
        e.drag(to: CGPoint(x: 600, y: 450))
        #expect(e.mouseUp(at: CGPoint(x: 600, y: 450)) == .adjusted)
        #expect(e.selection?.rect == CGRect(x: 100, y: 100, width: 500, height: 350))
    }

    @Test func arrowKeysMoveAndOptionArrowKeysResize() {
        let e = editor()
        #expect(e.nudge(CGPoint(x: 1, y: 0), step: 10, resize: false))
        #expect(e.selection?.rect == CGRect(x: 110, y: 100, width: 400, height: 300))
        #expect(e.nudge(CGPoint(x: 0, y: -1), step: 1, resize: true))
        #expect(e.selection?.rect == CGRect(x: 110, y: 100, width: 400, height: 299))
    }

    @Test func holdSpaceMovesTheRectangleBeingDrawn() {
        let e = editor(selection: nil)
        e.mouseDown(at: CGPoint(x: 100, y: 100), screenIndex: 0)
        e.drag(to: CGPoint(x: 300, y: 200))
        e.beginDrawMove()
        e.drag(to: CGPoint(x: 350, y: 220))
        e.endDrawMove()
        #expect(e.mouseUp(at: CGPoint(x: 350, y: 220)) == .drew)
        #expect(e.selection?.rect == CGRect(x: 150, y: 120, width: 200, height: 100))
    }
}

// MARK: - Options menu

@Suite struct CaptureToolbarFrameRateTests {
    @Test func offersWhatTheScreenCanShow() {
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 60) == [24, 30, 60])
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 120) == [24, 30, 60, 90, 120])
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 144) == [24, 30, 60, 90, 120, 144])
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 240) == Prefs.recordFPSChoices)
    }

    @Test func anOddRefreshRateOffersTheRatesBelowIt() {
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 100) == [24, 30, 60, 90])
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 165) == [24, 30, 60, 90, 120, 144, 165])
    }

    @Test func alwaysOffers24And30And60() {
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 50) == [24, 30, 60])
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 30) == [24, 30, 60])
        // Screens that report no refresh rate.
        #expect(CaptureToolbarFrameRates.available(screenMaximum: 0) == [24, 30, 60])
    }

    @Test func checksTheStoredRate() {
        let rates = CaptureToolbarFrameRates.available(screenMaximum: 144)
        #expect(CaptureToolbarFrameRates.checked(stored: 24, available: rates) == 24)
        #expect(CaptureToolbarFrameRates.checked(stored: 60, available: rates) == 60)
        #expect(CaptureToolbarFrameRates.checked(stored: 144, available: rates) == 144)
    }

    @Test func aRateAboveTheScreensChecksTheHighestOffered() {
        #expect(CaptureToolbarFrameRates.checked(stored: 240, available: [24, 30, 60]) == 60)
        #expect(CaptureToolbarFrameRates.checked(stored: 165, available: [24, 30, 60, 90]) == 90)
        #expect(CaptureToolbarFrameRates.checked(stored: 144, available: [24, 30, 60, 90, 120]) == 120)
    }

    @Test func titles() {
        #expect(CaptureToolbarFrameRates.title(120) == "120 fps")
        #expect(CaptureToolbarFrameRates.title(24) == "24 fps")
    }
}

@Suite struct CaptureDeviceListTests {
    let studio = CaptureDeviceChoice(id: "studio", name: "Studio Display Microphone")
    let builtIn = CaptureDeviceChoice(id: "built-in", name: "MacBook Pro Microphone")
    let interface = CaptureDeviceChoice(id: "usb", name: "audio interface")

    @Test func defaultComesFirstThenDevicesByName() {
        let list = CaptureDevices.menuChoices(connected: [studio, builtIn, interface])
        #expect(list.first == CaptureDeviceChoice.systemDefault)
        #expect(list.first?.id == nil)
        let names = list.map(\.name)
        #expect(names == ["Default", "audio interface", "MacBook Pro Microphone", "Studio Display Microphone"])
    }

    @Test func listsEachDeviceOnce() {
        // A device can match more than one device type.
        let list = CaptureDevices.menuChoices(connected: [builtIn, studio, builtIn])
        let ids = list.map(\.id)
        #expect(ids == [nil, "built-in", "studio"])
    }

    @Test func sameNamesKeepAStableOrder() {
        let first = CaptureDeviceChoice(id: "a", name: "USB Audio")
        let second = CaptureDeviceChoice(id: "b", name: "USB Audio")
        let ids = CaptureDevices.menuChoices(connected: [second, first]).map(\.id)
        #expect(ids == [nil, "a", "b"])
    }

    @Test func noDevicesStillListsDefault() {
        #expect(CaptureDevices.menuChoices(connected: []) == [CaptureDeviceChoice.systemDefault])
    }

    @Test func checksTheStoredDeviceWhileItsConnected() {
        let connected = [studio, builtIn]
        #expect(CaptureDevices.checked(stored: "studio", connected: connected) == "studio")
        #expect(CaptureDevices.checked(stored: nil, connected: connected) == nil)
        // Disconnected: recordings use the default meanwhile, so Default is checked.
        #expect(CaptureDevices.checked(stored: "gone", connected: connected) == nil)
    }
}

/// The Options menu's contents for given settings.
@Suite struct CaptureToolbarOptionsTests {
    static let mic = CaptureDeviceChoice(id: "mic", name: "MacBook Pro Microphone")
    static let camera = CaptureDeviceChoice(id: "cam", name: "FaceTime HD Camera")

    static func options(isRecording: Bool = true, frameRate: Int = 60, screenMaximumFPS: Int = 120,
                        microphones: [CaptureDeviceChoice] = [mic], cameras: [CaptureDeviceChoice] = [camera]) -> CaptureToolbarOptions {
        CaptureToolbarOptions(
            isRecording: isRecording, timer: .five, frameRate: frameRate, screenMaximumFPS: screenMaximumFPS,
            microphones: microphones, microphoneDevice: "mic", cameras: cameras, cameraDevice: nil,
            cameraSize: .large, systemAudio: true, showPointer: false, highlightClicks: true
        )
    }

    /// The entries of the section under `header`, up to the next separator.
    static func section(_ header: String, in entries: [CaptureToolbarMenuEntry]) -> [CaptureToolbarMenuEntry] {
        guard let start = entries.firstIndex(of: .header(header)) else { return [] }
        let rest = entries[(start + 1)...]
        let end = rest.firstIndex(of: .separator) ?? entries.endIndex
        return Array(entries[(start + 1)..<end])
    }

    static func headers(_ entries: [CaptureToolbarMenuEntry]) -> [String] {
        entries.compactMap { entry in
            if case let .header(title) = entry { return title }
            return nil
        }
    }

    static func titles(_ entries: [CaptureToolbarMenuEntry]) -> [String] {
        entries.compactMap { entry in
            switch entry {
            case let .item(title, _, _), let .submenu(title, _, _): return title
            case .header, .separator: return nil
            }
        }
    }

    static func checkedTitles(_ entries: [CaptureToolbarMenuEntry]) -> [String] {
        entries.compactMap { entry in
            if case let .item(title, true, _) = entry { return title }
            return nil
        }
    }

    static func submenu(_ title: String, in entries: [CaptureToolbarMenuEntry]) -> (enabled: Bool, entries: [CaptureToolbarMenuEntry])? {
        for entry in entries {
            if case let .submenu(name, enabled, children) = entry, name == title { return (enabled, children) }
        }
        return nil
    }

    @Test func screenshotModesOfferTheTimer() {
        let entries = Self.options(isRecording: false).menuEntries
        let expected: [CaptureToolbarMenuEntry] = [
            .header("Timer"),
            .item("None", checked: false, option: .timer(.none)),
            .item("3 Seconds", checked: false, option: .timer(.three)),
            .item("5 Seconds", checked: true, option: .timer(.five)),
            .item("10 Seconds", checked: false, option: .timer(.ten)),
        ]
        #expect(entries == expected)
    }

    @Test func recordModesAddFrameRateAndRecording() {
        let entries = Self.options().menuEntries
        #expect(Self.headers(entries) == ["Timer", "Frame Rate", "Recording"])
        let recording = Self.section("Recording", in: entries)
        #expect(Self.titles(recording) == ["Microphone", "Camera", "System Audio", "Show Pointer", "Highlight Clicks"])
        #expect(Self.checkedTitles(recording) == ["System Audio", "Highlight Clicks"])
    }

    @Test func frameRatesForTheScreen() {
        let entries = Self.options(frameRate: 60, screenMaximumFPS: 120).menuEntries
        let rates = Self.section("Frame Rate", in: entries)
        #expect(Self.titles(rates) == ["24 fps", "30 fps", "60 fps", "90 fps", "120 fps"])
        #expect(Self.checkedTitles(rates) == ["60 fps"])
        #expect(rates.contains(.item("120 fps", checked: false, option: .frameRate(120))))
    }

    @Test func aFrameRateTheScreenCantShowChecksTheHighest() {
        let entries = Self.options(frameRate: 240, screenMaximumFPS: 60).menuEntries
        let rates = Self.section("Frame Rate", in: entries)
        #expect(Self.titles(rates) == ["24 fps", "30 fps", "60 fps"])
        #expect(Self.checkedTitles(rates) == ["60 fps"])
    }

    @Test func microphoneSubmenu() throws {
        let entries = Self.section("Recording", in: Self.options().menuEntries)
        let microphone = try #require(Self.submenu("Microphone", in: entries))
        #expect(microphone.enabled)
        let expected: [CaptureToolbarMenuEntry] = [
            .item("Default", checked: false, option: .microphone(nil)),
            .item("MacBook Pro Microphone", checked: true, option: .microphone("mic")),
        ]
        #expect(microphone.entries == expected)
    }

    @Test func cameraSubmenuListsCamerasThenSizesThenPositions() throws {
        let entries = Self.section("Recording", in: Self.options().menuEntries)
        let camera = try #require(Self.submenu("Camera", in: entries))
        #expect(camera.enabled)
        #expect(Self.titles(camera.entries) == [
            "Default", "FaceTime HD Camera", "Small", "Medium", "Large",
            "Bottom Left", "Bottom Right", "Top Left", "Top Right",
        ])
        #expect(Self.checkedTitles(camera.entries) == ["Default", "Large"])
        #expect(Self.headers(camera.entries) == ["Size", "Position"])
        #expect(camera.entries.contains(.item("FaceTime HD Camera", checked: false, option: .camera("cam"))))
        #expect(camera.entries.contains(.item("Small", checked: false, option: .cameraSize(.small))))
    }

    @Test func positionItemsMoveTheBubbleToEachCorner() throws {
        let entries = Self.section("Recording", in: Self.options().menuEntries)
        let camera = try #require(Self.submenu("Camera", in: entries))
        let positions = Self.section("Position", in: camera.entries)
        let expected: [CaptureToolbarMenuEntry] = CameraBubbleCorner.allCases.map { corner in
            .item(corner.displayName, checked: false, option: .cameraPosition(corner))
        }
        #expect(positions == expected)
        #expect(positions.count == 4)
    }

    @Test func deviceSubmenusAreUnavailableWithoutDevices() throws {
        let entries = Self.options(microphones: [], cameras: []).menuEntries
        let microphone = try #require(Self.submenu("Microphone", in: entries))
        let camera = try #require(Self.submenu("Camera", in: entries))
        #expect(!microphone.enabled)
        #expect(!camera.enabled)
    }

    @Test func togglesFlipTheirSetting() {
        let recording = Self.section("Recording", in: Self.options().menuEntries)
        #expect(recording.contains(.item("System Audio", checked: true, option: .systemAudio(false))))
        #expect(recording.contains(.item("Show Pointer", checked: false, option: .showPointer(true))))
        #expect(recording.contains(.item("Highlight Clicks", checked: true, option: .highlightClicks(false))))
    }

    @Test func copyHasNoEmDashes() {
        var all = Self.options().menuEntries
        for title in ["Microphone", "Camera"] {
            all += Self.submenu(title, in: all)?.entries ?? []
        }
        let text = Self.titles(all) + Self.headers(all)
        #expect(!text.isEmpty)
        #expect(text.allSatisfy { !$0.contains("\u{2014}") })
    }
}

/// The Options menu as AppKit builds it.
@MainActor @Suite struct CaptureToolbarOptionsMenuTests {
    @Test func buildsAStandardMenu() throws {
        let menu = CaptureToolbarOptionsMenu.make(CaptureToolbarOptionsTests.options().menuEntries) { _ in }
        let first = try #require(menu.items.first)
        #expect(first.isSectionHeader)
        #expect(first.title == "Timer")
        let headers = menu.items.filter(\.isSectionHeader).map(\.title)
        #expect(headers == ["Timer", "Frame Rate", "Recording"])
        let checked = menu.items.filter { $0.state == .on }.map(\.title)
        #expect(checked == ["5 Seconds", "60 fps", "System Audio", "Highlight Clicks"])

        let microphone = try #require(menu.items.first { $0.title == "Microphone" })
        #expect(microphone.isEnabled)
        #expect(microphone.submenu?.items.first?.title == "Default")
        let camera = try #require(menu.items.first { $0.title == "Camera" })
        let cameraItems = camera.submenu?.items ?? []
        let sizeHeader = try #require(cameraItems.firstIndex { $0.isSectionHeader && $0.title == "Size" })
        let sizes = cameraItems[(sizeHeader + 1)...].prefix(3).map(\.title)
        #expect(sizes == ["Small", "Medium", "Large"])
        let positions = cameraItems.suffix(4).map(\.title)
        #expect(positions == ["Bottom Left", "Bottom Right", "Top Left", "Top Right"])
        #expect(cameraItems.suffix(4).allSatisfy { $0.state == .off })
    }

    @Test func unavailableDeviceListsAreDisabled() throws {
        let options = CaptureToolbarOptionsTests.options(microphones: [], cameras: [])
        let menu = CaptureToolbarOptionsMenu.make(options.menuEntries) { _ in }
        let microphone = try #require(menu.items.first { $0.title == "Microphone" })
        #expect(!microphone.isEnabled)
    }

    @Test func choosingAnItemReportsItsOption() throws {
        var chosen: [CaptureToolbarOption] = []
        let menu = CaptureToolbarOptionsMenu.make(CaptureToolbarOptionsTests.options().menuEntries) { chosen.append($0) }
        // What AppKit does when an item is chosen (sending its action to its target).
        func choose(_ item: NSMenuItem) throws {
            let target = try #require(item.target as? CaptureToolbarMenuItem)
            #expect(item.action == #selector(CaptureToolbarMenuItem.fire(_:)))
            target.fire(item)
        }
        try choose(try #require(menu.items.first { $0.title == "120 fps" }))
        let camera = try #require(menu.items.first { $0.title == "Camera" }?.submenu)
        try choose(try #require(camera.items.first { $0.title == "FaceTime HD Camera" }))
        let expected: [CaptureToolbarOption] = [.frameRate(120), .camera("cam")]
        #expect(chosen == expected)
    }

    @Test func refillingReplacesTheItems() {
        let menu = CaptureToolbarOptionsMenu.make(CaptureToolbarOptionsTests.options().menuEntries) { _ in }
        let screenshot = CaptureToolbarOptionsTests.options(isRecording: false).menuEntries
        CaptureToolbarOptionsMenu.fill(menu, with: screenshot) { _ in }
        let titles = menu.items.map(\.title)
        #expect(titles == ["Timer", "None", "3 Seconds", "5 Seconds", "10 Seconds"])
    }
}
