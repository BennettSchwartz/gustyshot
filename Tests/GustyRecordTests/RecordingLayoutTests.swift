import CoreGraphics
import Foundation
import GustyCore
import ScreenCaptureKit
import Testing
@testable import GustyRecord

@Suite("Pixel sizes")
struct PixelSizeTests {
    @Test func roundsToEvenNumbers() {
        #expect(RecordingLayout.evenPixels(100) == 100)
        #expect(RecordingLayout.evenPixels(101) == 102)
        #expect(RecordingLayout.evenPixels(101.4) == 102)
        #expect(RecordingLayout.evenPixels(102.9) == 102)
        #expect(RecordingLayout.evenPixels(1) == 2)
        #expect(RecordingLayout.evenPixels(0) == 2)
        #expect(RecordingLayout.evenPixels(.nan) == 2)
        #expect(RecordingLayout.evenPixelsRoundingDown(103.9) == 102)
    }

    @Test func videoSizeIsRegionTimesScaleAndEven() {
        let retina = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 300.5, height: 200.25), scale: 2)
        #expect(retina.width % 2 == 0 && retina.height % 2 == 0)
        #expect(abs(retina.width - 601) <= 1)
        #expect(abs(retina.height - 401) <= 1)

        let standard = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 1280, height: 720), scale: 1)
        #expect(standard.width == 1280 && standard.height == 720)

        let odd = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 333, height: 77), scale: 1)
        #expect(odd.width % 2 == 0 && odd.height % 2 == 0)
    }

    @Test func hugeFramesAreScaledToEncoderLimits() {
        // A 5K display at 2x.
        let size = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 2560, height: 1440), scale: 2)
        #expect(size.width == 4096 && size.height == 2304)
        #expect(size.width * size.height <= RecordingLayout.maxEncoderPixelCount)

        // A very tall region stays within the per-side limit and keeps its aspect ratio.
        let tall = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 500, height: 3000), scale: 2)
        #expect(tall.height <= RecordingLayout.maxEncoderDimension)
        #expect(tall.width % 2 == 0 && tall.height % 2 == 0)
        #expect(abs(Double(tall.width) / Double(tall.height) - 1.0 / 6.0) < 0.01)
    }

    @Test func degenerateInputsStillProduceAValidSize() {
        let size = RecordingLayout.videoPixelSize(pointSize: .zero, scale: 0)
        #expect(size.width >= 2 && size.height >= 2)
    }
}

@Suite("Region")
struct RegionTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func detectsFullScreen() {
        #expect(RecordingLayout.isFullScreen(screen, screenFrame: screen))
        #expect(RecordingLayout.isFullScreen(screen.insetBy(dx: 0.4, dy: 0.4), screenFrame: screen))
        #expect(!RecordingLayout.isFullScreen(CGRect(x: 0, y: 0, width: 1440, height: 870), screenFrame: screen))
        let second = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        #expect(RecordingLayout.isFullScreen(second, screenFrame: second))
        #expect(!RecordingLayout.isFullScreen(screen, screenFrame: second))
    }

    @Test func clipsToScreenAndSnapsToPixels() throws {
        let partly = CGRect(x: -50, y: 100, width: 200, height: 100)
        let clipped = try #require(RecordingLayout.recordableRect(partly, screenFrame: screen, scale: 2))
        #expect(clipped == CGRect(x: 0, y: 100, width: 150, height: 100))

        let fractional = CGRect(x: 10.3, y: 20.26, width: 100.1, height: 50.1)
        let snapped = try #require(RecordingLayout.recordableRect(fractional, screenFrame: screen, scale: 2))
        #expect((snapped.minX * 2).rounded() == snapped.minX * 2)
        #expect((snapped.maxY * 2).rounded() == snapped.maxY * 2)
    }

    @Test func rejectsTinyOrOffscreenRegions() {
        #expect(RecordingLayout.recordableRect(CGRect(x: 10, y: 10, width: 1, height: 100), screenFrame: screen, scale: 2) == nil)
        #expect(RecordingLayout.recordableRect(CGRect(x: 5000, y: 10, width: 100, height: 100), screenFrame: screen, scale: 2) == nil)
    }

    @Test func outlineSitsJustOutsideTheRegion() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let outline = RecordingLayout.outlineFrame(for: rect)
        #expect(outline.contains(rect))
        #expect(outline.width == rect.width + 2 * RecordingLayout.outlineBand)
        #expect(outline.midX == rect.midX && outline.midY == rect.midY)
    }

    @Test func recognisesFinderDesktopIcons() {
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        #expect(RecordingLayout.isDesktopIconWindow(bundleIdentifier: "com.apple.finder", windowLayer: iconLevel))
        #expect(!RecordingLayout.isDesktopIconWindow(bundleIdentifier: "com.apple.finder", windowLayer: 0))
        #expect(!RecordingLayout.isDesktopIconWindow(bundleIdentifier: "com.example.other", windowLayer: iconLevel))
        #expect(!RecordingLayout.isDesktopIconWindow(bundleIdentifier: nil, windowLayer: iconLevel))
    }

    @Test func recognisesOwnMenuBarItemOnly() {
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let me = ProcessInfo.processInfo.processIdentifier
        #expect(RecordingLayout.isOwnStatusItemWindow(ownerProcessID: me, windowLayer: statusLevel, ownProcessID: me))
        // Other apps' menu bar items stay in the video, and so do our ordinary windows.
        #expect(!RecordingLayout.isOwnStatusItemWindow(ownerProcessID: me + 1, windowLayer: statusLevel, ownProcessID: me))
        #expect(!RecordingLayout.isOwnStatusItemWindow(ownerProcessID: nil, windowLayer: statusLevel, ownProcessID: me))
        #expect(!RecordingLayout.isOwnStatusItemWindow(ownerProcessID: me, windowLayer: 0, ownProcessID: me))
    }
}

