import AVFoundation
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
        let pixels: Int = size.width * size.height
        #expect(pixels <= EncoderLimits.h264.maxPixelCount)

        // A very tall region stays within the per-side limit and keeps its aspect ratio.
        let tall = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 500, height: 3000), scale: 2)
        #expect(tall.height <= EncoderLimits.h264.maxDimension)
        #expect(tall.width % 2 == 0 && tall.height % 2 == 0)
        let ratio: Double = Double(tall.width) / Double(tall.height)
        #expect(abs(ratio - 1.0 / 6.0) < 0.01)
    }

    @Test func hevcKeepsBigFramesAtFullSize() {
        let hevc = EncoderLimits.hevc
        let fiveK = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 2560, height: 1440), scale: 2, limits: hevc, fps: 60)
        #expect(fiveK.width == 5120 && fiveK.height == 2880)

        // Wider than 8192 pixels: scaled to the per-side limit.
        let wide = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 6000, height: 1000), scale: 2, limits: hevc, fps: 30)
        #expect(wide.width <= 8192)
        #expect(wide.width >= 8190)
        #expect(wide.width % 2 == 0 && wide.height % 2 == 0)
    }

    @Test func highFrameRatesShrinkFramesToThePixelRate() {
        let hevc = EncoderLimits.hevc
        let budget: Int = hevc.maxPixelCount(fps: 120)
        #expect(budget == 8_912_896)
        #expect(hevc.maxPixelCount(fps: 30) == hevc.maxPixelCount)
        #expect(hevc.maxPixelCount(fps: 0) == hevc.maxPixelCount)

        let fiveK = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 2560, height: 1440), scale: 2, limits: hevc, fps: 120)
        let pixels: Int = fiveK.width * fiveK.height
        #expect(pixels <= budget)
        #expect(fiveK.width % 2 == 0 && fiveK.height % 2 == 0)
        let ratio: Double = Double(fiveK.width) / Double(fiveK.height)
        #expect(abs(ratio - 16.0 / 9.0) < 0.01)
    }

    @Test func roundingNeverPushesAFrameOverALimit() {
        // 4095 pixels fits a 4095 limit but rounds up to an even 4096, so it has to round down.
        let size = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 4095, height: 100), scale: 1, maxDimension: 4095, maxPixelCount: 1 << 30)
        #expect(size.width == 4094)
        // 101 × 101 fits 10,250 pixels; rounded up to 102 × 102 it wouldn't.
        let count = RecordingLayout.videoPixelSize(pointSize: CGSize(width: 101, height: 101), scale: 1, maxDimension: 4096, maxPixelCount: 10_250)
        let pixels: Int = count.width * count.height
        #expect(pixels <= 10_250)
    }

    @Test func encoderLimitsMatchTheirLevels() {
        let h264Frame: Int = 4096 * 2304
        let h264Rate: Int = h264Frame * 60
        let hevcFrame: Int = 8192 * 4320
        let hevcRate: Int = 4096 * 2176 * 120
        #expect(EncoderLimits.h264.maxDimension == 4096)
        #expect(EncoderLimits.h264.maxPixelCount == h264Frame)
        #expect(EncoderLimits.h264.maxPixelRate == h264Rate)
        #expect(EncoderLimits.hevc.maxDimension == 8192)
        #expect(EncoderLimits.hevc.maxPixelCount == hevcFrame)
        #expect(EncoderLimits.hevc.maxPixelRate == hevcRate)
        #expect(VideoCodec.h264.limits == .h264)
        #expect(VideoCodec.hevc.limits == .hevc)

        #expect(EncoderLimits.h264.allows(width: 4096, height: 2304, fps: 60))
        #expect(!EncoderLimits.h264.allows(width: 4098, height: 2000, fps: 30))
        #expect(!EncoderLimits.h264.allows(width: 5120, height: 2880, fps: 30))
        #expect(EncoderLimits.hevc.allows(width: 5120, height: 2880, fps: 60))
        #expect(!EncoderLimits.hevc.allows(width: 5120, height: 2880, fps: 120))
    }

    @Test func degenerateInputsStillProduceAValidSize() {
        let size = RecordingLayout.videoPixelSize(pointSize: .zero, scale: 0)
        #expect(size.width >= 2 && size.height >= 2)
    }
}

@Suite("Recording format")
struct RecordingFormatTests {
    /// A 14-inch MacBook Pro's built-in display: 1512 × 982 points at 2x, 120 Hz.
    let laptop = CGSize(width: 1512, height: 982)
    /// A 5K display at 2x.
    let fiveK = CGSize(width: 2560, height: 1440)

    private func format(_ points: CGSize, fps: Int, display: Int, hevc: Bool = true) -> RecordingFormat {
        RecordingLayout.format(pointSize: points, scale: 2, requestedFPS: fps, displayMaximumFPS: display, hevcAvailable: hevc)
    }

