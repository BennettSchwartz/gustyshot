import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import GustyCore
import Testing
@testable import GustyRecord

@Suite("Camera bubble geometry")
struct CameraGeometryTests {
    let area = CGRect(x: 100, y: 50, width: 800, height: 600)

    @Test func defaultSpotIsTheBottomLeftCornerInset() {
        let origin = CameraGeometry.defaultOrigin(diameter: 180, in: area)
        #expect(origin == CGPoint(x: 124, y: 74))
        #expect(CameraGeometry.inset == 24)
    }

    @Test func cornersAreInsetAndInside() {
        let diameter: CGFloat = 180
        #expect(CameraGeometry.cornerOrigin(.bottomRight, diameter: diameter, in: area) == CGPoint(x: 696, y: 74))
        #expect(CameraGeometry.cornerOrigin(.topLeft, diameter: diameter, in: area) == CGPoint(x: 124, y: 446))
        #expect(CameraGeometry.cornerOrigin(.topRight, diameter: diameter, in: area) == CGPoint(x: 696, y: 446))
        for corner in CameraGeometry.Corner.allCases {
            let origin = CameraGeometry.cornerOrigin(corner, diameter: diameter, in: area)
            #expect(CameraGeometry.fits(origin: origin, diameter: diameter, in: area), "\(corner)")
            #expect(!corner.actionName.isEmpty)
        }
    }

    @Test func smallAreasStillKeepTheBubbleInside() {
        let small = CGRect(x: 0, y: 0, width: 200, height: 190)
        let origin = CameraGeometry.defaultOrigin(diameter: 180, in: small)
        #expect(origin == CGPoint(x: 20, y: 10))
        #expect(CameraGeometry.fits(origin: origin, diameter: 180, in: small))
    }

    @Test func areasSmallerThanTheBubbleCentreIt() {
        let tiny = CGRect(x: 10, y: 20, width: 100, height: 60)
        let origin = CameraGeometry.defaultOrigin(diameter: 120, in: tiny)
        #expect(origin == CGPoint(x: 0, y: -10))
    }

    @Test func clampingKeepsTheWholeBubbleInside() {
        let diameter: CGFloat = 120
        #expect(CameraGeometry.clampedOrigin(CGPoint(x: -500, y: 2000), diameter: diameter, in: area) == CGPoint(x: 100, y: 530))
        #expect(CameraGeometry.clampedOrigin(CGPoint(x: 400, y: 300), diameter: diameter, in: area) == CGPoint(x: 400, y: 300))
        #expect(CameraGeometry.clampedOrigin(CGPoint(x: 5000, y: -5), diameter: diameter, in: area) == CGPoint(x: 780, y: 50))
    }

    @Test func dragsFollowThePointerAndStayInside() {
        let start = CGPoint(x: 200, y: 200)
        let moved = CameraGeometry.draggedOrigin(
            start: start,
            pointerStart: CGPoint(x: 300, y: 300),
            pointer: CGPoint(x: 350, y: 260),
            diameter: 180,
            in: area
        )
        #expect(moved == CGPoint(x: 250, y: 160))
        let pastTheEdge = CameraGeometry.draggedOrigin(
            start: start,
            pointerStart: .zero,
            pointer: CGPoint(x: -1000, y: 1000),
            diameter: 180,
            in: area
        )
        #expect(pastTheEdge == CGPoint(x: 100, y: 470))
    }

    @Test func rememberedSpotIsReusedOnlyWhenItFits() {
        let diameter: CGFloat = 180
        let remembered = CGPoint(x: 600, y: 400)
        #expect(CameraGeometry.placement(remembered: remembered, diameter: diameter, in: area) == remembered)

        let elsewhere = CGRect(x: 2000, y: 0, width: 800, height: 600)
        let snapped = CameraGeometry.placement(remembered: remembered, diameter: diameter, in: elsewhere)
        #expect(snapped == CameraGeometry.defaultOrigin(diameter: diameter, in: elsewhere))

        // Partly outside the new area: back to the default spot rather than squeezed in.
        let partly = CGPoint(x: 800, y: 400)
        #expect(CameraGeometry.placement(remembered: partly, diameter: diameter, in: area) == CGPoint(x: 124, y: 74))
        #expect(CameraGeometry.placement(remembered: nil, diameter: diameter, in: area) == CGPoint(x: 124, y: 74))
    }

