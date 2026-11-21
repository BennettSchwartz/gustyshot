import CoreGraphics
import Testing
@testable import GustyCapture

@Suite struct SelectionRectTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private func rect(_ a: CGPoint, _ c: CGPoint, square: Bool = false, center: Bool = false, in bounds: CGRect? = nil) -> CGRect {
        SelectionMath.selectionRect(anchor: a, current: c, square: square, fromCenter: center, bounds: bounds ?? screen)
    }

    @Test func plainDragInEveryDirection() {
        #expect(rect(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250)) == CGRect(x: 100, y: 100, width: 200, height: 150))
        #expect(rect(CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 200)) == CGRect(x: 100, y: 200, width: 200, height: 100))
        #expect(rect(CGPoint(x: 300, y: 100), CGPoint(x: 250, y: 400)) == CGRect(x: 250, y: 100, width: 50, height: 300))
    }

    @Test func zeroLengthDragIsEmpty() {
        let r = rect(CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 50))
        #expect(r.width == 0 && r.height == 0)
        #expect(!SelectionMath.isCapturable(r))
    }

    @Test func shiftMakesASquareInTheDragDirection() {
        #expect(rect(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 150), square: true)
                == CGRect(x: 100, y: 100, width: 200, height: 200))
        #expect(rect(CGPoint(x: 500, y: 500), CGPoint(x: 450, y: 300), square: true)
                == CGRect(x: 300, y: 300, width: 200, height: 200))
    }

    @Test func optionDrawsFromTheCentre() {
        #expect(rect(CGPoint(x: 500, y: 500), CGPoint(x: 600, y: 550), center: true)
                == CGRect(x: 400, y: 450, width: 200, height: 100))
        // Direction doesn't matter from the centre.
        #expect(rect(CGPoint(x: 500, y: 500), CGPoint(x: 400, y: 450), center: true)
                == CGRect(x: 400, y: 450, width: 200, height: 100))
    }

    @Test func shiftAndOptionTogether() {
        #expect(rect(CGPoint(x: 500, y: 500), CGPoint(x: 520, y: 600), square: true, center: true)
                == CGRect(x: 400, y: 400, width: 200, height: 200))
    }

    @Test func dragIsConfinedToTheScreen() {
        #expect(rect(CGPoint(x: 100, y: 100), CGPoint(x: 2000, y: -50))
                == CGRect(x: 100, y: 0, width: 1340, height: 100))
    }

    @Test func constrainedSelectionsStayConstrainedAtEdges() {
        // Square near the right edge stops growing instead of being cut into a rectangle.
        let sq = rect(CGPoint(x: 1400, y: 100), CGPoint(x: 1500, y: 300), square: true)
        #expect(sq == CGRect(x: 1400, y: 100, width: 40, height: 40))
        // Centred selection near the left edge stays centred on the anchor.
        let c = rect(CGPoint(x: 100, y: 450), CGPoint(x: 300, y: 500), center: true)
        #expect(c == CGRect(x: 0, y: 400, width: 200, height: 100))
        #expect(c.midX == 100 && c.midY == 450)
    }

    @Test func resultIsInWholePoints() {
        let r = rect(CGPoint(x: 10.4, y: 10.6), CGPoint(x: 20.5, y: 30.2))
        #expect(r == CGRect(x: 10, y: 11, width: 11, height: 19))
        #expect(r == r.integral)
    }

    @Test func pointerNearAnEdgeSnapsOntoIt() {
        // The pointer can't reach x = 1440 or y = 0 exactly; within a point counts as the edge.
        let r = rect(CGPoint(x: 100, y: 100), CGPoint(x: 1439.2, y: 0.6))
        #expect(r == CGRect(x: 100, y: 0, width: 1340, height: 100))
    }

    @Test func worksOnASecondaryScreenWithNegativeOrigin() {
        let left = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
        let r = rect(CGPoint(x: -100, y: 0), CGPoint(x: 400, y: -500), in: left)
        #expect(r == CGRect(x: -100, y: -180, width: 100, height: 180))
        #expect(left.contains(r))
    }
}