    @Test func frameRateNeverExceedsTheDisplay() {
        #expect(RecordingLayout.effectiveFPS(requested: 120, displayMaximum: 60) == 60)
        #expect(RecordingLayout.effectiveFPS(requested: 240, displayMaximum: 120) == 120)
        #expect(RecordingLayout.effectiveFPS(requested: 30, displayMaximum: 120) == 30)
        #expect(RecordingLayout.effectiveFPS(requested: 165, displayMaximum: 165) == 165)
    }

    @Test func frameRateIsNeverBelowOne() {
        #expect(RecordingLayout.effectiveFPS(requested: 0, displayMaximum: 60) == 1)
        #expect(RecordingLayout.effectiveFPS(requested: -5, displayMaximum: 60) == 1)
    }

    @Test func anUnknownRefreshRateCountsAsSixty() {
        #expect(RecordingLayout.effectiveFPS(requested: 120, displayMaximum: 0) == 60)
        #expect(RecordingLayout.effectiveFPS(requested: 24, displayMaximum: -1) == 24)
    }

    @Test func standardRatesUseH264() {
        let result = format(laptop, fps: 60, display: 120)
        #expect(result == RecordingFormat(codec: .h264, fps: 60, width: 3024, height: 1964))
        #expect(format(laptop, fps: 30, display: 60).codec == .h264)
    }

    @Test func highRatesUseHEVCAtFullSize() {
        let result = format(laptop, fps: 120, display: 120)
        #expect(result == RecordingFormat(codec: .hevc, fps: 120, width: 3024, height: 1964))
        let fast = format(CGSize(width: 1920, height: 1080), fps: 240, display: 240)
        #expect(fast.codec == .hevc)
        #expect(fast.fps == 240)
    }

    @Test func aSixtyHertzDisplayKeepsH264() {
        let result = format(laptop, fps: 120, display: 60)
        #expect(result.codec == .h264)
        #expect(result.fps == 60)
    }

    @Test func framesTooBigForH264UseHEVC() {
        let result = format(fiveK, fps: 60, display: 60)
        #expect(result == RecordingFormat(codec: .hevc, fps: 60, width: 5120, height: 2880))
    }

    @Test func withoutHEVCItsH264AtSixtyAndScaled() {
        let big = format(fiveK, fps: 60, display: 60, hevc: false)
        #expect(big == RecordingFormat(codec: .h264, fps: 60, width: 4096, height: 2304))
        let fast = format(laptop, fps: 120, display: 120, hevc: false)
        #expect(fast == RecordingFormat(codec: .h264, fps: 60, width: 3024, height: 1964))
    }

    @Test func everyChoiceStaysWithinItsCodec() {
        let regions = [laptop, fiveK, CGSize(width: 3008, height: 1692), CGSize(width: 640, height: 360), CGSize(width: 4000, height: 300)]
        let displays = [0, 60, 120, 144, 240]
        for region in regions {
            for display in displays {
                for requested in Prefs.recordFPSChoices {
                    for hevc in [true, false] {
                        let result = format(region, fps: requested, display: display, hevc: hevc)
                        let limits = result.codec.limits
                        let label = "\(region) \(requested) fps on \(display) Hz, HEVC \(hevc)"
                        #expect(result.fps >= 1, "\(label)")
                        #expect(result.fps <= requested, "\(label)")
                        #expect(limits.allows(width: result.width, height: result.height, fps: result.fps), "\(label)")
                        #expect(result.width % 2 == 0 && result.height % 2 == 0, "\(label)")
                        if result.codec == .h264 {
                            #expect(result.fps <= RecordingLayout.standardMaxFPS, "\(label)")
                        } else {
                            #expect(hevc, "\(label)")
                        }
                    }
                }
            }
        }
    }

    // MARK: Resolution

    private func capped(_ points: CGSize, to resolution: RecordingResolution, fps: Int = 60, display: Int = 60,
                        scale: CGFloat = 2, hevc: Bool = true) -> RecordingFormat {
        RecordingLayout.format(pointSize: points, scale: scale, requestedFPS: fps, displayMaximumFPS: display,
                               hevcAvailable: hevc, maxShortSide: resolution.maxShortSide)
    }

    @Test func resolutionCapsTheShorterSide() {
        // A 5K display at 1080p: 1920 × 1080, small enough for H.264.
        #expect(capped(fiveK, to: .p1080) == RecordingFormat(codec: .h264, fps: 60, width: 1920, height: 1080))
        #expect(capped(fiveK, to: .p1440) == RecordingFormat(codec: .h264, fps: 60, width: 2560, height: 1440))
        #expect(capped(fiveK, to: .p720) == RecordingFormat(codec: .h264, fps: 60, width: 1280, height: 720))
        // 3840 × 2160 at 60 fps fits H.264 too.
        #expect(capped(fiveK, to: .p2160) == RecordingFormat(codec: .h264, fps: 60, width: 3840, height: 2160))
        // Full keeps the screen's pixels.
        #expect(capped(fiveK, to: .full) == format(fiveK, fps: 60, display: 60))
    }

