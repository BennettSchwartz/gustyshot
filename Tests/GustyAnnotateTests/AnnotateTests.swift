import AppKit
import CoreGraphics
import Foundation
import Testing
import GustyCore
@testable import GustyAnnotate

// MARK: - Helpers

/// A noisy RGB test image (every pixel differs from its neighbours) so any resampling shows.
private func noiseImage(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8((x * 37 + y * 91) % 256)
            bytes[i + 1] = UInt8((x * 113 + y * 29 + 50) % 256)
            bytes[i + 2] = UInt8((x * 7 + y * 211 + 100) % 256)
            bytes[i + 3] = 255
        }
    }
    return ImageOps.image(fromRGBA: bytes, width: width, height: height)!
}

private func solidImage(width: Int, height: Int, gray: UInt8) -> CGImage {
    let bytes = [UInt8](repeating: gray, count: width * height * 4).enumerated().map { $0.offset % 4 == 3 ? 255 : $0.element }
    return ImageOps.image(fromRGBA: bytes, width: width, height: height)!
}

private func pixel(_ data: (bytes: [UInt8], width: Int, height: Int), _ x: Int, _ y: Int) -> [UInt8] {
    let i = (y * data.width + x) * 4
    return Array(data.bytes[i..<(i + 4)])
}

private func document(width: Int, height: Int, scale: CGFloat, annotations: [Annotation] = []) -> AnnotationDocument {
    AnnotationDocument(capture: Capture(image: noiseImage(width: width, height: height), scale: scale, kind: .area), annotations: annotations)
}

private let red = ColorSwatch.red.color

/// A fresh editor model on a 100 × 80 capture, with its own throwaway defaults suite.
@MainActor
private func makeModel() -> EditorModel {
    let defaults = UserDefaults(suiteName: "GustyAnnotateTests-\(UUID().uuidString)")!
    let capture = Capture(image: noiseImage(width: 100, height: 80), scale: 1, kind: .area)
    return EditorModel(capture: capture, defaults: defaults)
}

// MARK: - Rendering

@Suite struct RenderSizeTests {
    @Test func scaleOneKeepsPixelSize() throws {
        let doc = document(width: 200, height: 100, scale: 1, annotations: [
            .arrow(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 150, y: 80), style: AnnotationStyle(color: red, lineWidth: 4)),
        ])
        let out = try #require(AnnotationRenderer.render(doc))
        #expect(out.width == 200)
        #expect(out.height == 100)
        #expect(AnnotationRenderer.outputPixelSize(of: doc) == CGSize(width: 200, height: 100))
    }

    @Test func scaleTwoRendersAtCapturePixels() throws {
        let doc = document(width: 400, height: 200, scale: 2, annotations: [
            .region(.rectangle, CGRect(x: 20, y: 20, width: 60, height: 40), style: AnnotationStyle(color: red, lineWidth: 3)),
            .text("Hello", at: CGPoint(x: 100, y: 20), style: AnnotationStyle(color: red, fontSize: 18)),
        ])
        #expect(doc.imageBounds.size == CGSize(width: 200, height: 100))
        let out = try #require(AnnotationRenderer.render(doc))
        #expect(out.width == 400)
        #expect(out.height == 200)
    }

    @Test func cropAtScaleTwoProducesPixelRect() throws {
        var doc = document(width: 400, height: 200, scale: 2)
        doc.cropRect = CGRect(x: 10, y: 5, width: 50, height: 30)   // points
        let out = try #require(AnnotationRenderer.render(doc))
        #expect(out.width == 100)
        #expect(out.height == 60)
        #expect(AnnotationRenderer.outputPixelSize(of: doc) == CGSize(width: 100, height: 60))

        // The crop is a straight copy of the source pixels at (20, 10).
        let src = try #require(ImageOps.rgbaBytes(doc.capture.image))
        let dst = try #require(ImageOps.rgbaBytes(out))
        #expect(pixel(dst, 0, 0) == pixel(src, 20, 10))
        #expect(pixel(dst, 99, 59) == pixel(src, 119, 69))
    }

    @Test func untouchedDocumentReturnsOriginalPixels() throws {
        let doc = document(width: 64, height: 48, scale: 1)
        let out = try #require(AnnotationRenderer.render(doc))
        #expect(out === doc.capture.image)
    }

    @Test func everyKindRendersAtScaleTwo() throws {
        let style = AnnotationStyle(color: red, lineWidth: 4, filled: false, fontSize: 20)
        let doc = document(width: 600, height: 400, scale: 2, annotations: [
            .arrow(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 100, y: 60), style: style),
            .line(from: CGPoint(x: 10, y: 100), to: CGPoint(x: 100, y: 100), style: style),
            .region(.rectangle, CGRect(x: 120, y: 10, width: 40, height: 30), style: style),
            .region(.ellipse, CGRect(x: 170, y: 10, width: 40, height: 30), style: style),
            .stroke(.pen, points: [CGPoint(x: 10, y: 150), CGPoint(x: 30, y: 160), CGPoint(x: 60, y: 150)], style: style),
            .stroke(.highlighter, points: [CGPoint(x: 10, y: 180), CGPoint(x: 120, y: 180)],
                    style: AnnotationStyle(color: ColorSwatch.yellow.color, lineWidth: 18)),
            .text("Two\nlines", at: CGPoint(x: 200, y: 100), style: AnnotationStyle(color: red, filled: true, fontSize: 16)),
            .step(at: CGPoint(x: 250, y: 30), style: style),
            .region(.pixelate, CGRect(x: 220, y: 150, width: 40, height: 30)),
            .region(.blur, CGRect(x: 270, y: 150, width: 20, height: 30)),
            .region(.spotlight, CGRect(x: 0, y: 0, width: 150, height: 120)),
        ])
        let out = try #require(AnnotationRenderer.render(doc))
        #expect(out.width == 600 && out.height == 400)
    }
}

// MARK: - Redaction