@Suite("Control bar placement")
struct ControlBarPlacementTests {
    /// A 1440×900 screen with an 80 pt Dock and a 30 pt menu bar.
    let visible = CGRect(x: 0, y: 80, width: 1440, height: 790)
    let bar = CGSize(width: 300, height: 60)

    private func place(_ rect: CGRect, fullScreen: Bool = false) -> (frame: CGRect, placement: RecordingLayout.BarPlacement) {
        RecordingLayout.controlBarFrame(barSize: bar, recordRect: rect, visibleFrame: visible, fullScreen: fullScreen)
    }

    @Test func goesBelowTheRegionWhenThereIsRoom() {
        let rect = CGRect(x: 400, y: 400, width: 400, height: 200)
        let result = place(rect)
        #expect(result.placement == .below)
        #expect(result.frame.maxY <= RecordingLayout.outlineFrame(for: rect).minY - RecordingLayout.barGap + 0.5)
        #expect(result.frame.midX == rect.midX)
        #expect(!result.frame.intersects(rect))
    }

    @Test func goesAboveWhenTheRegionIsNearTheBottom() {
        let rect = CGRect(x: 400, y: 100, width: 400, height: 200)
        let result = place(rect)
        #expect(result.placement == .above)
        #expect(result.frame.minY >= RecordingLayout.outlineFrame(for: rect).maxY)
        #expect(!result.frame.intersects(rect))
    }

    @Test func goesInsideWhenTheRegionFillsTheHeight() {
        let rect = CGRect(x: 400, y: 80, width: 400, height: 790)
        let result = place(rect)
        #expect(result.placement == .inside)
        #expect(rect.contains(result.frame))
        #expect(result.frame.minY == rect.minY + RecordingLayout.insideInset)
    }

    @Test func fullScreenSitsBottomCentreAboveTheDock() {
        let result = place(CGRect(x: 0, y: 0, width: 1440, height: 900), fullScreen: true)
        #expect(result.placement == .fullScreen)
        #expect(result.frame.midX == visible.midX)
        #expect(result.frame.minY == visible.minY + RecordingLayout.fullScreenBottomInset)
    }

    @Test func staysOnScreenNearEdges() {
        for rect in [
            CGRect(x: 0, y: 400, width: 100, height: 100),
            CGRect(x: 1400, y: 400, width: 40, height: 40),
            CGRect(x: 600, y: 860, width: 50, height: 40),
        ] {
            let frame = place(rect).frame
            #expect(visible.contains(frame), "bar \(frame) escaped the visible frame for \(rect)")
        }
    }