    @Test func aTallAreaCapsItsWidth() {
        let tall = capped(CGSize(width: 800, height: 1600), to: .p1080)
        #expect(tall.width == 1080)
        #expect(tall.height == 2160)
    }

    @Test func resolutionNeverUpscales() {
        let small = CGSize(width: 400, height: 300)
        for resolution in RecordingResolution.allCases {
            #expect(capped(small, to: resolution) == format(small, fps: 60, display: 60), "\(resolution)")
        }
        // A 1x screen already under the cap.
        let standard = capped(CGSize(width: 1920, height: 1080), to: .p1440, scale: 1)
        #expect(standard.width == 1920 && standard.height == 1080)
    }

    @Test func resolutionMakesRoomForHighFrameRates() {
        // A 5K area at 120 fps is too many pixels for HEVC to keep up with; at 1440p it isn't.
        let full = capped(fiveK, to: .full, fps: 120, display: 120)
        #expect(full.width < 5120)
        let capped1440 = capped(fiveK, to: .p1440, fps: 120, display: 120)
        #expect(capped1440 == RecordingFormat(codec: .hevc, fps: 120, width: 2560, height: 1440))
    }

    @Test func cappedScale() {
        #expect(RecordingLayout.cappedScale(pointSize: fiveK, scale: 2, maxShortSide: nil) == 2)
        #expect(RecordingLayout.cappedScale(pointSize: fiveK, scale: 2, maxShortSide: 1440) == 1)
        #expect(RecordingLayout.cappedScale(pointSize: fiveK, scale: 2, maxShortSide: 5000) == 2)
        #expect(RecordingLayout.cappedScale(pointSize: fiveK, scale: 0, maxShortSide: nil) == 1)
        #expect(RecordingLayout.cappedScale(pointSize: fiveK, scale: 2, maxShortSide: 0) == 2)
    }

    @Test func everyResolutionAndCustomRateStaysWithinItsCodec() {
        let regions = [laptop, fiveK, CGSize(width: 1080, height: 1920), CGSize(width: 4000, height: 300)]
        for region in regions {
            for resolution in RecordingResolution.allCases {
                for fps in [1, 47, 75, 200] {
                    for hevc in [true, false] {
                        let result = capped(region, to: resolution, fps: fps, display: 240, hevc: hevc)
                        let label = "\(region) \(resolution) \(fps) fps, HEVC \(hevc)"
                        #expect(result.codec.limits.allows(width: result.width, height: result.height, fps: result.fps), "\(label)")
                        #expect(result.width % 2 == 0 && result.height % 2 == 0, "\(label)")
                        if let cap = resolution.maxShortSide {
                            #expect(min(result.width, result.height) <= cap, "\(label)")
                        }
                    }
                }
            }
        }
    }

    @Test func resolutionNamesAndCaps() {
        #expect(RecordingResolution.allCases.map(\.displayName) == ["Full", "2160p", "1440p", "1080p", "720p"])
        #expect(RecordingResolution.allCases.map(\.maxShortSide) == [nil, 2160, 1440, 1080, 720])
        #expect(Prefs.recordFPSRange == 1...240)
        #expect(Prefs.recordFPSChoices.allSatisfy(Prefs.recordFPSRange.contains))
    }

    @Test func highFrameRatesGetADeeperQueue() {
        #expect(RecordingLayout.queueDepth(fps: 30) == 6)
        #expect(RecordingLayout.queueDepth(fps: 60) == 6)
        #expect(RecordingLayout.queueDepth(fps: 120) == 8)
        #expect(RecordingLayout.queueDepth(fps: 240) == 8)
    }

    @Test func codecsMapToScreenCaptureKitTypes() {
        #expect(VideoCodec.h264.codecType == .h264)
        #expect(VideoCodec.hevc.codecType == .hevc)
    }
}

@Suite("Microphone choice")
struct MicrophoneChoiceTests {
    @Test func theChosenMicrophoneIsUsedWhileConnected() {
        let id = MicrophoneDevices.captureDeviceID(preferred: "mic-1") { $0 == "mic-1" }
        #expect(id == "mic-1")
    }

    @Test func aDisconnectedMicrophoneFallsBackToTheDefault() {
        let id = MicrophoneDevices.captureDeviceID(preferred: "mic-1") { _ in false }
        #expect(id == nil)
    }

    @Test func noChoiceMeansTheDefaultWithoutALookUp() {
        var lookups = 0
        let none = MicrophoneDevices.captureDeviceID(preferred: nil) { _ in
            lookups += 1
            return true
        }
        let empty = MicrophoneDevices.captureDeviceID(preferred: "") { _ in
            lookups += 1
            return true
        }
        #expect(none == nil)
        #expect(empty == nil)
        #expect(lookups == 0)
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
