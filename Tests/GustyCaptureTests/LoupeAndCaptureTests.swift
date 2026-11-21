import AppKit
import CoreGraphics
import Foundation
import GustyCore
import ScreenCaptureKit
import Testing
@testable import GustyCapture

@Suite struct LoupeMathTests {
    @Test func centrePixelUnderThePointer() {
        let p = LoupeMath.centerPixel(displayLocal: CGPoint(x: 10.3, y: 20.7), scale: 2, imageWidth: 2880, imageHeight: 1800)
        #expect(p == LoupeMath.PixelPoint(x: 20, y: 41))
        let oneX = LoupeMath.centerPixel(displayLocal: CGPoint(x: 10.9, y: 0), scale: 1, imageWidth: 100, imageHeight: 100)
        #expect(oneX == LoupeMath.PixelPoint(x: 10, y: 0))
    }

    @Test func centrePixelIsClampedToTheImage() {
        let p = LoupeMath.centerPixel(displayLocal: CGPoint(x: -5, y: 2000), scale: 2, imageWidth: 2880, imageHeight: 1800)
        #expect(p == LoupeMath.PixelPoint(x: 0, y: 1799))
        let edge = LoupeMath.centerPixel(displayLocal: CGPoint(x: 1440, y: 900), scale: 2, imageWidth: 2880, imageHeight: 1800)
        #expect(edge == LoupeMath.PixelPoint(x: 2879, y: 1799))
    }

    @Test func viewToDisplayLocal() {
        #expect(LoupeMath.displayLocal(fromView: CGPoint(x: 30, y: 880), viewHeight: 900) == CGPoint(x: 30, y: 20))
    }

    @Test func sampleIsCentredOnThePixel() {
        let r = LoupeMath.sampleRect(center: .init(x: 20, y: 41), cells: 15)
        #expect(r == CGRect(x: 13, y: 34, width: 15, height: 15))
        #expect(LoupeMath.cells % 2 == 1)
    }

    @Test func fullyVisibleSample() throws {
        let sample = LoupeMath.sampleRect(center: .init(x: 100, y: 100))
        let v = try #require(LoupeMath.visiblePortion(of: sample, imageWidth: 2880, imageHeight: 1800))
        #expect(v.crop == sample)
        #expect(v.column == 0 && v.row == 0 && v.columns == 15 && v.rows == 15)
        #expect(LoupeMath.frame(for: v) == CGRect(x: 0, y: 0, width: 120, height: 120))
    }

    @Test func sampleAtTheTopLeftCorner() throws {
        let sample = LoupeMath.sampleRect(center: .init(x: 0, y: 0))
        let v = try #require(LoupeMath.visiblePortion(of: sample, imageWidth: 2880, imageHeight: 1800))
        #expect(v.crop == CGRect(x: 0, y: 0, width: 8, height: 8))
        #expect(v.column == 7 && v.row == 7)
        // Image's top-left lands in the loupe's lower-right quadrant (bottom-left-origin coordinates).
        #expect(LoupeMath.frame(for: v) == CGRect(x: 56, y: 0, width: 64, height: 64))
    }

    @Test func sampleAtTheBottomRightCorner() throws {
        let sample = LoupeMath.sampleRect(center: .init(x: 2879, y: 1799))
        let v = try #require(LoupeMath.visiblePortion(of: sample, imageWidth: 2880, imageHeight: 1800))
        #expect(v.crop == CGRect(x: 2872, y: 1792, width: 8, height: 8))
        #expect(v.column == 0 && v.row == 0)
        #expect(LoupeMath.frame(for: v) == CGRect(x: 0, y: 56, width: 64, height: 64))
    }

    @Test func sampleOutsideTheImage() {
        #expect(LoupeMath.visiblePortion(of: CGRect(x: 5000, y: 5000, width: 15, height: 15), imageWidth: 100, imageHeight: 100) == nil)
    }

    @Test func gridAndCentreCell() {
        let offsets = LoupeMath.gridLineOffsets()
        #expect(offsets.count == LoupeMath.cells - 1)
        #expect(offsets.first == LoupeMath.cellSize)
        #expect(offsets.last == CGFloat(LoupeMath.cells - 1) * LoupeMath.cellSize)
        #expect(LoupeMath.centerCellFrame() == CGRect(x: 56, y: 56, width: 8, height: 8))
        #expect(LoupeMath.gridLineOffsets(cells: 1).isEmpty)
    }

    @Test func coordinateLabel() {
        #expect(LoupeMath.coordinateLabel(displayLocal: CGPoint(x: 812.7, y: 344.2)) == "812, 344")
    }
}

@Suite struct CaptureMathTests {
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let desktopIconLayer = Int(CGWindowLevelForKey(.desktopIconWindow))

    @Test func recognisesFinderDesktopIcons() {
        #expect(CaptureMath.isDesktopIconWindow(bundleID: "com.apple.finder", layer: desktopIconLayer, frame: display, displayFrame: display))
        // Slightly smaller than the display (e.g. below the menu bar) still counts.
        let belowMenuBar = CGRect(x: 0, y: 33, width: 1512, height: 949)
        #expect(CaptureMath.isDesktopIconWindow(bundleID: "com.apple.finder", layer: desktopIconLayer, frame: belowMenuBar, displayFrame: display))
    }