    @Test func clampsDraggedOrigin() {
        let inside = RecordingLayout.clampedBarOrigin(CGPoint(x: 100, y: 100), barSize: bar, within: visible)
        #expect(inside == CGPoint(x: 100, y: 100))
        let outside = RecordingLayout.clampedBarOrigin(CGPoint(x: -500, y: 5000), barSize: bar, within: visible)
        #expect(outside == CGPoint(x: 0, y: visible.maxY - bar.height))
    }
}

@Suite("Timer text")
struct TimerTextTests {
    @Test func compactFormat() {
        #expect(RecordingLayout.elapsedText(0) == "0:00")
        #expect(RecordingLayout.elapsedText(12.7) == "0:12")
        #expect(RecordingLayout.elapsedText(65) == "1:05")
        #expect(RecordingLayout.elapsedText(600) == "10:00")
        #expect(RecordingLayout.elapsedText(3723) == "1:02:03")
        #expect(RecordingLayout.elapsedText(-3) == "0:00")
        #expect(RecordingLayout.elapsedText(.infinity) == "0:00")
    }

    @Test func spokenFormIsNeverEmpty() {
        for t in [0.0, 5, 65, 3723] {
            #expect(!RecordingLayout.spokenElapsed(t).isEmpty)
        }
    }
}

@Suite("Errors and notes")
struct RecordingErrorTests {
    private func streamError(_ code: SCStreamError.Code) -> NSError {
        NSError(domain: SCStreamErrorDomain, code: code.rawValue)
    }

    @Test func permissionErrorsMapToPermissionDenied() {
        guard case .permissionDenied = RecordingErrors.userFacing(streamErrorCode: SCStreamError.Code.userDeclined.rawValue) else {
            Issue.record("userDeclined should map to permissionDenied")
            return
        }
    }

    @Test func userStoppedIsRecognised() {
        #expect(RecordingErrors.isUserStopped(streamError(.userStopped)))
        #expect(!RecordingErrors.isUserStopped(streamError(.systemStoppedStream)))
        #expect(!RecordingErrors.isUserStopped(NSError(domain: NSCocoaErrorDomain, code: SCStreamError.Code.userStopped.rawValue)))
    }

    @Test func everyStreamErrorGetsAReadableMessage() {
        for code in [-3801, -3802, -3811, -3815, -3818, -3820, -3821, RecordingErrors.insufficientStorageCode, -9999] {
            let message = RecordingErrors.userFacing(streamErrorCode: code).localizedDescription
            #expect(!message.isEmpty)
            #expect(!message.contains("SCStream"))
        }
        let storage = RecordingErrors.userFacing(streamErrorCode: RecordingErrors.insufficientStorageCode)
        #expect(storage.localizedDescription.contains("storage"))
    }

    @Test func startFailuresSayTheRecordingDidNotStart() {
        let starting = RecordingErrors.userFacing(streamErrorCode: SCStreamError.Code.failedToStart.rawValue, whileStarting: true)
        #expect(starting.localizedDescription.contains("start"))
        let other = RecordingErrors.userFacing(NSError(domain: NSPOSIXErrorDomain, code: 5), whileStarting: true)
        #expect(other.localizedDescription.contains("couldn’t start"))
    }

    @Test func outputEndingEarlyHasAReadableMessage() {
        let error = RecordingErrors.userFacing(RecordingErrors.outputEndedEarly)
        #expect(error.localizedDescription.contains("stopped unexpectedly"))
    }

    @Test func gustyErrorsPassThrough() {
        let mapped = RecordingErrors.userFacing(GustyError.cancelled)
        guard case GustyError.cancelled = mapped else {
            Issue.record("GustyError should pass through unchanged")
            return
        }
    }

    @Test func microphoneNotes() {
        #expect(MicrophoneAccess.note(for: .granted) == nil)
        #expect(MicrophoneAccess.note(for: .denied)?.contains("System Settings") == true)
        #expect(MicrophoneAccess.note(for: .noDevice) != nil)
    }
}

@Suite("Control bar model")
@MainActor
struct ControlBarModelTests {
    @Test func discardNeedsTwoPresses() {
        let model = RecordingBarModel()
        var discarded = 0
        model.onDiscard = { discarded += 1 }

        model.discardTapped()
        #expect(model.confirmingDiscard)
        #expect(discarded == 0)

        model.discardTapped()
        #expect(discarded == 1)
    }

    @Test func resetDisarmsDiscard() {
        let model = RecordingBarModel()
        model.discardTapped()
        model.reset()
        #expect(!model.confirmingDiscard)
    }
}