@Suite struct SelectionInteractionTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func clickThreshold() {
        #expect(!SelectionMath.exceedsClickThreshold(from: .zero, to: CGPoint(x: 3, y: 3)))
        #expect(!SelectionMath.exceedsClickThreshold(from: .zero, to: CGPoint(x: -3.9, y: 2)))
        #expect(SelectionMath.exceedsClickThreshold(from: .zero, to: CGPoint(x: 4, y: 0)))
        #expect(SelectionMath.exceedsClickThreshold(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10, y: 30)))
    }

    @Test func translateKeepsTheRectOnScreen() {
        let r = CGRect(x: 100, y: 100, width: 200, height: 100)
        #expect(SelectionMath.translate(r, by: CGPoint(x: 50, y: -20), within: screen) == CGRect(x: 150, y: 80, width: 200, height: 100))
        #expect(SelectionMath.translate(r, by: CGPoint(x: 2000, y: 0), within: screen).minX == 1240)
        #expect(SelectionMath.translate(r, by: CGPoint(x: -500, y: -500), within: screen).origin == .zero)
        // A rect as large as the screen can't move.
        #expect(SelectionMath.translate(screen, by: CGPoint(x: 30, y: 30), within: screen) == screen)
    }

    @Test func spaceMoveShiftsAnchorAndCurrentTogether() {
        let anchor = CGPoint(x: 100, y: 100), current = CGPoint(x: 300, y: 250)
        let rect = SelectionMath.selectionRect(anchor: anchor, current: current, square: false, fromCenter: false, bounds: screen)
        let moved = SelectionMath.movedDrag(anchor: anchor, current: current, rect: rect, by: CGPoint(x: 40, y: -30), within: screen)
        #expect(moved.anchor == CGPoint(x: 140, y: 70))
        #expect(moved.current == CGPoint(x: 340, y: 220))
        let after = SelectionMath.selectionRect(anchor: moved.anchor, current: moved.current, square: false, fromCenter: false, bounds: screen)
        #expect(after.size == rect.size)
        // Stops at the screen edge without changing size.
        let clamped = SelectionMath.movedDrag(anchor: anchor, current: current, rect: rect, by: CGPoint(x: -500, y: 0), within: screen)
        #expect(clamped.anchor.x == 0 && clamped.current.x == 200)
    }

    @Test func clampingACaptureRectToTheScreen() {
        #expect(SelectionMath.clampedCaptureRect(CGRect(x: -100, y: 50, width: 300, height: 200), to: screen)
                == CGRect(x: 0, y: 50, width: 200, height: 200))
        #expect(SelectionMath.clampedCaptureRect(CGRect(x: 10.5, y: 10.5, width: 100, height: 100), to: screen)
                == CGRect(x: 10, y: 10, width: 101, height: 101))
        #expect(SelectionMath.clampedCaptureRect(CGRect(x: 2000, y: 0, width: 100, height: 100), to: screen) == nil)
        #expect(SelectionMath.clampedCaptureRect(.null, to: screen) == nil)
        // Negative widths are standardised first.
        #expect(SelectionMath.clampedCaptureRect(CGRect(x: 300, y: 300, width: -100, height: -100), to: screen)
                == CGRect(x: 200, y: 200, width: 100, height: 100))
    }

    @Test func clampPointerStaysWhereThePointerCanGo() {
        let p = SelectionMath.clampPointer(CGPoint(x: 5000, y: -5), to: screen)
        #expect(p == CGPoint(x: 1439, y: 1))
        #expect(SelectionMath.clampPointer(CGPoint(x: 20, y: 30), to: screen) == CGPoint(x: 20, y: 30))
    }

    @Test func hitTestingHandlesAndInterior() {
        let r = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(SelectionMath.hitTest(CGPoint(x: 102, y: 398), rect: r) == .handle(.topLeft))
        #expect(SelectionMath.hitTest(CGPoint(x: 499, y: 101), rect: r) == .handle(.bottomRight))
        #expect(SelectionMath.hitTest(CGPoint(x: 300, y: 405), rect: r) == .handle(.top))
        #expect(SelectionMath.hitTest(CGPoint(x: 96, y: 250), rect: r) == .handle(.left))
        #expect(SelectionMath.hitTest(CGPoint(x: 300, y: 250), rect: r) == .inside)
        #expect(SelectionMath.hitTest(CGPoint(x: 50, y: 50), rect: r) == nil)
        #expect(SelectionMath.hitTest(CGPoint(x: 300, y: 250), rect: .zero) == nil)
    }

    @Test func resizingWithHandles() {
        let r = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(SelectionMath.resize(r, handle: .bottomRight, to: CGPoint(x: 600, y: 50), bounds: screen)
                == CGRect(x: 100, y: 50, width: 500, height: 350))
        #expect(SelectionMath.resize(r, handle: .left, to: CGPoint(x: 150, y: 999), bounds: screen)
                == CGRect(x: 150, y: 100, width: 350, height: 300))
        #expect(SelectionMath.resize(r, handle: .top, to: CGPoint(x: 0, y: 2000), bounds: screen)
                == CGRect(x: 100, y: 100, width: 400, height: 800))
        // Never flips or collapses below the minimum size.
        let tiny = SelectionMath.resize(r, handle: .topRight, to: CGPoint(x: 0, y: 0), bounds: screen, minSize: 8)
        #expect(tiny == CGRect(x: 100, y: 100, width: 8, height: 8))
    }

    @Test func keyboardResize() {
        let r = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(SelectionMath.resizeBy(r, dw: 10, dh: -10, bounds: screen) == CGRect(x: 100, y: 100, width: 410, height: 290))
        #expect(SelectionMath.resizeBy(r, dw: 5000, dh: 0, bounds: screen).maxX == 1440)
        #expect(SelectionMath.resizeBy(r, dw: -5000, dh: -5000, bounds: screen).size == CGSize(width: 8, height: 8))
    }

    @Test func defaultSelectionIsCentred() {
        let r = SelectionMath.defaultSelection(in: screen)
        #expect(r == CGRect(x: 360, y: 225, width: 720, height: 450))
    }

    @Test func hudGoesBelowThenAboveThenInside() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 200, height: 40)
        let mid = CGRect(x: 400, y: 400, width: 300, height: 200)
        let below = SelectionMath.hudOrigin(size: size, near: mid, in: bounds, gap: 10)
        #expect(below == CGPoint(x: 450, y: 350))

        let atBottom = CGRect(x: 400, y: 10, width: 300, height: 200)
        #expect(SelectionMath.hudOrigin(size: size, near: atBottom, in: bounds, gap: 10).y == 220)

        let full = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let inside = SelectionMath.hudOrigin(size: size, near: full, in: bounds, gap: 10)
        #expect(inside.y == 10)
        #expect(bounds.contains(CGRect(origin: inside, size: size)))

        // Leading alignment and horizontal clamping.
        let nearRight = CGRect(x: 1400, y: 400, width: 40, height: 40)
        let leading = SelectionMath.hudOrigin(size: size, near: nearRight, in: bounds, gap: 10, alignment: .leading)
        let expectedLeadingX: CGFloat = 1440 - 8 - 200
        #expect(leading.x == expectedLeadingX)
    }

    @Test func loupeFlipsAwayFromEdges() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 132, height: 154)
        #expect(SelectionMath.loupeOrigin(pointer: CGPoint(x: 500, y: 500), size: size, in: bounds, offset: 20)
                == CGPoint(x: 520, y: 326))
        let nearRight = SelectionMath.loupeOrigin(pointer: CGPoint(x: 1400, y: 500), size: size, in: bounds, offset: 20)
        let expectedNearRightX: CGFloat = 1400 - 20 - 132
        #expect(nearRight.x == expectedNearRightX)
        let nearBottom = SelectionMath.loupeOrigin(pointer: CGPoint(x: 500, y: 50), size: size, in: bounds, offset: 20)
        #expect(nearBottom.y == 70)
    }

    @Test func trailingAlignment() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 100, height: 24)
        let r = CGRect(x: 400, y: 400, width: 300, height: 200)
        #expect(SelectionMath.hudOrigin(size: size, near: r, in: bounds, gap: 8, alignment: .trailing).x == 600)
    }

    // MARK: Size badge vs. magnifier

    private let badge = CGSize(width: 96, height: 24)
    private let loupeSize = CGSize(width: 132, height: 154)

    private func loupeFrame(at pointer: CGPoint) -> CGRect {
        CGRect(origin: SelectionMath.loupeOrigin(pointer: pointer, size: loupeSize, in: screen), size: loupeSize)
    }

    @Test func badgeStaysBelowTheLeadingEdgeWhenNothingIsInTheWay() {
        let r = CGRect(x: 400, y: 400, width: 300, height: 200)
        let preferred = SelectionMath.hudOrigin(size: badge, near: r, in: screen, gap: 8, alignment: .leading)
        #expect(SelectionMath.badgeOrigin(size: badge, near: r, in: screen, gap: 8, avoiding: nil) == preferred)
        // Dragging towards the bottom-right: the magnifier is far from the leading edge.
        let loupe = loupeFrame(at: CGPoint(x: r.maxX, y: r.minY))
        #expect(SelectionMath.badgeOrigin(size: badge, near: r, in: screen, gap: 8, avoiding: loupe) == preferred)
    }

    @Test func badgeMovesOutFromUnderTheMagnifier() {
        // Dragging down-left: the pointer (and magnifier) sit at the selection's bottom-left corner,
        // where the badge would normally go.
        let downLeft = CGRect(x: 200, y: 300, width: 300, height: 200)
        let loupe1 = loupeFrame(at: CGPoint(x: downLeft.minX, y: downLeft.minY))
        let preferred = SelectionMath.hudOrigin(size: badge, near: downLeft, in: screen, gap: 8, alignment: .leading)
        #expect(CGRect(origin: preferred, size: badge).intersects(loupe1))   // the default spot is under it
        let moved1 = SelectionMath.badgeOrigin(size: badge, near: downLeft, in: screen, gap: 8, avoiding: loupe1)
        #expect(!CGRect(origin: moved1, size: badge).intersects(loupe1))

        // Dragging up-left with a short selection: the magnifier hangs over the whole bottom edge.
        let upLeft = CGRect(x: 200, y: 300, width: 300, height: 100)
        let loupe2 = loupeFrame(at: CGPoint(x: upLeft.minX, y: upLeft.maxY))
        let moved2 = SelectionMath.badgeOrigin(size: badge, near: upLeft, in: screen, gap: 8, avoiding: loupe2)
        #expect(!CGRect(origin: moved2, size: badge).intersects(loupe2))
    }

    @Test func badgeNeverOverlapsTheMagnifierAndStaysOnScreen() {
        // Every drag direction, small and large selections, all over the screen.
        let inner = screen.insetBy(dx: 8, dy: 8)
        for x in stride(from: CGFloat(0), through: 1400, by: 175) {
            for y in stride(from: CGFloat(0), through: 880, by: 110) {
                for (w, h) in [(CGFloat(10), CGFloat(10)), (60, 40), (300, 100), (700, 500), (1440, 900)] {
                    let r = CGRect(x: x, y: y, width: w, height: h).intersection(screen)
                    guard !r.isNull, r.width > 0, r.height > 0 else { continue }
                    for corner in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                                   CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
                        let loupe = loupeFrame(at: corner)
                        let o = SelectionMath.badgeOrigin(size: badge, near: r, in: screen, gap: 8, avoiding: loupe)
                        let placed = CGRect(origin: o, size: badge)
                        #expect(!placed.intersects(loupe), "selection \(r), pointer \(corner)")
                        #expect(inner.contains(placed), "selection \(r), pointer \(corner)")
                    }
                }
            }
        }
    }

    @Test func labels() {
        #expect(SelectionMath.sizeLabel(CGSize(width: 640, height: 480)) == "640 × 480")
        #expect(SelectionMath.spokenSize(CGSize(width: 1, height: 2)) == "1 by 2 points")
    }
}