@Suite struct RedactionTests {
    @Test func pixelateChangesOnlyTheRegion() throws {
        let region = CGRect(x: 30, y: 20, width: 56, height: 42)
        let doc = document(width: 140, height: 100, scale: 1, annotations: [.region(.pixelate, region)])
        let out = try #require(AnnotationRenderer.render(doc))
        let before = try #require(ImageOps.rgbaBytes(doc.capture.image))
        let after = try #require(ImageOps.rgbaBytes(out))

        var changedInside = 0, insideCount = 0, changedOutside = 0
        for y in 0..<100 {
            for x in 0..<140 {
                let inside = region.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                let changed = pixel(before, x, y) != pixel(after, x, y)
                if inside {
                    insideCount += 1
                    if changed { changedInside += 1 }
                } else if changed {
                    changedOutside += 1
                }
            }
        }
        #expect(changedOutside == 0)
        #expect(Double(changedInside) / Double(insideCount) > 0.9)
    }

    @Test func pixelateBlocksAreAtLeastTwelvePoints() throws {
        #expect(RedactionSources.blockPoints >= 12)
        // At scale 2 a block is ≥ 24 pixels: a 24 × 24 pixel square aligned to the grid is uniform.
        let doc = document(width: 96, height: 96, scale: 2, annotations: [.region(.pixelate, CGRect(x: 0, y: 0, width: 48, height: 48))])
        let out = try #require(AnnotationRenderer.render(doc))
        let data = try #require(ImageOps.rgbaBytes(out))
        let reference = pixel(data, 0, 0)
        for y in 0..<24 { for x in 0..<24 { #expect(pixel(data, x, y) == reference) } }
    }

    @Test func blurChangesOnlyTheRegion() throws {
        let region = CGRect(x: 10, y: 10, width: 40, height: 30)
        let doc = document(width: 80, height: 60, scale: 1, annotations: [.region(.blur, region)])
        let out = try #require(AnnotationRenderer.render(doc))
        let before = try #require(ImageOps.rgbaBytes(doc.capture.image))
        let after = try #require(ImageOps.rgbaBytes(out))
        #expect(pixel(before, 5, 5) == pixel(after, 5, 5))
        #expect(pixel(before, 70, 50) == pixel(after, 70, 50))
        #expect(pixel(before, 30, 25) != pixel(after, 30, 25))
    }
}

// MARK: - Crop & backdrop maths

@Suite struct BackdropLayoutTests {
    private func settings(padding: Double, aspect: BackdropAspect = .auto, radius: Double = 12) -> BackdropSettings {
        BackdropSettings(isEnabled: true, fill: .solid(.white), padding: padding, cornerRadius: radius, shadow: false, aspect: aspect)
    }

    @Test func disabledLeavesContentAlone() {
        let layout = BackdropLayout.make(contentSize: CGSize(width: 100, height: 50), settings: BackdropSettings())
        #expect(layout.canvasSize == CGSize(width: 100, height: 50))
        #expect(layout.contentRect == CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    @Test func autoAddsPaddingOnEverySide() {
        let layout = BackdropLayout.make(contentSize: CGSize(width: 100, height: 50), settings: settings(padding: 20))
        #expect(layout.canvasSize == CGSize(width: 140, height: 90))
        #expect(layout.contentRect == CGRect(x: 20, y: 20, width: 100, height: 50))
    }

    @Test func paddingIsClamped() {
        let layout = BackdropLayout.make(contentSize: CGSize(width: 10, height: 10), settings: settings(padding: 500))
        #expect(layout.canvasSize == CGSize(width: 410, height: 410))
        let none = BackdropLayout.make(contentSize: CGSize(width: 10, height: 10), settings: settings(padding: -5))
        #expect(none.canvasSize == CGSize(width: 10, height: 10))
    }

    @Test func squareGrowsTheShortSideAndCentres() {
        let layout = BackdropLayout.make(contentSize: CGSize(width: 100, height: 50), settings: settings(padding: 20, aspect: .square))
        #expect(layout.canvasSize == CGSize(width: 140, height: 140))
        #expect(layout.contentRect.origin == CGPoint(x: 20, y: 45))
    }

    @Test func sixteenByNineAndFourByThree() {
        let wide = BackdropLayout.make(contentSize: CGSize(width: 100, height: 50), settings: settings(padding: 20, aspect: .sixteenByNine))
        #expect(abs(wide.canvasSize.width / wide.canvasSize.height - 16.0 / 9.0) < 1e-9)
        #expect(wide.canvasSize.height == 90)
        #expect(abs(wide.contentRect.midX - wide.canvasSize.width / 2) < 1e-9)

        let tall = BackdropLayout.make(contentSize: CGSize(width: 50, height: 100), settings: settings(padding: 0, aspect: .fourByThree))
        #expect(tall.canvasSize.height == 100)
        #expect(abs(tall.canvasSize.width - 100 * 4 / 3) < 1e-9)
        #expect(abs(tall.contentRect.minX - (tall.canvasSize.width - 50) / 2) < 1e-9)
        // Never shrinks below content + padding.
        #expect(tall.canvasSize.width >= 50)
    }

    @Test func cornerRadiusIsClampedToContent() {
        let layout = BackdropLayout.make(contentSize: CGSize(width: 20, height: 10), settings: settings(padding: 10, radius: 40))
        #expect(layout.cornerRadius == 5)
    }

    @Test func outputSizeCombinesCropBackdropAndScale() {
        var doc = document(width: 400, height: 200, scale: 2)
        doc.cropRect = CGRect(x: 0, y: 0, width: 100, height: 50)
        doc.backdrop = settings(padding: 20)
        #expect(AnnotationRenderer.outputPixelSize(of: doc) == CGSize(width: 280, height: 180))
        doc.backdrop.aspect = .square
        #expect(AnnotationRenderer.outputPixelSize(of: doc) == CGSize(width: 280, height: 280))
    }

    @Test func backdropRenderPlacesImageOnBackground() throws {
        var doc = AnnotationDocument(capture: Capture(image: solidImage(width: 40, height: 20, gray: 0), scale: 2, kind: .area))
        doc.backdrop = BackdropSettings(isEnabled: true, fill: .solid(RGBAColor(red: 1, green: 0, blue: 0)), padding: 10,
                                        cornerRadius: 0, shadow: false, aspect: .auto)
        let out = try #require(AnnotationRenderer.render(doc))
        #expect(out.width == 80 && out.height == 60)
        let data = try #require(ImageOps.rgbaBytes(out))
        #expect(pixel(data, 2, 2) == [255, 0, 0, 255])          // background
        #expect(pixel(data, 40, 30) == [0, 0, 0, 255])          // screenshot centre
        #expect(pixel(data, 20, 20) == [0, 0, 0, 255])          // screenshot top-left corner (10pt × 2)
        #expect(pixel(data, 19, 20) == [255, 0, 0, 255])
    }

    @Test func transparentBackdropKeepsAlpha() throws {
        var doc = AnnotationDocument(capture: Capture(image: solidImage(width: 20, height: 20, gray: 128), scale: 1, kind: .area))
        doc.backdrop = BackdropSettings(isEnabled: true, fill: .none, padding: 10, cornerRadius: 4, shadow: false, aspect: .auto)
        let out = try #require(AnnotationRenderer.render(doc))
        let data = try #require(ImageOps.rgbaBytes(out))
        #expect(pixel(data, 1, 1)[3] == 0)
        #expect(pixel(data, 20, 20)[3] == 255)
    }

    @Test func cropSnapsToPixelGrid() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 50)
        let snapped = CropMath.snapped(CGRect(x: 10.3, y: 4.6, width: 20.2, height: 10.1), imageBounds: bounds, scale: 2)
        for v in [snapped.minX, snapped.minY, snapped.maxX, snapped.maxY] {
            #expect((v * 2).rounded() == v * 2)
        }
        #expect(CropMath.snapped(nil, imageBounds: bounds, scale: 2) == bounds)
        #expect(CropMath.snapped(CGRect(x: -10, y: -10, width: 500, height: 500), imageBounds: bounds, scale: 1) == bounds)
    }
}