    @Test func fitsAllowsHalfAPointOfRounding() {
        let diameter: CGFloat = 180
        #expect(CameraGeometry.fits(origin: CGPoint(x: 100, y: 50), diameter: diameter, in: area))
        #expect(CameraGeometry.fits(origin: CGPoint(x: 99.7, y: 50), diameter: diameter, in: area))
        #expect(!CameraGeometry.fits(origin: CGPoint(x: 99, y: 50), diameter: diameter, in: area))
        #expect(!CameraGeometry.fits(origin: CGPoint(x: 721, y: 50), diameter: diameter, in: area))
    }

    @Test func resizingKeepsTheCentreAndStaysInside() {
        let frame = CGRect(x: 400, y: 300, width: 180, height: 180)
        let larger = CameraGeometry.resizedOrigin(from: frame, to: 260, in: area)
        #expect(larger == CGPoint(x: 360, y: 260))
        let smaller = CameraGeometry.resizedOrigin(from: frame, to: 120, in: area)
        #expect(smaller == CGPoint(x: 430, y: 330))

        // In the corner, growing pushes the bubble back inside.
        let corner = CGRect(x: 100, y: 50, width: 120, height: 120)
        let grown = CameraGeometry.resizedOrigin(from: corner, to: 260, in: area)
        #expect(grown == CGPoint(x: 100, y: 50))
        #expect(CameraGeometry.fits(origin: grown, diameter: 260, in: area))
    }

    @Test func onlyTheRoundPartTakesClicks() {
        #expect(CameraGeometry.circleContains(CGPoint(x: 90, y: 90), diameter: 180))
        #expect(CameraGeometry.circleContains(CGPoint(x: 90, y: 0), diameter: 180))
        #expect(!CameraGeometry.circleContains(CGPoint(x: 5, y: 5), diameter: 180))
        #expect(!CameraGeometry.circleContains(CGPoint(x: 178, y: 178), diameter: 180))
    }

    @Test func fullScreenBoundsStayOffTheMenuBarAndDock() {
        // A 1440×900 screen with an 80 pt Dock and a 30 pt menu bar.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 790)
        let bounds = CameraGeometry.bounds(for: screen, visibleFrame: visible, diameter: 180)
        #expect(bounds == visible)
        #expect(CameraGeometry.defaultOrigin(diameter: 180, in: bounds) == CGPoint(x: 24, y: 104))
        let top = CameraGeometry.cornerOrigin(.topRight, diameter: 180, in: bounds)
        #expect(top == CGPoint(x: 1236, y: 666))
        #expect(visible.contains(CameraGeometry.frame(origin: top, diameter: 180)))
    }

    @Test func areasInsideTheVisibleFrameAreUnchanged() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 830)
        #expect(CameraGeometry.bounds(for: area, visibleFrame: visible, diameter: 180) == area)
        #expect(CameraGeometry.bounds(for: area, visibleFrame: nil, diameter: 180) == area)
    }

    @Test func areasUnderTheDockKeepTheirOwnBounds() {
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 790)
        // Entirely under the Dock: nothing visible to move into.
        let dock = CGRect(x: 200, y: 0, width: 800, height: 80)
        #expect(CameraGeometry.bounds(for: dock, visibleFrame: visible, diameter: 120) == dock)
        // Only a sliver above the Dock, too small for the bubble.
        let sliver = CGRect(x: 200, y: 0, width: 800, height: 150)
        #expect(CameraGeometry.bounds(for: sliver, visibleFrame: visible, diameter: 120) == sliver)
        // Room above the Dock: the bubble moves up there.
        let tall = CGRect(x: 200, y: 0, width: 800, height: 400)
        #expect(CameraGeometry.bounds(for: tall, visibleFrame: visible, diameter: 120) == CGRect(x: 200, y: 80, width: 800, height: 320))
    }

    @Test func rememberedSpotsOnTheDockAreNotReused() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 790)
        let bounds = CameraGeometry.bounds(for: screen, visibleFrame: visible, diameter: 180)
        let onDock = CGPoint(x: 600, y: 10)
        #expect(CameraGeometry.placement(remembered: onDock, diameter: 180, in: bounds) == CGPoint(x: 24, y: 104))
        let underMenuBar = CGPoint(x: 600, y: 760)
        #expect(CameraGeometry.placement(remembered: underMenuBar, diameter: 180, in: bounds) == CGPoint(x: 24, y: 104))
        let clear = CGPoint(x: 600, y: 300)
        #expect(CameraGeometry.placement(remembered: clear, diameter: 180, in: bounds) == clear)
    }

    @Test func theScreenHoldingMostOfTheAreaWins() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        #expect(CameraGeometry.screenIndex(for: CGRect(x: 100, y: 100, width: 400, height: 300), screenFrames: screens) == 0)
        #expect(CameraGeometry.screenIndex(for: CGRect(x: 1300, y: 100, width: 400, height: 300), screenFrames: screens) == 1)
        #expect(CameraGeometry.screenIndex(for: CGRect(x: 5000, y: 100, width: 400, height: 300), screenFrames: screens) == nil)
        #expect(CameraGeometry.screenIndex(for: area, screenFrames: []) == nil)
    }

    @Test func everySizeFitsTheDefaultSpotOnASmallScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
        for size in CameraBubbleSize.allCases {
            let origin = CameraGeometry.defaultOrigin(diameter: size.diameter, in: screen)
            #expect(origin == CGPoint(x: 24, y: 24), "\(size)")
        }
    }
}