    @Test func leavesOtherWindowsAlone() {
        // A normal Finder window.
        #expect(!CaptureMath.isDesktopIconWindow(bundleID: "com.apple.finder", layer: 0, frame: display, displayFrame: display))
        // Another app's desktop-level window (e.g. wallpaper).
        #expect(!CaptureMath.isDesktopIconWindow(bundleID: "com.apple.dock", layer: desktopIconLayer, frame: display, displayFrame: display))
        // A small Finder window at a desktop level.
        #expect(!CaptureMath.isDesktopIconWindow(bundleID: "com.apple.finder", layer: desktopIconLayer,
                                                 frame: CGRect(x: 0, y: 0, width: 200, height: 200), displayFrame: display))
        // Finder's desktop window for a *different* display.
        let other = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        #expect(!CaptureMath.isDesktopIconWindow(bundleID: "com.apple.finder", layer: desktopIconLayer, frame: other, displayFrame: display))
        #expect(!CaptureMath.isDesktopIconWindow(bundleID: nil, layer: desktopIconLayer, frame: display, displayFrame: display))
    }

    @Test func permissionErrors() {
        #expect(CaptureMath.isPermissionError(domain: SCStreamErrorDomain, code: -3801))
        #expect(!CaptureMath.isPermissionError(domain: SCStreamErrorDomain, code: -3802))
        #expect(!CaptureMath.isPermissionError(domain: NSCocoaErrorDomain, code: -3801))
    }

    @Test @MainActor func errorMapping() {
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        guard case GustyError.permissionDenied = ScreenCapture.mapError(declined) else {
            Issue.record("Declined capture should map to permissionDenied")
            return
        }
        guard case GustyError.windowNotFound = ScreenCapture.mapError(GustyError.windowNotFound) else {
            Issue.record("GustyErrors pass through unchanged")
            return
        }
    }

    @Test func cacheReuseRequiresKnowingExcludedWindows() {
        #expect(CaptureMath.cacheCovers(knownWindowIDs: [1, 2, 3], mustExclude: [2]))
        #expect(CaptureMath.cacheCovers(knownWindowIDs: [1], mustExclude: []))
        #expect(!CaptureMath.cacheCovers(knownWindowIDs: [1, 2], mustExclude: [2, 9]))
    }

    @Test func windowSourceRect() {
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(CaptureMath.windowSourceRect(frame: frame, imagePointSize: frame.size) == frame)
        let withShadow = CaptureMath.windowSourceRect(frame: frame, imagePointSize: CGSize(width: 900, height: 700))
        #expect(withShadow == CGRect(x: 50, y: 50, width: 900, height: 700))
        #expect(withShadow.midX == frame.midX && withShadow.midY == frame.midY)
    }
}

@Suite struct CountdownMathTests {
    @Test func ringDrainsTowardsTheNextSecond() {
        #expect(CountdownMath.ringTarget(remaining: 5, total: 5) == 0.8)
        #expect(CountdownMath.ringTarget(remaining: 1, total: 5) == 0)
        #expect(CountdownMath.ringTarget(remaining: 3, total: 0) == 0)
    }

    @Test func reducedMotionSteps() {
        #expect(CountdownMath.ringStep(remaining: 5, total: 5) == 1)
        #expect(CountdownMath.ringStep(remaining: 2, total: 4) == 0.5)
    }

    @Test func spokenCountdown() {
        #expect(CountdownMath.spoken(remaining: 1) == "Capturing in 1 second")
        #expect(CountdownMath.spoken(remaining: 3) == "Capturing in 3 seconds")
    }
}

@Suite @MainActor struct GeometryAgreementTests {
    /// Our frame-based helpers must agree with GustyCore's `ScreenGeometry` on a real screen (skipped headless).
    @Test func matchesScreenGeometry() {
        guard let screen = NSScreen.screens.first else { return }
        let f = screen.frame
        let r = CGRect(x: f.minX + 10, y: f.minY + 20, width: 300, height: 200)
        #expect(FrameGeometry.displayLocalRect(r, screenFrame: f) == ScreenGeometry.displayLocalRect(r, on: screen))
        #expect(FrameGeometry.pixelRect(r, screenFrame: f, scale: 2) == ScreenGeometry.pixelRect(r, on: screen, scale: 2))
    }
}

@Suite struct PixelCopyTests {
    /// 4×3 test image whose red channel encodes x and green channel encodes y.
    private func makeImage() throws -> CGImage {
        var bytes: [UInt8] = []
        for y in 0..<3 {
            for x in 0..<4 { bytes += [UInt8(x * 50), UInt8(y * 80), 7, 255] }
        }
        return try #require(ImageOps.image(fromRGBA: bytes, width: 4, height: 3))
    }

    @Test func cropCopiesExactlyTheSelectedPixels() throws {
        let image = try makeImage()
        let cropped = try #require(PixelCopy.crop(image, toPixelRect: CGRect(x: 1, y: 1, width: 2, height: 2), opaque: true))
        #expect(cropped.width == 2 && cropped.height == 2)
        #expect(!cropped.hasAlpha)
        let px = try #require(ImageOps.rgbaBytes(cropped))
        // Top-left of the crop is source pixel (1, 1); bottom-right is (2, 2).
        let topLeft: [UInt8] = Array(px.bytes[0..<3])
        let bottomRight: [UInt8] = Array(px.bytes[12..<15])
        #expect(topLeft == [50, 80, 7] as [UInt8])
        #expect(bottomRight == [100, 160, 7] as [UInt8])
    }

    @Test func cropOutsideTheImageFails() throws {
        let image = try makeImage()
        #expect(PixelCopy.crop(image, toPixelRect: CGRect(x: 10, y: 10, width: 2, height: 2), opaque: true) == nil)
    }

    @Test func keepsAlphaWhenAsked() throws {
        let image = try makeImage()
        let copy = try #require(PixelCopy.compactCopy(image, opaque: false))
        #expect(copy.hasAlpha)
        #expect(copy.width == 4 && copy.height == 3)
    }
}