// MARK: - Steps

@Suite struct StepNumberTests {
    @Test func numbersFollowCreationOrderAndRenumberAfterDelete() {
        let style = AnnotationStyle()
        let a = Annotation.step(at: .zero, style: style)
        let arrow = Annotation.arrow(from: .zero, to: CGPoint(x: 10, y: 10), style: style)
        let b = Annotation.step(at: CGPoint(x: 5, y: 5), style: style)
        let c = Annotation.step(at: CGPoint(x: 9, y: 9), style: style)
        var list = [a, arrow, b, c]
        var numbers = AnnotationGeometry.stepNumbers(list)
        #expect(numbers[a.id] == 1 && numbers[b.id] == 2 && numbers[c.id] == 3)
        #expect(numbers[arrow.id] == nil)

        list.removeAll { $0.id == b.id }
        numbers = AnnotationGeometry.stepNumbers(list)
        #expect(numbers[a.id] == 1 && numbers[c.id] == 2)
    }
}

// MARK: - Arrow geometry

@Suite struct ArrowGeometryTests {
    @Test func headScalesWithLineWidth() {
        let thin = ArrowGeometry.metrics(lineWidth: 2, length: 400)
        let thick = ArrowGeometry.metrics(lineWidth: 10, length: 400)
        #expect(thick.headLength > thin.headLength)
        #expect(thick.headHalfWidth > thin.headHalfWidth)
        #expect(thick.neckWidth > thin.neckWidth)
        // Tapered: thin tail, wider neck, head wider than the shaft.
        #expect(thick.tailWidth < thick.neckWidth)
        #expect(thick.headHalfWidth * 2 > thick.neckWidth)
    }

    @Test func outlineStartsAtTheTipAndIsSymmetric() {
        let start = CGPoint(x: 0, y: 0), end = CGPoint(x: 200, y: 0)
        let pts = ArrowGeometry.outline(from: start, to: end, lineWidth: 4)
        #expect(pts.count == 7)
        #expect(pts[0] == end)
        #expect(abs(pts[1].y + pts[6].y) < 1e-9)   // barbs mirror each other
        #expect(abs(pts[3].x) < 1e-9 && abs(pts[4].x) < 1e-9)   // tail sits on the start point
        #expect(ArrowGeometry.outline(from: start, to: start, lineWidth: 4).isEmpty)
    }

    @Test func shortArrowsShrinkTheHead() {
        let m = ArrowGeometry.metrics(lineWidth: 10, length: 20)
        #expect(m.headLength <= 20 * 0.6 + 1e-9)
        let full = ArrowGeometry.metrics(lineWidth: 10, length: 1000)
        #expect(m.headLength < full.headLength)
    }
}

// MARK: - Hit testing

@Suite struct HitTestTests {
    let style = AnnotationStyle(color: ColorSwatch.red.color, lineWidth: 4)

