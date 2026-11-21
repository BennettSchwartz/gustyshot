import AppKit
import CoreGraphics
import Foundation
import GustyCore
import Testing
@testable import GustyScroll

@Suite struct PanelPlacementTests {
    let visible = CGRect(x: 0, y: 0, width: 1_440, height: 875)
    let panel = CGSize(width: 240, height: 520)

    @Test func prefersTheRightSideWithTopsAligned() {
        let region = CGRect(x: 200, y: 200, width: 600, height: 500)
        let (origin, side) = PanelPlacement.place(panel, beside: region, in: visible)
        let expectedSide: PanelPlacement.Side = .right
        let expectedX: CGFloat = region.maxX + PanelPlacement.gap
        let bottomAlignedY: CGFloat = origin.y + panel.height
        #expect(side == expectedSide)
        #expect(origin.x == expectedX)
        #expect(bottomAlignedY == region.maxY)
    }

    @Test func fallsBackToTheLeft() {
        let region = CGRect(x: 600, y: 200, width: 800, height: 500)
        let (origin, side) = PanelPlacement.place(panel, beside: region, in: visible)
        #expect(side == .left)
        #expect(origin.x + panel.width == region.minX - PanelPlacement.gap)
    }

    @Test func fallsBackToBelowWhenTheRegionIsWide() {
        let region = CGRect(x: 100, y: 560, width: 1_240, height: 280)
        let (origin, side) = PanelPlacement.place(CGSize(width: 240, height: 500), beside: region, in: visible)
        #expect(side == .below)
        #expect(origin.y + 500 == region.minY - PanelPlacement.gap)
        #expect(origin.x >= visible.minX && origin.x + 240 <= visible.maxX)
    }

    @Test func goesInsideWhenThereIsNoRoomAnywhere() {
        let region = visible.insetBy(dx: 10, dy: 10)
        let (origin, side) = PanelPlacement.place(panel, beside: region, in: visible)
        #expect(side == .inside)
        #expect(visible.contains(CGRect(origin: origin, size: panel)))
    }

    @Test func staysOnScreenWhenTheRegionIsNearTheTop() {
        let region = CGRect(x: 100, y: 700, width: 400, height: 170)
        let (origin, side) = PanelPlacement.place(panel, beside: region, in: visible)
        #expect(side == .right)
        #expect(origin.y >= visible.minY)
        #expect(origin.y + panel.height <= visible.maxY)
    }

    @Test func respectsSecondaryScreenOrigins() {
        let secondary = CGRect(x: -1_920, y: 120, width: 1_920, height: 1_055)
        let region = CGRect(x: -1_800, y: 300, width: 700, height: 600)
        let (origin, side) = PanelPlacement.place(panel, beside: region, in: secondary)
        #expect(side == .right)
        #expect(secondary.contains(CGRect(origin: origin, size: panel)))
    }
}

@Suite struct CaptureScaleTests {
    @Test func usesTheBackingScaleWhenFramesMatchIt() {
        #expect(CaptureScale.resolve(imageWidth: 1_200, regionWidth: 600, backingScale: 2) == 2)
        #expect(CaptureScale.resolve(imageWidth: 1_201, regionWidth: 600, backingScale: 2) == 2)
    }

    @Test func usesTheMeasuredScaleWhenFramesDiffer() {
        #expect(CaptureScale.resolve(imageWidth: 600, regionWidth: 600, backingScale: 2) == 1)
    }

    @Test func guardsAgainstDegenerateInput() {
        #expect(CaptureScale.resolve(imageWidth: 0, regionWidth: 600, backingScale: 2) == 2)
        #expect(CaptureScale.resolve(imageWidth: 100, regionWidth: 0, backingScale: 0) == 1)
    }
}

@Suite struct DisplayStateTests {
    let original = DisplayState(displayID: 7, frame: CGRect(x: 0, y: 0, width: 1_512, height: 982), scale: 2)

    @Test func unchangedDisplayIsFine() {
        #expect(!original.hasChanged(comparedWith: original))
    }

    @Test func disconnectedDisplayHasChanged() {
        #expect(original.hasChanged(comparedWith: nil))
    }

    @Test func newResolutionScaleOrArrangementHasChanged() {
        var scaled = original
        scaled.frame.size = CGSize(width: 1_800, height: 1_169)       // "More Space"
        #expect(original.hasChanged(comparedWith: scaled))
        var lowDPI = original
        lowDPI.scale = 1                                               // mirroring to a projector
        #expect(original.hasChanged(comparedWith: lowDPI))
        var moved = original
        moved.frame.origin = CGPoint(x: -1_512, y: 0)                  // rearranged
        #expect(original.hasChanged(comparedWith: moved))
    }
}

@Suite struct StitchWorkerTests {
    @Test func throttlesPreviewsButAlwaysReportsProgress() async throws {
        let page = Synthetic.page(width: 200, height: 1_200, seed: 21)
        let worker = StitchWorker()
        let size = CGSize(width: 100, height: 200)
        let frames = try [0, 40, 80].map { try #require(Synthetic.frame(page: page, scroll: $0, bodyHeight: 160).image()) }

        let first = await worker.add(frames[0], previewPixelSize: size)
        #expect(first.outcome == .started)
        #expect(first.preview != nil)
        #expect(first.height == 160)

        // Immediately after: progress is reported, but no new preview yet.
        let second = await worker.add(frames[1], previewPixelSize: size)
        #expect(second.outcome == .appended(rows: 40))
        #expect(second.height == 200)
        #expect(second.preview == nil)

        try await Task.sleep(for: StitchWorker.previewInterval + .milliseconds(30))
        let third = await worker.add(frames[2], previewPixelSize: size)
        #expect(third.preview != nil)
        #expect(third.keptFrames == 3)

        let result = await worker.result()
        #expect(result.image?.height == 240)
    }

    @Test func emptyWorkerHasNoResult() async {
        let result = await StitchWorker().result()
        #expect(result.image == nil)
    }
}

@MainActor
@Suite struct ScrollCaptureModelTests {
    @Test func hintsFollowTheStatus() {
        let model = ScrollCaptureModel()
        #expect(!model.hint.isWarning)
        #expect(!model.canFinish)
        model.hasFrames = true
        #expect(model.canFinish)
        for status: ScrollCaptureModel.Status in [.scrolledBack, .lostTrack, .stopped, .displayChanged] {
            model.status = status
            #expect(model.hint.isWarning)
            #expect(!model.hint.text.isEmpty)
        }
        model.status = .displayChanged
        #expect(model.canFinish)
        #expect(model.hint.text.contains("display changed"))
        model.status = .finishing
        #expect(!model.canFinish)
    }

    @Test func statusLinesAreShortAndTheirSymbolsExist() {
        let model = ScrollCaptureModel()
        let all: [ScrollCaptureModel.Status] = [.starting, .capturing, .scrolledBack, .lostTrack, .stopped, .displayChanged, .finishing]
        for status in all {
            model.status = status
            let hint = model.hint
            #expect(NSImage(systemSymbolName: hint.symbol, accessibilityDescription: nil) != nil, "\(hint.symbol)")
            #expect(hint.text.count <= 40, "\(hint.text)")
            #expect(!hint.text.contains("Click"), "\(hint.text)")
        }
    }
}
