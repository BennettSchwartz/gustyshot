import CoreGraphics
import Foundation
import Testing
@testable import GustyCapture

@Suite struct WindowListFilterTests {
    let ownPID: pid_t = 4242
    let primaryHeight: CGFloat = 900

    private func window(id: Int, pid: Int32 = 100, owner: String = "Notes", name: String? = nil, layer: Int = 0,
                        bounds: [String: Any] = ["X": 100, "Y": 50, "Width": 400, "Height": 300],
                        alpha: Double? = 1, onScreen: Bool? = true) -> [String: Any] {
        var info: [String: Any] = [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowOwnerName as String: owner,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: bounds,
        ]
        if let name { info[kCGWindowName as String] = name }
        if let alpha { info[kCGWindowAlpha as String] = alpha }
        if let onScreen { info[kCGWindowIsOnscreen as String] = onScreen }
        return info
    }

    @Test func keepsOrdinaryWindowsOfOtherAppsInOrder() {
        let list = [
            window(id: 1, owner: "Safari", name: "Start Page"),
            window(id: 2, pid: 200, owner: "Mail", bounds: ["X": 0, "Y": 25, "Width": 1440, "Height": 875]),
        ]
        let result = WindowListFilter.candidates(from: list, primaryHeight: primaryHeight)
        let ids: [CGWindowID] = result.map(\.windowID)
        #expect(ids == [1, 2] as [CGWindowID])
        #expect(result[0].ownerName == "Safari")
        #expect(result[0].title == "Start Page")
        #expect(result[1].title.isEmpty)
    }

    @Test func convertsQuartzBoundsToAppKit() throws {
        let list = [window(id: 7, bounds: ["X": 100, "Y": 50, "Width": 400, "Height": 300])]
        let w = try #require(WindowListFilter.candidates(from: list, primaryHeight: primaryHeight).first)
        #expect(w.frame == CGRect(x: 100, y: 550, width: 400, height: 300))
    }

    @Test func dropsUnusualAndInvisibleWindows() {
        let list = [
            window(id: 2, owner: "Window Server", layer: 25),                              // menu bar level
            window(id: 4, bounds: ["X": 0, "Y": 0, "Width": 20, "Height": 400]),           // too narrow
            window(id: 5, alpha: 0),                                                       // fully transparent
            window(id: 6, onScreen: false),                                                // off screen
            window(id: 7, owner: "Window Server"),                                         // system surface
            window(id: 8, bounds: ["X": "bad"]),                                           // malformed bounds
            window(id: 9, owner: "Finder", name: "Downloads"),                             // keep
            window(id: 10),                                                                // excluded by ID
            window(id: 11, layer: -2147483623),                                            // desktop level
        ]
        let result = WindowListFilter.candidates(from: list, excludedIDs: [10], primaryHeight: primaryHeight)
        #expect(result.map(\.windowID) == [9])
    }

    @Test func gustyShotsOwnWindowsArePickableUnlessExcluded() {
        let list = [
            window(id: 1, pid: ownPID, owner: "GustyShot", layer: 3),       // pinned image (floating)
            window(id: 2, pid: ownPID, owner: "GustyShot", name: "Editor"), // editor / settings / history
            window(id: 3, pid: ownPID, owner: "GustyShot", layer: 3),       // Quick Access thumbnail, HUD…
        ]
        let result = WindowListFilter.candidates(from: list, excludedIDs: [3], primaryHeight: primaryHeight)
        let ids: [CGWindowID] = result.map(\.windowID)
        #expect(ids == [1, 2] as [CGWindowID])
        #expect(result.allSatisfy { $0.isPickable })
    }

    @Test func appWindowsAboveTheNormalLevelArePickable() {
        let list = [
            window(id: 1, owner: "Ardent", layer: 3),     // floating panel
            window(id: 2, owner: "Notes", layer: 8),      // modal panel
            window(id: 3, owner: "Xcode", layer: 19),     // utility window
        ]
        let result = WindowListFilter.candidates(from: list, primaryHeight: primaryHeight)
        #expect(result.map(\.windowID) == [1, 2, 3])
        #expect(result.allSatisfy { $0.isPickable })
    }

    @Test func missingOptionalKeysAreTolerated() {
        let list = [window(id: 3, alpha: nil, onScreen: nil)]
        #expect(WindowListFilter.candidates(from: list, primaryHeight: primaryHeight).count == 1)
        // Missing required keys are not.
        var noPID = window(id: 4)
        noPID[kCGWindowOwnerPID as String] = nil
        var noLayer = window(id: 5)
        noLayer[kCGWindowLayer as String] = nil
        #expect(WindowListFilter.candidates(from: [noPID, noLayer], primaryHeight: primaryHeight).isEmpty)
    }