    @Test func lineAndArrow() {
        let line = Annotation.line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), style: style)
        #expect(AnnotationGeometry.hitTest(line, at: CGPoint(x: 50, y: 3), tolerance: 2))
        #expect(!AnnotationGeometry.hitTest(line, at: CGPoint(x: 50, y: 20), tolerance: 2))
        #expect(!AnnotationGeometry.hitTest(line, at: CGPoint(x: 120, y: 0), tolerance: 2))

        let arrow = Annotation.arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), style: style)
        // The head is wider than the shaft.
        #expect(AnnotationGeometry.hitTest(arrow, at: CGPoint(x: 88, y: 5), tolerance: 0))
        #expect(!AnnotationGeometry.hitTest(arrow, at: CGPoint(x: 20, y: 8), tolerance: 1))
    }

    @Test func outlinedVersusFilledShapes() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 50)
        let outline = Annotation.region(.rectangle, rect, style: style)
        #expect(AnnotationGeometry.hitTest(outline, at: CGPoint(x: 10, y: 30), tolerance: 2))
        #expect(!AnnotationGeometry.hitTest(outline, at: CGPoint(x: 60, y: 35), tolerance: 2))
        var filledStyle = style
        filledStyle.filled = true
        let filled = Annotation.region(.rectangle, rect, style: filledStyle)
        #expect(AnnotationGeometry.hitTest(filled, at: CGPoint(x: 60, y: 35), tolerance: 2))

        let ellipse = Annotation.region(.ellipse, rect, style: style)
        #expect(AnnotationGeometry.hitTest(ellipse, at: CGPoint(x: 60, y: 10), tolerance: 2))
        #expect(!AnnotationGeometry.hitTest(ellipse, at: CGPoint(x: 12, y: 12), tolerance: 1))
    }

    @Test func strokesTextStepsAndRegions() {
        let pen = Annotation.stroke(.pen, points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 50), CGPoint(x: 100, y: 0)], style: style)
        #expect(AnnotationGeometry.hitTest(pen, at: CGPoint(x: 50, y: 49), tolerance: 2))
        #expect(!AnnotationGeometry.hitTest(pen, at: CGPoint(x: 50, y: 10), tolerance: 2))

        let text = Annotation.text("Label", at: CGPoint(x: 200, y: 200), style: AnnotationStyle(fontSize: 20))
        let box = AnnotationGeometry.frame(of: text)
        #expect(box.width > 20 && box.height > 20)
        #expect(AnnotationGeometry.hitTest(text, at: CGPoint(x: box.midX, y: box.midY), tolerance: 0))
        #expect(!AnnotationGeometry.hitTest(text, at: CGPoint(x: box.maxX + 10, y: box.midY), tolerance: 2))

        let step = Annotation.step(at: CGPoint(x: 50, y: 50), style: AnnotationStyle(fontSize: 16))
        #expect(AnnotationGeometry.hitTest(step, at: CGPoint(x: 55, y: 55), tolerance: 0))
        #expect(!AnnotationGeometry.hitTest(step, at: CGPoint(x: 90, y: 90), tolerance: 2))

        let blur = Annotation.region(.blur, CGRect(x: 0, y: 0, width: 40, height: 40))
        #expect(AnnotationGeometry.hitTest(blur, at: CGPoint(x: 20, y: 20), tolerance: 0))
    }

    @Test func topmostPrefersMarksOverRegions() {
        let blur = Annotation.region(.blur, CGRect(x: 0, y: 0, width: 100, height: 100))
        let line = Annotation.line(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 100, y: 50), style: style)
        // The blur was created later, but marks always draw (and hit) above redactions.
        let hit = AnnotationGeometry.topmost(in: [line, blur], at: CGPoint(x: 50, y: 50), tolerance: 2)
        #expect(hit?.id == line.id)
        let a = Annotation.region(.rectangle, CGRect(x: 0, y: 0, width: 50, height: 50), style: AnnotationStyle(filled: true))
        let b = Annotation.region(.rectangle, CGRect(x: 0, y: 0, width: 50, height: 50), style: AnnotationStyle(filled: true))
        #expect(AnnotationGeometry.topmost(in: [a, b], at: CGPoint(x: 25, y: 25), tolerance: 0)?.id == b.id)
        #expect(AnnotationGeometry.topmost(in: [a, b], at: CGPoint(x: 25, y: 25), tolerance: 0, excluding: b.id)?.id == a.id)
        #expect(AnnotationGeometry.topmost(in: [a, b], at: CGPoint(x: 400, y: 400), tolerance: 2) == nil)
    }

    @Test func handlesForEachGeometry() {
        let arrow = Annotation.arrow(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), style: style)
        #expect(AnnotationGeometry.handles(for: arrow).map(\.kind) == [.start, .end])
        let rect = Annotation.region(.rectangle, CGRect(x: 0, y: 0, width: 10, height: 10), style: style)
        #expect(AnnotationGeometry.handles(for: rect).count == 8)
        #expect(AnnotationGeometry.handles(for: .step(at: .zero, style: style)).isEmpty)
    }
}

// MARK: - Shift constraints

@Suite struct ConstraintTests {
    @Test func angleSnapsToFortyFiveDegrees() {
        let o = CGPoint(x: 10, y: 10)
        #expect(Constrain.angle(from: o, to: CGPoint(x: 110, y: 18)) == CGPoint(x: 110, y: 10))
        #expect(Constrain.angle(from: o, to: CGPoint(x: 13, y: -90)) == CGPoint(x: 10, y: -90))
        let diagonal = Constrain.angle(from: .zero, to: CGPoint(x: 100, y: 90))
        #expect(abs(diagonal.x - diagonal.y) < 1e-9)
        #expect(abs(diagonal.x - 95) < 1e-9)
        let back = Constrain.angle(from: .zero, to: CGPoint(x: -100, y: 4))
        #expect(back == CGPoint(x: -100, y: 0))
        #expect(Constrain.angle(from: o, to: o) == o)
    }

    @Test func squareUsesTheLargerSideAndKeepsDirection() {
        #expect(Constrain.square(from: .zero, to: CGPoint(x: 30, y: -10)) == CGPoint(x: 30, y: -30))
        #expect(Constrain.square(from: CGPoint(x: 5, y: 5), to: CGPoint(x: -5, y: 25)) == CGPoint(x: -15, y: 25))
    }

    @Test func axisKeepsTheDominantDirection() {
        #expect(Constrain.axis(CGVector(dx: 5, dy: -20)) == CGVector(dx: 0, dy: -20))
        #expect(Constrain.axis(CGVector(dx: -12, dy: 3)) == CGVector(dx: -12, dy: 0))
    }

    @Test func resizeHandles() {
        let r = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(AnnotationGeometry.resize(r, handle: .bottomRight, to: CGPoint(x: 20, y: 30), square: false) == CGRect(x: 0, y: 0, width: 20, height: 30))
        #expect(AnnotationGeometry.resize(r, handle: .bottomRight, to: CGPoint(x: 20, y: 30), square: true) == CGRect(x: 0, y: 0, width: 30, height: 30))
        #expect(AnnotationGeometry.resize(r, handle: .top, to: CGPoint(x: 99, y: -5), square: false) == CGRect(x: 0, y: -5, width: 10, height: 15))
        // Dragging past the opposite edge flips instead of producing a negative size.
        #expect(AnnotationGeometry.resize(r, handle: .left, to: CGPoint(x: 15, y: 0), square: false) == CGRect(x: 10, y: 0, width: 5, height: 10))
    }
}

// MARK: - Smoothing & text

