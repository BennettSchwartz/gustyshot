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
        // The order of the Mac's own screenshot toolbar: screen, window, area.
        #expect(ordered == [.captureScreen, .captureWindow, .captureArea, .recordScreen, .recordArea])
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
        #expect(titles == ["Capture Full Screen", "Capture Window", "Capture Area", "Record Full Screen", "Record Area"])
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

/// The microphone, system audio and camera toggles on the toolbar.
@Suite struct CaptureToolbarInputTests {
    @Test func orderTitlesAndMenus() {
        #expect(CaptureToolbarInput.allCases == [.microphone, .systemAudio, .camera])
        #expect(CaptureToolbarInput.allCases.map(\.title) == ["Microphone", "System Audio", "Camera"])
        #expect(CaptureToolbarInput.allCases.map(\.menu) == [.microphone, nil, .camera])
        #expect(CaptureToolbarMenuKind.allCases.map(\.title) == ["Options", "Microphone", "Camera"])
    }

    @Test func symbolsShowTheState() {
        for input in CaptureToolbarInput.allCases {
            #expect(input.symbolName(isOn: true) != input.symbolName(isOn: false))
            #expect(input.symbolName(isOn: false).contains("slash"))
            #expect(CaptureToolbarView.symbolNames.contains(input.symbolName(isOn: true)))
            #expect(CaptureToolbarView.symbolNames.contains(input.symbolName(isOn: false)))
        }
    }

    @Test func onlyDevicesCanBeMissing() {
        #expect(CaptureToolbarInput.microphone.unavailableHelp == "No microphone")
        #expect(CaptureToolbarInput.camera.unavailableHelp == "No camera")
        #expect(CaptureToolbarInput.systemAudio.unavailableHelp == nil)
    }

    @Test func spokenState() {
        #expect(CaptureToolbarView.spokenState(isOn: true, unavailable: nil) == "On")
        #expect(CaptureToolbarView.spokenState(isOn: false, unavailable: nil) == "Off")
        // On, but nothing to record from.
        #expect(CaptureToolbarView.spokenState(isOn: true, unavailable: "No microphone") == "On, no microphone")
        #expect(CaptureToolbarView.spokenState(isOn: false, unavailable: "No camera") == "Off")
    }

    @MainActor @Test func modelReportsEachInput() {
        let model = CaptureToolbarModel(mode: .recordArea, microphoneOn: true, systemAudioOn: false, cameraOn: true)
        #expect(CaptureToolbarInput.allCases.map(model.isOn) == [true, false, true])
        #expect(CaptureToolbarInput.allCases.allSatisfy(model.isAvailable))
        model.hasMicrophone = false
        model.hasCamera = false
        #expect(CaptureToolbarInput.allCases.map(model.isAvailable) == [false, true, false])
        // Off unless the session says otherwise.
        let fresh = CaptureToolbarModel(mode: .captureArea)
        #expect(CaptureToolbarInput.allCases.map(fresh.isOn) == [false, false, false])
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
        let flipped = CaptureToolbarLayout.menuOrigin(button: button, menuHeight: 300, viewHeight: 56, flipped: true)
        #expect(flipped == CGPoint(x: 500, y: -294))
        // Unflipped (y up): the same place, measured from the bottom.
        let unflipped = CaptureToolbarLayout.menuOrigin(button: button, menuHeight: 300, viewHeight: 56, flipped: false)
        #expect(unflipped == CGPoint(x: 500, y: 350))
        let menuBottom: CGFloat = unflipped.y - 300
        let buttonTop: CGFloat = 56 - button.minY
        #expect(menuBottom - buttonTop == CaptureToolbarLayout.menuGap)
    }