    @Test func hitTestingPicksTheFrontMostWindow() {
        let list = [
            window(id: 1, owner: "Front", bounds: ["X": 200, "Y": 200, "Width": 300, "Height": 200]),
            window(id: 2, owner: "Back", bounds: ["X": 0, "Y": 0, "Width": 1000, "Height": 800]),
        ]
        let candidates = WindowListFilter.candidates(from: list, primaryHeight: primaryHeight)
        // Quartz (250, 250) → AppKit (250, 650): inside both, the front one wins.
        #expect(WindowListFilter.window(at: CGPoint(x: 250, y: 650), in: candidates)?.ownerName == "Front")
        #expect(WindowListFilter.window(at: CGPoint(x: 50, y: 850), in: candidates)?.ownerName == "Back")
        #expect(WindowListFilter.window(at: CGPoint(x: 1200, y: 10), in: candidates) == nil)
    }

    @Test func aFloatingWindowInFrontIsHitInsteadOfTheWindowBehindIt() {
        let list = [
            window(id: 1, pid: ownPID, owner: "GustyShot", layer: 3,
                   bounds: ["X": 300, "Y": 300, "Width": 200, "Height": 150]),            // pinned image
            window(id: 2, owner: "Safari", bounds: ["X": 0, "Y": 0, "Width": 1000, "Height": 800]),
        ]
        let windows = WindowListFilter.candidates(from: list, primaryHeight: primaryHeight)
        // Quartz (350, 350) → AppKit (350, 550): on the pin, which covers Safari there.
        #expect(WindowListFilter.window(at: CGPoint(x: 350, y: 550), in: windows)?.windowID == 1)
        #expect(WindowListFilter.window(at: CGPoint(x: 100, y: 850), in: windows)?.windowID == 2)
    }

    @Test func systemChromeHidesWindowsBehindItButCantBePicked() {
        // A 1440 × 900 screen with the menu bar (top 24 pt) and Dock (bottom 70 pt) reserved.
        let visible = [CGRect(x: 0, y: 70, width: 1440, height: 806)]
        let list = [
            window(id: 1, owner: "Window Server", name: "Menubar", layer: 24,
                   bounds: ["X": 0, "Y": 0, "Width": 1440, "Height": 24]),
            window(id: 2, owner: "Dock", name: "Dock", layer: 20,
                   bounds: ["X": 400, "Y": 830, "Width": 640, "Height": 70]),
            // Transparent system containers at high levels must not block the windows they span.
            window(id: 3, owner: "Siri", layer: 23, bounds: ["X": 496, "Y": 188, "Width": 520, "Height": 560]),
            window(id: 4, owner: "Control Center", layer: 24, bounds: ["X": 0, "Y": 0, "Width": 1440, "Height": 900]),
            window(id: 5, owner: "Safari", bounds: ["X": 0, "Y": 0, "Width": 1440, "Height": 900]),
        ]
        let windows = WindowListFilter.candidates(from: list, primaryHeight: primaryHeight, visibleFrames: visible)
        #expect(windows.map(\.windowID) == [1, 2, 5])
        #expect(windows.map(\.isPickable) == [false, false, true])
        // Over the Dock (Quartz y 850 → AppKit 50): nothing to pick, Safari is hidden there.
        #expect(WindowListFilter.window(at: CGPoint(x: 700, y: 50), in: windows) == nil)
        // Beside the Dock and in the middle of the screen: Safari.
        #expect(WindowListFilter.window(at: CGPoint(x: 100, y: 50), in: windows)?.windowID == 5)
        #expect(WindowListFilter.window(at: CGPoint(x: 700, y: 450), in: windows)?.windowID == 5)
        // Over the menu bar: nothing.
        #expect(WindowListFilter.window(at: CGPoint(x: 700, y: 890), in: windows) == nil)

        // Without screen information, high-level windows are simply ignored.
        let unknown = WindowListFilter.candidates(from: list, primaryHeight: primaryHeight)
        #expect(unknown.map(\.windowID) == [5])
    }

    // MARK: Keyboard selection