@Suite struct StrokeAndTextTests {
    @Test func smoothingKeepsEndpoints() {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 8), CGPoint(x: 20, y: -6), CGPoint(x: 30, y: 0)]
        let smooth = StrokeSmoothing.smooth(pts)
        #expect(smooth.count == pts.count)
        #expect(smooth.first == pts.first && smooth.last == pts.last)
        #expect(abs(smooth[1].y) < abs(pts[1].y))
    }

    @Test func textBoxGrowsWithFontSizeAndLines() {
        let small = TextLayout.boxSize(text: "Hello", fontSize: 12)
        let large = TextLayout.boxSize(text: "Hello", fontSize: 32)
        #expect(large.width > small.width && large.height > small.height)
        let twoLines = TextLayout.boxSize(text: "Hello\nWorld", fontSize: 12)
        #expect(twoLines.height > small.height * 1.5)
        #expect(TextLayout.boxSize(text: "", fontSize: 12).height > 0)
    }

    @Test func swatchMatchingIgnoresAlpha() {
        #expect(ColorSwatch.matching(ColorSwatch.purple.color.withAlpha(0.4)) == .purple)
        #expect(ColorSwatch.matching(RGBAColor(red: 0.3, green: 0.3, blue: 0.3)) == nil)
    }

    @Test func contrastingColours() {
        #expect(ColorSwatch.yellow.color.contrasting.luminance < 0.1)
        #expect(ColorSwatch.blue.color.contrasting == .white)
        #expect(ColorSwatch.red.color.contrasting == .white)
        #expect(ColorSwatch.black.color.contrasting == .white)
        #expect(ColorSwatch.white.color.contrasting.luminance < 0.1)
    }
}

// MARK: - Editor model (undo, steps, styles)

@MainActor
@Suite struct EditorModelTests {
    @Test func addUndoRedoAndEditedState() {
        let model = makeModel()
        #expect(!model.isEdited)
        model.add(.arrow(from: .zero, to: CGPoint(x: 50, y: 50), style: AnnotationStyle()))
        #expect(model.content.annotations.count == 1)
        #expect(model.isEdited)
        #expect(model.undoManager.undoActionName == "Add Arrow")
        model.undo()
        #expect(model.content.annotations.isEmpty)
        #expect(!model.isEdited)
        #expect(model.selectedID == nil)
        model.redo()
        #expect(model.content.annotations.count == 1)
        model.markSaved()
        #expect(!model.isEdited)
    }

    @Test func deleteStepRenumbersAndUndoRestores() {
        let model = makeModel()
        let steps = (0..<3).map { Annotation.step(at: CGPoint(x: $0 * 20, y: 10), style: AnnotationStyle()) }
        steps.forEach { model.add($0) }
        model.select(steps[1].id)
        model.deleteSelection()
        #expect(model.undoManager.undoActionName == "Delete Step")
        var numbers = AnnotationGeometry.stepNumbers(model.content.annotations)
        #expect(numbers[steps[2].id] == 2)
        model.undo()
        numbers = AnnotationGeometry.stepNumbers(model.content.annotations)
        #expect(numbers[steps[1].id] == 2 && numbers[steps[2].id] == 3)
    }

    @Test func gestureCommitsOneUndoStep() {
        let model = makeModel()
        let a = Annotation.region(.rectangle, CGRect(x: 0, y: 0, width: 10, height: 10), style: AnnotationStyle())
        model.add(a)
        let snapshot = model.content
        for dx in 1...5 {
            model.updateLive { $0.annotations[0] = a.translated(by: CGVector(dx: CGFloat(dx), dy: 0)) }
        }
        model.commit(from: snapshot, actionName: "Move Rectangle")
        #expect(model.content.annotations[0].rect.minX == 5)
        model.undo()
        #expect(model.content.annotations[0].rect.minX == 0)
    }

    @Test func styleChangeAppliesToSelectionAndIsUndoable() {
        let model = makeModel()
        let a = Annotation.line(from: .zero, to: CGPoint(x: 30, y: 0), style: AnnotationStyle(color: ColorSwatch.red.color))
        model.add(a)
        model.select(a.id)
        model.setColor(ColorSwatch.blue.color)
        #expect(model.content.annotations[0].style.color == ColorSwatch.blue.color)
        #expect(model.undoManager.undoActionName == "Change Colour")
        #expect(model.style(for: .line).color == ColorSwatch.blue.color)
        model.undo()
        #expect(model.content.annotations[0].style.color == ColorSwatch.red.color)
    }

    @Test func cropIsNonDestructiveAndUndoable() {
        let model = makeModel()
        model.tool = .crop
        #expect(model.isCropping)
        model.setCropDraft(CGRect(x: 10, y: 10, width: 40, height: 30))
        model.applyCrop()
        #expect(!model.isCropping)
        #expect(model.content.cropRect == CGRect(x: 10, y: 10, width: 40, height: 30))
        #expect(model.undoManager.undoActionName == "Crop")
        #expect(model.outputPixelSize == CGSize(width: 40, height: 30))
        model.undo()
        #expect(model.content.cropRect == nil)
        #expect(model.outputPixelSize == CGSize(width: 100, height: 80))
    }

    @Test func textSessionIsOneUndoStepAndEmptyTextDisappears() {
        let model = makeModel()
        let t = Annotation.text("", at: CGPoint(x: 5, y: 5), style: AnnotationStyle())
        model.beginTextEditing(t, isNew: true)
        model.updateEditingText("Hi")
        model.setFontSize(30)
        model.endTextEditing(commit: true)
        #expect(model.content.annotations.first?.text == "Hi")
        #expect(model.content.annotations.first?.style.fontSize == 30)
        #expect(model.undoManager.undoActionName == "Add Text")
        model.undo()
        #expect(model.content.annotations.isEmpty)

        let empty = Annotation.text("", at: .zero, style: AnnotationStyle())
        model.beginTextEditing(empty, isNew: true)
        model.endTextEditing(commit: true)
        #expect(model.content.annotations.isEmpty)
    }

    @Test func nudgesCoalesce() {
        let model = makeModel()
        let a = Annotation.step(at: CGPoint(x: 10, y: 10), style: AnnotationStyle())
        model.add(a)
        model.select(a.id)
        model.nudgeSelection(dx: 1, dy: 0)
        model.nudgeSelection(dx: 1, dy: 0)
        model.nudgeSelection(dx: 0, dy: 10)
        #expect(model.content.annotations[0].rect.origin == CGPoint(x: 12, y: 20))
        model.undo()
        #expect(model.content.annotations[0].rect.origin == CGPoint(x: 10, y: 10))
    }