    @Test func optionsMenuOpensBelowWhenThereIsNoRoomAbove() {
        let button = CGRect(x: 500, y: 12, width: 90, height: 32)
        let below = CaptureToolbarLayout.menuOrigin(button: button, menuHeight: 300, viewHeight: 56, flipped: true,
                                                           roomAbove: 100)
        #expect(below == CGPoint(x: 500, y: 44 + CaptureToolbarLayout.menuGap))
        let above = CaptureToolbarLayout.menuOrigin(button: button, menuHeight: 300, viewHeight: 56, flipped: true,
                                                           roomAbove: 400)
        #expect(above == CGPoint(x: 500, y: -294))
    }

    @Test func draggedAwayFromItsUsualPlace() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let home = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible)
        let moved = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible,
                                                      offset: CGSize(width: -200, height: 300))
        #expect(moved.minX == home.minX - 200)
        #expect(moved.minY == home.minY + 300)
        #expect(CaptureToolbarLayout.offset(of: moved, size: size, screenFrame: mainScreen, visibleFrame: visible)
                == CGSize(width: -200, height: 300))
    }

    @Test func aDragPastTheEdgeStopsAtIt() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible,
                                                      offset: CGSize(width: 5000, height: 5000))
        let glass = CaptureToolbarLayout.glassFrame(toolbarFrame: frame)
        #expect(glass.maxX == mainScreen.maxX - CaptureToolbarLayout.margin)
        #expect(glass.maxY == mainScreen.maxY - CaptureToolbarLayout.margin)
        // The offset it actually sits at, so dragging back responds at once.
        let applied = CaptureToolbarLayout.offset(of: frame, size: size, screenFrame: mainScreen, visibleFrame: visible)
        #expect(applied.width < 5000 && applied.height < 5000)
    }

    /// Entering a record mode adds the input toggles: Close and the modes stay where they were, and
    /// leaving it again brings the toolbar back.
    @Test func aModeSwitchKeepsTheLeadingEdge() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let wide = CGSize(width: 810, height: 60)
        for start in [CGSize.zero, CGSize(width: -150, height: 200)] {
            let before = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible,
                                                           offset: start)
            let offset = CaptureToolbarLayout.offset(keepingLeadingEdgeOf: before, size: wide, screenFrame: mainScreen,
                                                     visibleFrame: visible)
            let after = CaptureToolbarLayout.toolbarFrame(size: wide, screenFrame: mainScreen, visibleFrame: visible,
                                                          offset: offset)
            #expect(after.minX == before.minX)
            #expect(after.minY == before.minY)
            #expect(after.width == wide.width)

            let back = CaptureToolbarLayout.offset(keepingLeadingEdgeOf: after, size: size, screenFrame: mainScreen,
                                                   visibleFrame: visible)
            #expect(back == start)
        }
    }

    @Test func aModeSwitchAtTheRightEdgeStaysOnScreen() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let wide = CGSize(width: 810, height: 60)
        let before = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: mainScreen, visibleFrame: visible,
                                                       offset: CGSize(width: 5000, height: 0))
        let offset = CaptureToolbarLayout.offset(keepingLeadingEdgeOf: before, size: wide, screenFrame: mainScreen,
                                                 visibleFrame: visible)
        let after = CaptureToolbarLayout.toolbarFrame(size: wide, screenFrame: mainScreen, visibleFrame: visible,
                                                      offset: offset)
        // No room to grow to the right: it grows to the left instead, kept on the screen.
        let glass = CaptureToolbarLayout.glassFrame(toolbarFrame: after)
        #expect(glass.maxX == mainScreen.maxX - CaptureToolbarLayout.margin)
        #expect(after.minX < before.minX)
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

    @Test func opensInCaptureAreaByDefault() {
        withMemory { memory, _ in
            #expect(memory.mode == .captureArea)
        }
    }

    @Test func remembersTheLastMode() {
        withMemory { memory, defaults in
            memory.mode = .recordScreen
            #expect(memory.mode == .recordScreen)
            #expect(defaults.string(forKey: CaptureToolbarMemory.modeKey) == "recordScreen")
            memory.mode = .captureWindow
            #expect(memory.mode == .captureWindow)
        }
    }

    @Test func ignoresAnUnknownMode() {
        #expect(CaptureToolbarLogic.mode(stored: nil) == .captureArea)
        #expect(CaptureToolbarLogic.mode(stored: "somethingElse") == .captureArea)
        #expect(CaptureToolbarLogic.mode(stored: "recordArea") == .recordArea)
        #expect(CaptureToolbarLogic.mode(stored: "captureScreen") == .captureScreen)
    }

    @Test func remembersTheLastSelectionUnlessTurnedOff() {
        withMemory { memory, defaults in
            #expect(memory.rememberSelection)
            memory.rememberSelection = false
            #expect(!memory.rememberSelection)
            #expect(defaults.object(forKey: CaptureToolbarMemory.rememberSelectionKey) as? Bool == false)
        }
    }

    @Test func remembersWhereTheToolbarWasDragged() {
        withMemory { memory, defaults in
            #expect(memory.offset == .zero)
            memory.offset = CGSize(width: -120, height: 340)
            #expect(memory.offset == CGSize(width: -120, height: 340))
            memory.offset = .zero
            #expect(defaults.object(forKey: CaptureToolbarMemory.offsetKey) == nil)
            defaults.set([1.0], forKey: CaptureToolbarMemory.offsetKey)
            #expect(memory.offset == .zero)
        }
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
        let keys = [CaptureToolbarMemory.timerKey, CaptureToolbarMemory.areaKey, CaptureToolbarMemory.modeKey,
                    CaptureToolbarMemory.rememberSelectionKey, CaptureToolbarMemory.offsetKey]
        #expect(keys == ["capture.toolbarTimer", "capture.toolbarArea", "capture.toolbarMode",
                         "capture.toolbarRememberSelection", "capture.toolbarOffset"])
    }

    @Test func timerChoices() {
        let seconds = CaptureToolbarTimer.allCases.map(\.seconds)
        #expect(seconds == [0, 5, 10])
        let titles = CaptureToolbarTimer.allCases.map(\.title)
        #expect(titles == ["None", "5 Seconds", "10 Seconds"])
        #expect(CaptureToolbarTimer(storedSeconds: 5) == .five)
        #expect(CaptureToolbarTimer(storedSeconds: 3) == CaptureToolbarTimer.none)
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

    @Test func devicesByName() {
        let names = CaptureDevices.menuChoices(connected: [studio, builtIn, interface]).map(\.name)
        #expect(names == ["audio interface", "MacBook Pro Microphone", "Studio Display Microphone"])
    }

    @Test func listsEachDeviceOnce() {
        // A device can match more than one device type.
        let ids = CaptureDevices.menuChoices(connected: [builtIn, studio, builtIn]).map(\.id)
        #expect(ids == ["built-in", "studio"])
    }

    @Test func sameNamesKeepAStableOrder() {
        let first = CaptureDeviceChoice(id: "a", name: "USB Audio")
        let second = CaptureDeviceChoice(id: "b", name: "USB Audio")
        #expect(CaptureDevices.menuChoices(connected: [second, first]).map(\.id) == ["a", "b"])
    }

    @Test func checksTheStoredDeviceWhileItsConnected() {
        let connected = [studio, builtIn]
        #expect(CaptureDevices.checked(stored: "studio", systemDefault: "built-in", connected: connected) == "studio")
    }

    @Test func otherwiseChecksTheSystemDefault() {
        let connected = [studio, builtIn]
        // Recordings use the system default meanwhile.
        #expect(CaptureDevices.checked(stored: nil, systemDefault: "built-in", connected: connected) == "built-in")
        #expect(CaptureDevices.checked(stored: "gone", systemDefault: "built-in", connected: connected) == "built-in")
        // No default reported: the first one listed.
        #expect(CaptureDevices.checked(stored: nil, systemDefault: nil, connected: connected) == "built-in")
        #expect(CaptureDevices.checked(stored: nil, systemDefault: nil, connected: []) == nil)
    }
}