@Suite struct FrameGeometryTests {
    @Test func displayLocalOnPrimary() {
        let s = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(FrameGeometry.displayLocalRect(CGRect(x: 100, y: 100, width: 200, height: 100), screenFrame: s)
                == CGRect(x: 100, y: 700, width: 200, height: 100))
    }

    @Test func displayLocalOnSecondary() {
        let s = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        #expect(FrameGeometry.displayLocalRect(CGRect(x: 1540, y: 0, width: 100, height: 100), screenFrame: s)
                == CGRect(x: 100, y: 780, width: 100, height: 100))
    }

    @Test func pixelRectScalesAndFlips() {
        let s = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(FrameGeometry.pixelRect(CGRect(x: 100, y: 100, width: 200, height: 100), screenFrame: s, scale: 2)
                == CGRect(x: 200, y: 1400, width: 400, height: 200))
        // The whole screen maps onto the whole image.
        #expect(FrameGeometry.pixelRect(s, screenFrame: s, scale: 2) == CGRect(x: 0, y: 0, width: 2880, height: 1800))
    }

    @Test func viewLocal() {
        let s = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
        #expect(FrameGeometry.viewLocal(CGPoint(x: -1900, y: 310), screenFrame: s) == CGPoint(x: 20, y: 10))
        #expect(FrameGeometry.viewLocal(CGRect(x: -1920, y: 300, width: 10, height: 10), screenFrame: s)
                == CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    @Test func pixelSize() {
        let full = FrameGeometry.pixelSize(points: CGSize(width: 1440, height: 900), scale: 2)
        #expect(full.width == 2880 && full.height == 1800)
        let tiny = FrameGeometry.pixelSize(points: CGSize(width: 0, height: 0.2), scale: 2)
        #expect(tiny.width == 1 && tiny.height == 1)
        let badScale = FrameGeometry.pixelSize(points: CGSize(width: 10, height: 10), scale: 0)
        #expect(badScale.width == 10 && badScale.height == 10)
        let fractional = FrameGeometry.pixelSize(points: CGSize(width: 100.25, height: 50.75), scale: 2)
        #expect(fractional.width == 201 && fractional.height == 102)
    }
}

@Suite struct KeyCodeTests {
    @Test func arrows() {
        #expect(KeyCode.arrowDirection(KeyCode.up) == CGPoint(x: 0, y: 1))
        #expect(KeyCode.arrowDirection(KeyCode.down) == CGPoint(x: 0, y: -1))
        #expect(KeyCode.arrowDirection(KeyCode.left) == CGPoint(x: -1, y: 0))
        #expect(KeyCode.arrowDirection(KeyCode.right) == CGPoint(x: 1, y: 0))
        #expect(KeyCode.arrowDirection(KeyCode.space) == nil)
        #expect(KeyCode.isConfirm(KeyCode.returnKey) && KeyCode.isConfirm(KeyCode.enter))
        #expect(!KeyCode.isConfirm(KeyCode.escape))
    }
}