    @Test func toolStylesAndBackdropArePersistedUnderAnnotateKeys() throws {
        let suite = "GustyAnnotateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = Capture(image: noiseImage(width: 40, height: 40), scale: 1, kind: .area)

        let first = EditorModel(capture: capture, defaults: defaults)
        first.tool = .rectangle
        first.setColor(ColorSwatch.green.color)
        first.setLineWidth(9)
        first.setFilled(true)
        first.updateBackdrop(key: "fill") { $0.fill = .gradient(.ember); $0.isEnabled = true; $0.padding = 120 }
        #expect(defaults.data(forKey: "annotate.style.rectangle") != nil)
        #expect(defaults.data(forKey: "annotate.backdrop") != nil)
        #expect(defaults.string(forKey: "annotate.tool") == "rectangle")

        let second = EditorModel(capture: capture, defaults: defaults)
        #expect(second.tool == .rectangle)
        let style = second.style(for: .rectangle)
        #expect(style.color == ColorSwatch.green.color && style.lineWidth == 9 && style.filled)
        #expect(second.style(for: .arrow) == EditorTool.arrow.defaultStyle)
        // The look is remembered, but every editor starts without a backdrop.
        #expect(second.backdrop.fill == .gradient(.ember) && second.backdrop.padding == 120)
        #expect(!second.backdrop.isEnabled)
    }

    @Test func backdropSliderChangesCoalesceIntoOneUndo() {
        let model = makeModel()
        for p in stride(from: 10.0, through: 90.0, by: 10) {
            model.updateBackdrop(key: "padding") { $0.padding = p; $0.isEnabled = true }
        }
        #expect(model.backdrop.padding == 90)
        #expect(model.outputPixelSize == CGSize(width: 280, height: 260))
        model.undo()
        #expect(!model.backdrop.isEnabled)
        #expect(model.outputPixelSize == CGSize(width: 100, height: 80))
    }

    @Test func editedCaptureDropsSourceRectOnlyWhenSizeChanges() {
        let original = Capture(image: noiseImage(width: 40, height: 20), scale: 2, kind: .window,
                               sourceRect: CGRect(x: 100, y: 100, width: 20, height: 10), appName: "Notes")
        let same = EditorExporter.editedCapture(from: original, image: noiseImage(width: 40, height: 20))
        #expect(same.kind == .edited && same.sourceRect == original.sourceRect && same.scale == 2 && same.appName == "Notes")
        #expect(same.id != original.id)
        let cropped = EditorExporter.editedCapture(from: original, image: noiseImage(width: 20, height: 20))
        #expect(cropped.sourceRect == nil)
    }

    @Test func duplicateAddsOffsetCopy() {
        let model = makeModel()
        let a = Annotation.step(at: CGPoint(x: 10, y: 10), style: AnnotationStyle())
        model.add(a)
        model.duplicateSelection()
        #expect(model.content.annotations.count == 2)
        #expect(model.selectedID == model.content.annotations[1].id)
        #expect(model.content.annotations[1].rect.origin == CGPoint(x: 22, y: 22))
        #expect(AnnotationGeometry.stepNumbers(model.content.annotations)[model.content.annotations[1].id] == 2)
    }
}

// MARK: - Translucent captures, crops and drawing-tool hits

/// Opaque black "glyph" stripes on a fully transparent background, like text on a see-through window.
private func glyphsOnTransparent(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width where (x / 2 + y / 3) % 3 == 0 {
            bytes[(y * width + x) * 4 + 3] = 255   // opaque black (premultiplied RGB stays 0)
        }
    }
    return ImageOps.image(fromRGBA: bytes, width: width, height: height)!
}

@Suite struct TranslucentRedactionTests {
    @Test func pixelateReplacesTranslucentPixelsInsteadOfBlendingOverThem() throws {
        let base = glyphsOnTransparent(width: 56, height: 56)
        let doc = AnnotationDocument(capture: Capture(image: base, scale: 1, kind: .window),
                                     annotations: [.region(.pixelate, CGRect(x: 0, y: 0, width: 56, height: 56))])
        let out = try #require(AnnotationRenderer.render(doc))
        let data = try #require(ImageOps.rgbaBytes(out))
        // 14 px blocks anchored at the top-left: nothing inside a block may follow the glyphs.
        for by in 0..<4 {
            for bx in 0..<4 {
                let reference = pixel(data, bx * 14 + 1, by * 14 + 1)
                #expect(reference[3] == 255)
                for y in (by * 14 + 1)..<(by * 14 + 13) {
                    for x in (bx * 14 + 1)..<(bx * 14 + 13) where pixel(data, x, y) != reference {
                        Issue.record("Pixel (\(x), \(y)) differs inside its block: the original shows through")
                    }
                }
            }
        }
    }

    @Test func blurOverTransparencyIsOpaqueAndHasNoResidue() throws {
        let base = glyphsOnTransparent(width: 60, height: 40)
        let region = CGRect(x: 10, y: 8, width: 30, height: 20)
        let doc = AnnotationDocument(capture: Capture(image: base, scale: 1, kind: .pasted), annotations: [.region(.blur, region)])
        let out = try #require(AnnotationRenderer.render(doc))
        let source = try #require(RedactionSources.blur(base, scale: 1))
        let rendered = try #require(ImageOps.rgbaBytes(out))
        let expected = try #require(ImageOps.rgbaBytes(source))
        for y in 8..<28 {
            for x in 10..<40 {
                let got = pixel(rendered, x, y), want = pixel(expected, x, y)
                #expect(got[3] == 255)
                #expect(zip(got, want).allSatisfy { abs(Int($0) - Int($1)) <= 1 }, "(\(x), \(y)): \(got) vs \(want)")
            }
        }
        // Outside the region the transparency is untouched.
        let original = try #require(ImageOps.rgbaBytes(base))
        #expect(pixel(rendered, 2, 2) == pixel(original, 2, 2))
    }
}