/// The toolbar menus' contents for given settings.
@Suite struct CaptureToolbarOptionsTests {
    static let mic = CaptureDeviceChoice(id: "mic", name: "MacBook Pro Microphone")
    static let camera = CaptureDeviceChoice(id: "cam", name: "FaceTime HD Camera")

    static func options(isRecording: Bool = true, saves: Bool = true, copies: Bool = false, microphoneOn: Bool = true,
                        cameraOn: Bool = false, frameRate: Int = 60, screenMaximumFPS: Int = 120,
                        microphones: [CaptureDeviceChoice] = [mic],
                        cameras: [CaptureDeviceChoice] = [camera]) -> CaptureToolbarOptions {
        CaptureToolbarOptions(
            isRecording: isRecording, saveFolderName: "GustyShot", saves: saves, copies: copies, timer: .five,
            microphoneOn: microphoneOn, microphones: microphones, microphoneDevice: "mic", defaultMicrophone: nil,
            cameraOn: cameraOn, cameras: cameras, cameraDevice: nil, defaultCamera: "cam", cameraSize: .large,
            frameRate: frameRate, screenMaximumFPS: screenMaximumFPS, recordResolution: .p1080, screenshotsAt1x: false,
            showThumbnail: true, rememberSelection: true, showPointer: false, showClicks: true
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

    @Test func screenshotSectionsFollowTheMac() {
        let entries = Self.options(isRecording: false).menuEntries
        #expect(Self.headers(entries) == ["Save to", "Timer", "Options"])
        #expect(Self.titles(Self.section("Options", in: entries)) == [
            "Show Floating Thumbnail", "Remember Last Selection", "Show Mouse Pointer", "Resolution",
        ])
    }

