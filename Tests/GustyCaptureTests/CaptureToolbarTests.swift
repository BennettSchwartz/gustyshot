import AppKit
import CoreGraphics
import Foundation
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
        #expect(titles == ["Capture Area", "Capture Window", "Capture Screen", "Record Area", "Record Screen"])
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