@Suite struct CompactCropTests {
    @Test func croppedRendersDoNotKeepTheFullImageAlive() throws {
        var doc = document(width: 400, height: 200, scale: 2)
        doc.cropRect = CGRect(x: 10, y: 5, width: 50, height: 30)
        // `cropping(to:)` would share the 400 px source rows (1600+ bytes each).
        let plain = try #require(AnnotationRenderer.render(doc))
        #expect(plain.width == 100 && plain.height == 60)
        #expect(plain.bytesPerRow <= plain.width * 4 + 64)

        doc.annotations = [.region(.rectangle, CGRect(x: 20, y: 10, width: 10, height: 10), style: AnnotationStyle(color: red, filled: true))]
        let annotated = try #require(AnnotationRenderer.render(doc))
        #expect(annotated.width == 100 && annotated.height == 60)
        #expect(annotated.bytesPerRow <= annotated.width * 4 + 64)
        // The rectangle (points 20…30 × 10…20) lands at pixels 20…40 × 10…30 of the crop.
        let data = try #require(ImageOps.rgbaBytes(annotated))
        let centre = pixel(data, 30, 20)
        #expect(zip(centre, [255, 59, 48, 255] as [UInt8]).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "\(centre)")
        let src = try #require(ImageOps.rgbaBytes(doc.capture.image))
        #expect(pixel(data, 2, 50) == pixel(src, 22, 60))   // untouched pixels are a straight copy
    }
}

@Suite struct DrawingToolHitTests {
    let style = AnnotationStyle(color: ColorSwatch.red.color, lineWidth: 4)

    @Test func regionsAreOnlyPickedUpByTheirEdgesWhileDrawing() {
        let spot = Annotation.region(.spotlight, CGRect(x: 0, y: 0, width: 200, height: 100))
        let inside = CGPoint(x: 100, y: 50), edge = CGPoint(x: 199, y: 50)
        #expect(AnnotationGeometry.hitTest(spot, at: inside, tolerance: 3, mode: .select))
        #expect(!AnnotationGeometry.hitTest(spot, at: inside, tolerance: 3, mode: .draw))
        #expect(AnnotationGeometry.hitTest(spot, at: edge, tolerance: 3, mode: .draw))
        let pixelate = Annotation.region(.pixelate, CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(!AnnotationGeometry.hitTest(pixelate, at: inside, tolerance: 3, mode: .draw))
    }

    @Test func filledShapesAndHighlightsDoNotSwallowNewMarks() {
        var filled = style
        filled.filled = true
        let box = Annotation.region(.rectangle, CGRect(x: 10, y: 10, width: 100, height: 50), style: filled)
        #expect(AnnotationGeometry.hitTest(box, at: CGPoint(x: 60, y: 35), tolerance: 2, mode: .select))
        #expect(!AnnotationGeometry.hitTest(box, at: CGPoint(x: 60, y: 35), tolerance: 2, mode: .draw))
        #expect(AnnotationGeometry.hitTest(box, at: CGPoint(x: 10, y: 35), tolerance: 2, mode: .draw))

        let highlight = Annotation.stroke(.highlighter, points: [CGPoint(x: 0, y: 20), CGPoint(x: 200, y: 20)],
                                          style: AnnotationStyle(color: ColorSwatch.yellow.color, lineWidth: 18))
        #expect(AnnotationGeometry.hitTest(highlight, at: CGPoint(x: 50, y: 30), tolerance: 5, mode: .select))
        #expect(!AnnotationGeometry.hitTest(highlight, at: CGPoint(x: 50, y: 30), tolerance: 5, mode: .draw))
    }

    @Test func marksStillGrabbableWhileDrawing() {
        let arrow = Annotation.arrow(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 120, y: 20), style: style)
        let text = Annotation.text("Label", at: CGPoint(x: 50, y: 60), style: AnnotationStyle(fontSize: 20))
        let step = Annotation.step(at: CGPoint(x: 150, y: 80), style: AnnotationStyle(fontSize: 16))
        let spot = Annotation.region(.spotlight, CGRect(x: 0, y: 0, width: 200, height: 100))
        let all = [spot, arrow, text, step]
        #expect(AnnotationGeometry.topmost(in: all, at: CGPoint(x: 70, y: 21), tolerance: 2, mode: .draw)?.id == arrow.id)
        let box = AnnotationGeometry.frame(of: text)
        #expect(AnnotationGeometry.topmost(in: all, at: CGPoint(x: box.midX, y: box.midY), tolerance: 2, mode: .draw)?.id == text.id)
        #expect(AnnotationGeometry.topmost(in: all, at: CGPoint(x: 152, y: 81), tolerance: 2, mode: .draw)?.id == step.id)
        // Empty space inside the spotlight starts a new mark…
        #expect(AnnotationGeometry.topmost(in: all, at: CGPoint(x: 100, y: 40), tolerance: 2, mode: .draw) == nil)
        // …while the Select tool (or ⌘) still picks the spotlight up there.
        #expect(AnnotationGeometry.topmost(in: all, at: CGPoint(x: 100, y: 40), tolerance: 2, mode: .select)?.id == spot.id)
    }
}

// MARK: - Editor sessions, saving, sharing and menus

@MainActor
private final class TextSessionObserver: EditorModelObserver {
    var ended = 0
    func editorTextEditingDidEnd() { ended += 1 }
}

@MainActor
@Suite struct EditorWorkflowTests {
    @Test func backdropChangeWhileTypingIsItsOwnUndoStep() {
        let model = makeModel()
        let observer = TextSessionObserver()
        model.addObserver(observer)
        model.beginTextEditing(.text("", at: CGPoint(x: 5, y: 5), style: AnnotationStyle()), isNew: true)
        model.updateEditingText("Hello")
        model.setFontSize(30)   // restyling the text itself stays in the typing session
        #expect(model.editingTextID != nil)

        model.updateBackdrop(key: "enabled") { $0.isEnabled = true }
        #expect(model.editingTextID == nil)
        #expect(observer.ended == 1)   // tells the canvas to take its text field down
        #expect(model.backdrop.isEnabled)
        #expect(model.undoManager.undoActionName == "Change Backdrop")

        model.endTextEditing(commit: false)   // a late Esc can't take the backdrop with it
        #expect(model.backdrop.isEnabled)
        #expect(model.content.annotations.first?.text == "Hello")

        model.undo()
        #expect(!model.backdrop.isEnabled)
        #expect(model.content.annotations.first?.text == "Hello")
        #expect(model.content.annotations.first?.style.fontSize == 30)
        #expect(model.undoManager.undoActionName == "Add Text")
        model.undo()
        #expect(model.content.annotations.isEmpty)
    }