@Suite("Camera bubble state")
struct CameraStateTests {
    @Test func rememberedOriginRoundTrips() {
        let point = CGPoint(x: 123.5, y: -40)
        #expect(CameraPlacementStore.decode(CameraPlacementStore.encode(point)) == point)
        let fromDefaults: [Any] = [NSNumber(value: 10.0), NSNumber(value: 20.5)]
        #expect(CameraPlacementStore.decode(fromDefaults) == CGPoint(x: 10, y: 20.5))
        #expect(CameraPlacementStore.key == "record.cameraOrigin")
    }

    @Test func malformedRememberedOriginsAreIgnored() {
        #expect(CameraPlacementStore.decode(nil) == nil)
        #expect(CameraPlacementStore.decode([1.0]) == nil)
        #expect(CameraPlacementStore.decode([1.0, 2.0, 3.0]) == nil)
        #expect(CameraPlacementStore.decode([1.0, Double.nan]) == nil)
        #expect(CameraPlacementStore.decode([Double.infinity, 1.0]) == nil)
        #expect(CameraPlacementStore.decode("1,2") == nil)
    }

    @Test func presentationFollowsTheSettingAccessAndCamera() {
        #expect(CameraPresentation.resolve(enabled: false, access: .authorized, hasCamera: true) == .hidden)
        #expect(CameraPresentation.resolve(enabled: true, access: .authorized, hasCamera: true) == .live)
        #expect(CameraPresentation.resolve(enabled: true, access: .notDetermined, hasCamera: true) == .placeholder)
        #expect(CameraPresentation.resolve(enabled: true, access: .authorized, hasCamera: false) == .hidden)
        #expect(CameraPresentation.resolve(enabled: true, access: .notDetermined, hasCamera: false) == .hidden)
        #expect(CameraPresentation.resolve(enabled: false, access: .denied, hasCamera: true) == .hidden)
    }

    @Test func deniedAccessShowsACrossedOutCameraButNeverInAVideo() {
        #expect(CameraPresentation.resolve(enabled: true, access: .denied, hasCamera: true) == .noAccess)
        #expect(CameraPresentation.resolve(enabled: true, access: .denied, hasCamera: false) == .noAccess)
        #expect(CameraPresentation.resolve(enabled: true, access: .denied, hasCamera: true, recording: true) == .hidden)
        // Recording changes nothing else.
        #expect(CameraPresentation.resolve(enabled: true, access: .authorized, hasCamera: true, recording: true) == .live)
        #expect(CameraPresentation.resolve(enabled: true, access: .notDetermined, hasCamera: true, recording: true) == .placeholder)
    }