    @Test func screenshotResolution() throws {
        let full = try #require(Self.submenu("Resolution", in: Self.options(isRecording: false).menuEntries))
        #expect(full.entries == [
            .item("Full", checked: true, option: .screenshotsAt1x(false)),
            .item("1x", checked: false, option: .screenshotsAt1x(true)),
        ])
        var options = Self.options(isRecording: false)
        options.screenshotsAt1x = true
        let oneX = try #require(Self.submenu("Resolution", in: options.menuEntries))
        #expect(Self.checkedTitles(oneX.entries) == ["1x"])
    }

    @Test func recordingResolution() throws {
        let resolution = try #require(Self.submenu("Resolution", in: Self.options().menuEntries))
        #expect(resolution.enabled)
        #expect(Self.titles(resolution.entries) == ["Full", "2160p", "1440p", "1080p", "720p"])
        #expect(Self.checkedTitles(resolution.entries) == ["1080p"])
        #expect(resolution.entries.contains(.item("720p", checked: false, option: .recordResolution(.p720))))
    }

    @Test func recordModesAddClicksAndFrameRate() {
        let entries = Self.options().menuEntries
        // The microphone and the camera have their own menus on the toolbar.
        #expect(Self.headers(entries) == ["Save to", "Timer", "Options"])
        let options = Self.section("Options", in: entries)
        #expect(Self.titles(options) == [
            "Show Floating Thumbnail", "Remember Last Selection", "Show Mouse Pointer", "Show Mouse Clicks",
            "Frame Rate", "Resolution",
        ])
        #expect(Self.checkedTitles(options) == ["Show Floating Thumbnail", "Remember Last Selection", "Show Mouse Clicks"])
    }

    @Test func eachMenuHasItsEntries() {
        let options = Self.options(cameraOn: true)
        #expect(options.entries(for: .options) == options.menuEntries)
        #expect(options.entries(for: .microphone) == options.microphoneEntries)
        #expect(options.entries(for: .camera) == options.cameraEntries)
        #expect(Self.headers(options.microphoneEntries) == ["Microphone"])
        #expect(Self.headers(options.cameraEntries) == ["Camera", "Size", "Position"])
    }

    @Test func saveTo() {
        let expected: [CaptureToolbarMenuEntry] = [
            .item("GustyShot", checked: true, option: .saveToFolder),
            .item("Clipboard", checked: false, option: .saveToClipboard),
            .item("Other Location…", checked: false, option: .chooseFolder),
        ]
        #expect(Self.section("Save to", in: Self.options(isRecording: false).menuEntries) == expected)
        let copying = Self.section("Save to", in: Self.options(saves: false, copies: true).menuEntries)
        #expect(Self.checkedTitles(copying) == ["Clipboard"])
    }

    @Test func timer() {
        let expected: [CaptureToolbarMenuEntry] = [
            .item("None", checked: false, option: .timer(.none)),
            .item("5 Seconds", checked: true, option: .timer(.five)),
            .item("10 Seconds", checked: false, option: .timer(.ten)),
        ]
        #expect(Self.section("Timer", in: Self.options(isRecording: false).menuEntries) == expected)
    }

    @Test func microphoneSection() {
        let expected: [CaptureToolbarMenuEntry] = [
            .item("None", checked: false, option: .microphone(nil)),
            .item("MacBook Pro Microphone", checked: true, option: .microphone("mic")),
        ]
        #expect(Self.section("Microphone", in: Self.options().microphoneEntries) == expected)
        let off = Self.section("Microphone", in: Self.options(microphoneOn: false).microphoneEntries)
        #expect(Self.checkedTitles(off) == ["None"])
    }

    @Test func cameraSectionChecksTheDefaultCameraWhenOn() {
        let off = Self.section("Camera", in: Self.options().cameraEntries)
        #expect(off == [
            .item("None", checked: true, option: .camera(nil)),
            .item("FaceTime HD Camera", checked: false, option: .camera("cam")),
        ])
        let on = Self.section("Camera", in: Self.options(cameraOn: true).cameraEntries)
        #expect(Self.checkedTitles(on) == ["FaceTime HD Camera"])
    }

    @Test func withoutDevicesOnlyNoneIsListed() {
        let options = Self.options(cameraOn: true, microphones: [], cameras: [])
        #expect(Self.titles(Self.section("Microphone", in: options.microphoneEntries)) == ["None"])
        #expect(Self.titles(Self.section("Camera", in: options.cameraEntries)) == ["None"])
        // No bubble to move without a camera.
        #expect(!Self.headers(options.cameraEntries).contains("Position"))
    }

    @Test func frameRatesForTheScreen() throws {
        let rates = try #require(Self.submenu("Frame Rate", in: Self.options(frameRate: 60, screenMaximumFPS: 120).menuEntries))
        #expect(rates.enabled)
        #expect(Self.titles(rates.entries) == ["24 fps", "30 fps", "60 fps", "90 fps", "120 fps", "Custom…"])
        #expect(Self.checkedTitles(rates.entries) == ["60 fps"])
        #expect(rates.entries.contains(.item("120 fps", checked: false, option: .frameRate(120))))
        #expect(rates.entries.contains(.item("Custom…", checked: false, option: .customFrameRate)))
    }

    @Test func aCustomFrameRateIsNamedAndChecked() throws {
        let rates = try #require(Self.submenu("Frame Rate", in: Self.options(frameRate: 48, screenMaximumFPS: 120).menuEntries))
        #expect(Self.checkedTitles(rates.entries) == ["Custom (48 fps)…"])
        #expect(rates.entries.last == .item("Custom (48 fps)…", checked: true, option: .customFrameRate))
    }

    @Test func customFrameRateRange() {
        #expect(CaptureToolbarFrameRates.customRange(screenMaximum: 120) == 1...120)
        #expect(CaptureToolbarFrameRates.customRange(screenMaximum: 30) == 1...60)
        #expect(CaptureToolbarFrameRates.customRange(screenMaximum: 500) == 1...240)
        #expect(CaptureToolbarFrameRates.isCustom(48, screenMaximum: 120))
        #expect(!CaptureToolbarFrameRates.isCustom(60, screenMaximum: 120))
        // Faster than the screen: the recording falls back to the screen's rate.
        #expect(!CaptureToolbarFrameRates.isCustom(100, screenMaximum: 60))
    }

    @Test func aCustomRateTheScreenCantShowChecksTheHighest() throws {
        let rates = try #require(Self.submenu("Frame Rate", in: Self.options(frameRate: 100, screenMaximumFPS: 60).menuEntries))
        #expect(Self.checkedTitles(rates.entries) == ["60 fps"])
        #expect(rates.entries.last == .item("Custom…", checked: false, option: .customFrameRate))
        #expect(rates.entries[rates.entries.count - 2] == .separator)
    }

    @Test func parsesATypedFrameRate() {
        let range = 1...120
        #expect(CaptureToolbarFrameRates.parseCustom("48", range: range) == 48)
        #expect(CaptureToolbarFrameRates.parseCustom(" 50 fps ", range: range) == 50)
        #expect(CaptureToolbarFrameRates.parseCustom("47.6", range: range) == 48)
        #expect(CaptureToolbarFrameRates.parseCustom("500", range: range) == 120)
        #expect(CaptureToolbarFrameRates.parseCustom("0", range: range) == 1)
        #expect(CaptureToolbarFrameRates.parseCustom("29,97", range: range) == 30)
        #expect(CaptureToolbarFrameRates.parseCustom("fast", range: range) == nil)
        #expect(CaptureToolbarFrameRates.parseCustom("", range: range) == nil)
        #expect(CaptureToolbarFrameRates.parseCustom("inf", range: range) == nil)
        // Far too large for an Int: kept in range instead of overflowing.
        #expect(CaptureToolbarFrameRates.parseCustom("99999999999999999999", range: range) == 120)
        #expect(CaptureToolbarFrameRates.parseCustom("1e20", range: range) == 120)
        #expect(CaptureToolbarFrameRates.parseCustom("-1e20", range: range) == 1)
    }

    @Test func aFrameRateTheScreenCantShowChecksTheHighest() throws {
        let rates = try #require(Self.submenu("Frame Rate", in: Self.options(frameRate: 240, screenMaximumFPS: 60).menuEntries))
        #expect(Self.titles(rates.entries) == ["24 fps", "30 fps", "60 fps", "Custom…"])
        #expect(Self.checkedTitles(rates.entries) == ["60 fps"])
    }

    @Test func cameraBubbleSizesAndPositions() {
        // Off: the size can still be chosen, but there's no bubble to move.
        let off = Self.options().cameraEntries
        #expect(Self.headers(off) == ["Camera", "Size"])
        #expect(Self.section("Size", in: off).count == CameraBubbleSize.allCases.count)
        let on = Self.options(cameraOn: true).cameraEntries
        #expect(Self.titles(Self.section("Size", in: on)) == ["Small", "Medium", "Large"])
        #expect(Self.checkedTitles(Self.section("Size", in: on)) == ["Large"])
        #expect(Self.section("Size", in: on).contains(.item("Small", checked: false, option: .cameraSize(.small))))
        let positions = Self.section("Position", in: on)
        let expected: [CaptureToolbarMenuEntry] = CameraBubbleCorner.allCases.map { corner in
            .item(corner.displayName, checked: false, option: .cameraPosition(corner))
        }
        #expect(positions == expected)
    }

    @Test func togglesFlipTheirSetting() {
        let options = Self.section("Options", in: Self.options().menuEntries)
        #expect(options.contains(.item("Show Floating Thumbnail", checked: true, option: .showThumbnail(false))))
        #expect(options.contains(.item("Remember Last Selection", checked: true, option: .rememberSelection(false))))
        #expect(options.contains(.item("Show Mouse Pointer", checked: false, option: .showPointer(true))))
        #expect(options.contains(.item("Show Mouse Clicks", checked: true, option: .showClicks(false))))
    }

    @Test func copyHasNoEmDashes() {
        let options = Self.options(cameraOn: true)
        var all = CaptureToolbarMenuKind.allCases.flatMap { options.entries(for: $0) }
        all += Self.submenu("Frame Rate", in: all)?.entries ?? []
        all += Self.submenu("Resolution", in: all)?.entries ?? []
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
        #expect(first.title == "Save to")
        let headers = menu.items.filter(\.isSectionHeader).map(\.title)
        #expect(headers == ["Save to", "Timer", "Options"])
        let checked = menu.items.filter { $0.state == .on }.map(\.title)
        #expect(checked == ["GustyShot", "5 Seconds", "Show Floating Thumbnail", "Remember Last Selection",
                            "Show Mouse Clicks"])
        #expect(menu.title == "Options")

        let rates = try #require(menu.items.first { $0.title == "Frame Rate" })
        #expect(rates.isEnabled)
        #expect(rates.submenu?.items.first?.title == "24 fps")
    }

    @Test func buildsTheDeviceMenus() {
        let options = CaptureToolbarOptionsTests.options(cameraOn: true)
        let microphone = CaptureToolbarOptionsMenu.make(options.microphoneEntries, title: "Microphone") { _ in }
        #expect(microphone.title == "Microphone")
        #expect(microphone.items.filter { $0.state == .on }.map(\.title) == ["MacBook Pro Microphone"])
        let camera = CaptureToolbarOptionsMenu.make(options.cameraEntries, title: "Camera") { _ in }
        #expect(camera.items.filter(\.isSectionHeader).map(\.title) == ["Camera", "Size", "Position"])
        #expect(camera.items.filter { $0.state == .on }.map(\.title) == ["FaceTime HD Camera", "Large"])
    }

    @Test func choosingAnItemReportsItsOption() throws {
        var chosen: [CaptureToolbarOption] = []
        let options = CaptureToolbarOptionsTests.options(cameraOn: true)
        let menu = CaptureToolbarOptionsMenu.make(options.menuEntries) { chosen.append($0) }
        let camera = CaptureToolbarOptionsMenu.make(options.cameraEntries, title: "Camera") { chosen.append($0) }
        // What AppKit does when an item is chosen (sending its action to its target).
        func choose(_ item: NSMenuItem) throws {
            let target = try #require(item.target as? CaptureToolbarMenuItem)
            #expect(item.action == #selector(CaptureToolbarMenuItem.fire(_:)))
            target.fire(item)
        }
        let rates = try #require(menu.items.first { $0.title == "Frame Rate" }?.submenu)
        try choose(try #require(rates.items.first { $0.title == "120 fps" }))
        try choose(try #require(camera.items.first { $0.title == "FaceTime HD Camera" }))
        try choose(try #require(menu.items.first { $0.title == "Clipboard" }))
        let expected: [CaptureToolbarOption] = [.frameRate(120), .camera("cam"), .saveToClipboard]
        #expect(chosen == expected)
    }

    @Test func refillingReplacesTheItems() {
        let menu = CaptureToolbarOptionsMenu.make(CaptureToolbarOptionsTests.options().menuEntries) { _ in }
        let screenshot = CaptureToolbarOptionsTests.options(isRecording: false).menuEntries
        CaptureToolbarOptionsMenu.fill(menu, with: screenshot) { _ in }
        let headers = menu.items.filter(\.isSectionHeader).map(\.title)
        #expect(headers == ["Save to", "Timer", "Options"])
        #expect(!menu.items.contains { $0.title == "Frame Rate" })
    }
}