    @Test func onlyTheEditedTextFoldsIntoTheSession() {
        let a = Annotation.text("A", at: .zero, style: AnnotationStyle())
        let b = Annotation.step(at: CGPoint(x: 9, y: 9), style: AnnotationStyle())
        let old = EditorContent(annotations: [a, b])
        var restyled = old
        restyled.annotations[0].style.fontSize = 40
        #expect(EditorModel.changes(from: old, to: restyled, onlyTouch: a.id))
        var moved = old
        moved.annotations[1] = b.translated(by: CGVector(dx: 1, dy: 0))
        #expect(!EditorModel.changes(from: old, to: moved, onlyTouch: a.id))
        var framed = old
        framed.backdrop.isEnabled = true
        #expect(!EditorModel.changes(from: old, to: framed, onlyTouch: a.id))
    }

    @Test func unappliedCropCountsAsAnUnsavedChange() {
        let model = makeModel()
        model.tool = .crop
        #expect(!model.hasUnsavedChanges)   // the frame still covers the whole image
        model.setCropDraft(CGRect(x: 10, y: 10, width: 40, height: 30))
        #expect(model.hasPendingCrop && model.hasUnsavedChanges && !model.isEdited)
        model.resetCropDraft()
        #expect(!model.hasUnsavedChanges)
        model.setCropDraft(CGRect(x: 10, y: 10, width: 40, height: 30))
        model.applyCrop()
        #expect(!model.hasPendingCrop && model.isEdited)
        model.markSaved()
        model.tool = .crop   // re-entering crop with the frame where it was is not a change
        #expect(!model.hasUnsavedChanges)
    }

    @Test func newMarksOnlyGoOnTheVisibleImage() {
        let model = makeModel()
        #expect(model.isOnVisibleImage(CGPoint(x: 50, y: 40)))
        #expect(!model.isOnVisibleImage(CGPoint(x: -10, y: 40)))
        #expect(!model.isOnVisibleImage(CGPoint(x: 104, y: 40)))
        #expect(model.isOnVisibleImage(CGPoint(x: 104, y: 40), tolerance: 5))
        model.tool = .crop
        model.setCropDraft(CGRect(x: 10, y: 10, width: 40, height: 30))
        model.applyCrop()
        #expect(!model.isOnVisibleImage(CGPoint(x: 5, y: 5)))
        #expect(model.isOnVisibleImage(CGPoint(x: 20, y: 20)))
    }

    @Test func historyEntryKeepsOneIDAndTheSaveDate() {
        let original = Capture(image: noiseImage(width: 40, height: 20), scale: 2, kind: .window,
                               date: Date(timeIntervalSince1970: 0), appName: "Notes")
        let first = EditorExporter.editedCapture(from: original, image: noiseImage(width: 40, height: 20))
        let second = EditorExporter.editedCapture(from: original, image: noiseImage(width: 20, height: 20))
        #expect(first.id != second.id)   // renders differ…
        let id = UUID(), saved = Date()
        let a = EditorExporter.historyCapture(from: first, id: id, date: saved)
        let b = EditorExporter.historyCapture(from: second, id: id, date: saved.addingTimeInterval(5))
        #expect(a.id == id && b.id == id)   // …but every save updates the same History entry
        #expect(a.date == saved && b.date == saved.addingTimeInterval(5))
        #expect(a.kind == .edited && a.scale == 2 && a.appName == "Notes" && a.image === first.image)
    }

    @Test func dragAndShareWaitForOneBackgroundJob() async throws {
        let model = makeModel()
        model.add(.arrow(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 60, y: 40), style: AnnotationStyle()))
        let exporter = EditorExporter(model: model)
        exporter.prepareTemporaryFile()
        // Each render gets its own capture id (and so its own file), so equal URLs mean one job.
        let now = try #require(exporter.temporaryFileNow())
        let shared = try #require(await exporter.temporaryFile())
        #expect(now == shared)
        #expect(FileManager.default.fileExists(atPath: now.path))
        #expect(exporter.dragPreview != nil)

        model.add(.step(at: CGPoint(x: 20, y: 20), style: AnnotationStyle()))
        let next = try #require(await exporter.temporaryFile())
        #expect(next != now)
        for url in [now, next] { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    @Test func escapeFinishesTypingAndKeepsTheText() {
        let editor = InlineTextEditor(annotation: .text("Hi", at: .zero, style: AnnotationStyle()))
        var commits = 0
        editor.onCommit = { commits += 1 }
        editor.cancelOperation(nil)
        #expect(commits == 1)
        #expect(editor.textView(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(commits == 2)
    }

    @Test func menusListTheEditorCommandsWithTheirShortcuts() {
        func entry(_ item: NSMenuItem) -> String { "\(item.title)|\(item.keyEquivalent)|\(item.keyEquivalentModifierMask.rawValue)" }
        let command = NSEvent.ModifierFlags.command.rawValue
        let commandShift = NSEvent.ModifierFlags([.command, .shift]).rawValue
        let canvas = EditorCommands.canvasMenu().items.filter { !$0.isSeparatorItem }.map(entry)
        let expectedCanvas: [String] = [
            "Duplicate|d|\(command)", "Delete|\u{8}|0", "Copy Image|c|\(command)",
            "Zoom In|+|\(command)", "Zoom Out|-|\(command)", "Zoom to Fit|0|\(command)", "Actual Size|1|\(command)",
        ]
        #expect(canvas == expectedCanvas)
        let save = EditorCommands.saveMenu(target: NSObject()).items.map(entry)
        let expectedSave: [String] = ["Save|s|\(command)", "Save As…|s|\(commandShift)"]
        #expect(save == expectedSave)
    }
}