    private let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900)]

    private func candidate(_ id: CGWindowID, _ frame: CGRect, pickable: Bool = true) -> WindowCandidate {
        WindowCandidate(windowID: id, ownerPID: 100, ownerName: "App \(id)", title: "", frame: frame, isPickable: pickable)
    }

    @Test func tabStopsSkipHiddenWindowsAndChrome() throws {
        let windows = [
            candidate(1, CGRect(x: 100, y: 100, width: 600, height: 400)),
            candidate(2, CGRect(x: 0, y: 0, width: 1440, height: 70), pickable: false),   // Dock
            candidate(3, CGRect(x: 200, y: 200, width: 300, height: 200)),                 // behind window 1
            candidate(4, CGRect(x: 0, y: 0, width: 1000, height: 800)),                    // partly covered
            candidate(5, CGRect(x: 2000, y: 0, width: 400, height: 400)),                  // off screen
        ]
        let stops = WindowListFilter.tabStops(in: windows, screens: screens)
        #expect(stops.map(\.window.windowID) == [1, 4])
        for stop in stops {
            // The pointer lands where hovering picks exactly that window.
            #expect(WindowListFilter.window(at: stop.point, in: windows)?.windowID == stop.window.windowID)
        }
        let front = try #require(stops.first)
        #expect(front.point == CGPoint(x: 400, y: 300))
    }

    @Test func visiblePointFindsTheUncoveredPart() throws {
        let windows = [
            candidate(1, CGRect(x: 0, y: 0, width: 900, height: 900)),
            candidate(2, CGRect(x: 0, y: 0, width: 1200, height: 900)),
        ]
        let point = try #require(WindowListFilter.visiblePoint(of: windows[1], in: windows, screens: screens))
        #expect(point == CGPoint(x: 1050, y: 450.5))
        #expect(WindowListFilter.window(at: point, in: windows)?.windowID == 2)
    }

    @Test func tabOrderWraps() {
        #expect(WindowListFilter.nextTabIndex(from: nil, count: 3, backward: false) == 0)
        #expect(WindowListFilter.nextTabIndex(from: nil, count: 3, backward: true) == 2)
        #expect(WindowListFilter.nextTabIndex(from: 0, count: 3, backward: false) == 1)
        #expect(WindowListFilter.nextTabIndex(from: 2, count: 3, backward: false) == 0)
        #expect(WindowListFilter.nextTabIndex(from: 0, count: 3, backward: true) == 2)
        #expect(WindowListFilter.nextTabIndex(from: 7, count: 3, backward: false) == 0)
        #expect(WindowListFilter.nextTabIndex(from: nil, count: 0, backward: false) == nil)
    }

    @Test func rectSubtraction() {
        let r = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(WindowListFilter.subtract(CGRect(x: 200, y: 0, width: 10, height: 10), from: r) == [r])
        #expect(WindowListFilter.subtract(CGRect(x: -10, y: -10, width: 200, height: 200), from: r).isEmpty)
        let ring = WindowListFilter.subtract(CGRect(x: 25, y: 25, width: 50, height: 50), from: r)
        #expect(ring.count == 4)
        let ringArea: CGFloat = ring.reduce(0) { $0 + $1.width * $1.height }
        #expect(ringArea == 7500)
        // Touching edges don't overlap.
        #expect(WindowListFilter.subtract(CGRect(x: 100, y: 0, width: 50, height: 100), from: r) == [r])
    }

    @Test func boundsParsing() {
        #expect(WindowListFilter.bounds(["X": 1.5, "Y": 2, "Width": NSNumber(value: 30), "Height": CGFloat(40)])
                == CGRect(x: 1.5, y: 2, width: 30, height: 40))
        let cf = CGRect(x: 5, y: 6, width: 70, height: 80).dictionaryRepresentation as NSDictionary
        #expect(WindowListFilter.bounds(cf) == CGRect(x: 5, y: 6, width: 70, height: 80))
        #expect(WindowListFilter.bounds(["X": 1, "Y": 2]) == nil)
        #expect(WindowListFilter.bounds("not a dictionary") == nil)
        #expect(WindowListFilter.bounds(nil) == nil)
    }

    @Test func badgeAndSpokenText() {
        let w = WindowCandidate(windowID: 1, ownerPID: 1, ownerName: "Preview", title: "Invoice.pdf", frame: .zero)
        #expect(WindowListFilter.badgeText(for: w) == "Preview")
        #expect(WindowListFilter.spokenDescription(for: w) == "Preview, Invoice.pdf")
        let unnamed = WindowCandidate(windowID: 2, ownerPID: 1, ownerName: "", title: "", frame: .zero)
        #expect(WindowListFilter.badgeText(for: unnamed) == "Window")
        #expect(WindowListFilter.spokenDescription(for: unnamed) == "Window")
    }
}