    @Test func placeholderSymbols() {
        #expect(CameraPresentation.placeholder.placeholderSymbol == "video.fill")
        #expect(CameraPresentation.live.placeholderSymbol == "video.fill")
        #expect(CameraPresentation.noAccess.placeholderSymbol == "video.slash")
        #expect(CameraPresentation.hidden.placeholderSymbol == nil)
        let shown: [CameraPresentation] = [.placeholder, .noAccess, .live]
        for presentation in shown {
            let name = presentation.placeholderSymbol ?? ""
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }

    @Test func aRecordingThatLetGoCanNeverHideALaterBubble() {
        var ownership = CameraOwnership()
        #expect(!ownership.isOwned)
        let first = ownership.begin()
        #expect(ownership.isOwned)
        #expect(ownership.isOwner(first))
        // Stop pressed: the first recording lets go at once.
        let released = ownership.end(first)
        #expect(released)
        #expect(!ownership.isOwned)
        // Letting go twice does nothing.
        let releasedAgain = ownership.end(first)
        #expect(!releasedAgain)
        // A new recording takes over; the old token can't touch it.
        let second = ownership.begin()
        #expect(second != first)
        #expect(!ownership.isOwner(first))
        let staleRelease = ownership.end(first)
        #expect(!staleRelease)
        #expect(ownership.isOwner(second))
        let secondReleased = ownership.end(second)
        #expect(secondReleased)
        #expect(!ownership.isOwned)
    }

    @Test func camerasAreOnlyLookedUpWhenItMatters() {
        var lookups = 0
        func lookUp() -> Bool {
            lookups += 1
            return true
        }
        _ = CameraPresentation.resolve(enabled: false, access: .authorized, hasCamera: lookUp())
        _ = CameraPresentation.resolve(enabled: true, access: .denied, hasCamera: lookUp())
        #expect(lookups == 0)
        _ = CameraPresentation.resolve(enabled: true, access: .authorized, hasCamera: lookUp())
        #expect(lookups == 1)
    }

    @Test func restrictedAccessCountsAsDenied() {
        #expect(CameraAccess.status(for: .authorized) == .authorized)
        #expect(CameraAccess.status(for: .notDetermined) == .notDetermined)
        #expect(CameraAccess.status(for: .denied) == .denied)
        #expect(CameraAccess.status(for: .restricted) == .denied)
    }

    @Test func cameraNotes() {
        #expect(CameraAccess.note(for: .granted) == nil)
        #expect(CameraAccess.note(for: .denied)?.contains("Camera access is off") == true)
        #expect(CameraAccess.note(for: .noDevice) != nil)
        let outcomes: [CameraAccess.Outcome] = [.denied, .noDevice]
        for outcome in outcomes {
            #expect(CameraAccess.note(for: outcome)?.contains("\u{2014}") == false)
        }
    }

    @Test func recordingStartNoteCombinesMicrophoneAndCamera() {
        #expect(RecordingStartNote.make(microphone: nil, camera: nil) == nil)
        #expect(RecordingStartNote.make(microphone: .granted, camera: .granted) == nil)

        let cameraOnly = RecordingStartNote.make(microphone: .granted, camera: .denied)
        #expect(cameraOnly?.symbol == "video.slash")
        #expect(cameraOnly?.message == CameraAccess.note(for: .denied))

        let microphoneOnly = RecordingStartNote.make(microphone: .denied, camera: nil)
        #expect(microphoneOnly?.symbol == "mic.slash")
        #expect(microphoneOnly?.message == MicrophoneAccess.note(for: .denied))

        let both = RecordingStartNote.make(microphone: .noDevice, camera: .denied)
        #expect(both?.message == "Recording without the microphone and camera.")
    }

    @Test func symbolsExist() {
        let names = ["video.fill", "video.slash", "mic.slash", "exclamationmark.triangle.fill"]
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }
}

@Suite("Camera bubble window and menu")
@MainActor
struct CameraWindowTests {
    @Test func sitsAboveTheCaptureOverlays() {
        #expect(CameraOverlay.windowLevel.rawValue > NSWindow.Level.screenSaver.rawValue)
        #expect(CameraOverlay.windowLevel.rawValue > NSWindow.Level.statusBar.rawValue)
    }

    @Test func recordingNeverMistakesItForTheMenuBarItem() {
        let pid: pid_t = 42
        let level = Int(CameraOverlay.windowLevel.rawValue)
        #expect(!RecordingLayout.isOwnStatusItemWindow(ownerProcessID: pid, windowLayer: level, ownProcessID: pid))
    }

    @Test func menuOffersSizesThenHideCamera() {
        var chosen: CameraBubbleSize?
        var hidden = false
        let menu = CameraMenu.make(current: .large, setSize: { chosen = $0 }, hideCamera: { hidden = true })

        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles == ["Small", "Medium", "Large", "Hide Camera"])
        #expect(menu.items.count == 5)
        #expect(menu.items[3].isSeparatorItem)
        let checked = menu.items.filter { $0.state == .on }.map(\.title)
        #expect(checked == ["Large"])

        fire(menu.items[0])
        #expect(chosen == .small)
        #expect(!hidden)
        fire(menu.items[4])
        #expect(hidden)
    }

    private func fire(_ item: NSMenuItem) {
        guard let action = item.action, let target = item.target as? NSObject else {
            Issue.record("Menu item \(item.title) has no action")
            return
        }
        _ = target.perform(action, with: item)
    }
}
