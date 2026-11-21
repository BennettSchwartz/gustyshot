import CoreGraphics

/// Pure rectangle maths behind the selection overlays. No AppKit state, so everything here is unit tested.
///
/// Unless noted otherwise, points and rects are AppKit global coordinates (points, y grows upward) and
/// `bounds` is the frame of the screen the selection is confined to.
enum SelectionMath {
    /// Pointer travel (points) below which a press-and-release counts as a click rather than a drag.
    static let clickThreshold: CGFloat = 4

    /// Distance (points) from a screen edge within which the pointer snaps onto that edge. The pointer can
    /// never sit exactly on a screen's right or bottom edge, so without this the last column/row of points
    /// could not be selected.
    static let edgeSnap: CGFloat = 1

    // MARK: Points

    static func rounded(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x.rounded(), y: p.y.rounded())
    }

    /// Clamps `p` into `bounds` (edges inclusive), snapping onto an edge when within `edgeSnap`.
    static func clamp(_ p: CGPoint, to bounds: CGRect, edgeSnap snap: CGFloat = edgeSnap) -> CGPoint {
        func axis(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            var v = min(max(v, lo), hi)
            if v - lo <= snap { v = lo }
            if hi - v <= snap { v = hi }
            return v
        }
        return CGPoint(x: axis(p.x, bounds.minX, bounds.maxX), y: axis(p.y, bounds.minY, bounds.maxY))
    }

    /// Where the mouse pointer may be placed on a screen (used for keyboard nudges). The pointer's
    /// reachable area excludes the right edge and, in AppKit coordinates, the bottom edge.
    static func clampPointer(_ p: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(p.x, bounds.minX), bounds.maxX - 1),
            y: min(max(p.y, bounds.minY + 1), bounds.maxY)
        )
    }

    /// True once the pointer has travelled far enough from where the button went down to count as a drag.
    static func exceedsClickThreshold(from start: CGPoint, to end: CGPoint, threshold: CGFloat = clickThreshold) -> Bool {
        max(abs(end.x - start.x), abs(end.y - start.y)) >= threshold
    }

    // MARK: Drag rectangle

    /// The rectangle spanned by a drag from `anchor` to `current`, confined to `bounds`, in whole points.
    ///
    /// - `square` (Shift): equal width and height, growing in the drag direction.
    /// - `fromCenter` (Option): `anchor` is the centre instead of a corner.
    ///
    /// Constraints are applied *before* confinement so a constrained selection stays square / centred
    /// when it reaches a screen edge (it stops growing instead of being cut off).
    static func selectionRect(anchor rawAnchor: CGPoint, current rawCurrent: CGPoint,
                              square: Bool, fromCenter: Bool, bounds: CGRect) -> CGRect {
        let a = clamp(rounded(rawAnchor), to: bounds)
        let c = clamp(rounded(rawCurrent), to: bounds)
        let dx = c.x - a.x, dy = c.y - a.y
        let sx: CGFloat = dx < 0 ? -1 : 1
        let sy: CGFloat = dy < 0 ? -1 : 1

        let maxW: CGFloat
        let maxH: CGFloat
        if fromCenter {
            maxW = min(a.x - bounds.minX, bounds.maxX - a.x)
            maxH = min(a.y - bounds.minY, bounds.maxY - a.y)
        } else {
            maxW = sx > 0 ? bounds.maxX - a.x : a.x - bounds.minX
            maxH = sy > 0 ? bounds.maxY - a.y : a.y - bounds.minY
        }

        var w = min(abs(dx), maxW)
        var h = min(abs(dy), maxH)
        if square {
            let side = min(max(abs(dx), abs(dy)), maxW, maxH)
            w = side
            h = side
        }
        w = max(w, 0)
        h = max(h, 0)

        if fromCenter {
            return CGRect(x: a.x - w, y: a.y - h, width: w * 2, height: h * 2)
        }
        return CGRect(x: sx > 0 ? a.x : a.x - w, y: sy > 0 ? a.y : a.y - h, width: w, height: h)
    }

    /// Moves `rect` by `delta`, stopping at the edges of `bounds` (the rect keeps its size).
    static func translate(_ rect: CGRect, by delta: CGPoint, within bounds: CGRect) -> CGRect {
        func axis(_ origin: CGFloat, _ length: CGFloat, _ d: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            guard length < hi - lo else { return lo }
            return min(max(origin + d, lo), hi - length)
        }
        return CGRect(
            x: axis(rect.minX, rect.width, delta.x.rounded(), bounds.minX, bounds.maxX),
            y: axis(rect.minY, rect.height, delta.y.rounded(), bounds.minY, bounds.maxY),
            width: rect.width,
            height: rect.height
        )
    }

    /// Hold-Space-to-move while drawing: shifts the drag's anchor and current point together so the
    /// selection (`rect`, as it was when Space went down) follows the pointer by `delta`, stopping at
    /// the edges of `bounds`. `anchor`/`current` are also the values from when Space went down.
    static func movedDrag(anchor: CGPoint, current: CGPoint, rect: CGRect, by delta: CGPoint,
                          within bounds: CGRect) -> (anchor: CGPoint, current: CGPoint) {
        let moved = translate(rect, by: delta, within: bounds)
        let dx = moved.minX - rect.minX, dy = moved.minY - rect.minY
        return (CGPoint(x: anchor.x + dx, y: anchor.y + dy), CGPoint(x: current.x + dx, y: current.y + dy))
    }

    /// The part of `rect` on `bounds`, expanded to whole points; nil when they don't overlap.
    static func clampedCaptureRect(_ rect: CGRect, to bounds: CGRect) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        let r = rect.standardized.intersection(bounds)
        guard !r.isNull, r.width >= 0.5, r.height >= 0.5 else { return nil }
        let integral = r.integral.intersection(bounds)
        guard !integral.isNull, integral.width >= 1, integral.height >= 1 else { return nil }
        return integral
    }

    /// True when a finished drag produced something worth capturing.
    static func isCapturable(_ rect: CGRect) -> Bool {
        rect.width >= 1 && rect.height >= 1
    }

    // MARK: Resize handles

    enum Handle: CaseIterable, Equatable, Sendable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var movesMinX: Bool { self == .topLeft || self == .left || self == .bottomLeft }
        var movesMaxX: Bool { self == .topRight || self == .right || self == .bottomRight }
        /// AppKit coordinates: "top" is `maxY`.
        var movesMaxY: Bool { self == .topLeft || self == .top || self == .topRight }
        var movesMinY: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }

        func point(in r: CGRect) -> CGPoint {
            let x = movesMinX ? r.minX : (movesMaxX ? r.maxX : r.midX)
            let y = movesMaxY ? r.maxY : (movesMinY ? r.minY : r.midY)
            return CGPoint(x: x, y: y)
        }
    }

    enum Hit: Equatable, Sendable {
        case handle(Handle)
        case inside
    }

    /// What a press at `p` would grab on an adjustable selection: a corner (preferred), an edge, the
    /// interior (to move it), or nothing (outside — starts a new selection).
    static func hitTest(_ p: CGPoint, rect: CGRect, tolerance: CGFloat = 8) -> Hit? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let grown = rect.insetBy(dx: -tolerance, dy: -tolerance)
        guard grown.contains(p) else { return nil }
        let corners: [Handle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
        for h in corners {
            let c = h.point(in: rect)
            if abs(p.x - c.x) <= tolerance && abs(p.y - c.y) <= tolerance { return .handle(h) }
        }
        let nearLeft = abs(p.x - rect.minX) <= tolerance
        let nearRight = abs(p.x - rect.maxX) <= tolerance
        let nearTop = abs(p.y - rect.maxY) <= tolerance
        let nearBottom = abs(p.y - rect.minY) <= tolerance
        // Tiny selections: prefer moving over resizing when the pointer is well inside.
        let inner = rect.insetBy(dx: min(tolerance, rect.width / 4), dy: min(tolerance, rect.height / 4))
        if inner.contains(p) { return .inside }
        if nearTop { return .handle(.top) }
        if nearBottom { return .handle(.bottom) }
        if nearLeft { return .handle(.left) }
        if nearRight { return .handle(.right) }
        return rect.contains(p) ? .inside : nil
    }

    /// Resizes `rect` by dragging `handle` to `p`. The opposite edges stay put, the result stays inside
    /// `bounds` and never gets smaller than `minSize` (it stops instead of flipping over).
    static func resize(_ rect: CGRect, handle: Handle, to rawPoint: CGPoint, bounds: CGRect, minSize: CGFloat = 8) -> CGRect {
        let p = clamp(rounded(rawPoint), to: bounds)
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        let minW = min(minSize, bounds.width), minH = min(minSize, bounds.height)
        if handle.movesMinX { minX = min(p.x, maxX - minW) }
        if handle.movesMaxX { maxX = max(p.x, minX + minW) }
        if handle.movesMinY { minY = min(p.y, maxY - minH) }
        if handle.movesMaxY { maxY = max(p.y, minY + minH) }
        minX = max(minX, bounds.minX); maxX = min(maxX, bounds.maxX)
        minY = max(minY, bounds.minY); maxY = min(maxY, bounds.maxY)
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 0), height: max(maxY - minY, 0))
    }

    /// Keyboard resize: grows/shrinks the right edge by `dw` and the top edge by `dh`, within limits.
    static func resizeBy(_ rect: CGRect, dw: CGFloat, dh: CGFloat, bounds: CGRect, minSize: CGFloat = 8) -> CGRect {
        let w = min(max(rect.width + dw, min(minSize, bounds.width)), bounds.maxX - rect.minX)
        let h = min(max(rect.height + dh, min(minSize, bounds.height)), bounds.maxY - rect.minY)
        return CGRect(x: rect.minX, y: rect.minY, width: w, height: h)
    }

    /// A centred starting selection for keyboard-only use: half the screen in each direction.
    static func defaultSelection(in bounds: CGRect) -> CGRect {
        let w = (bounds.width / 2).rounded(), h = (bounds.height / 2).rounded()
        return CGRect(x: (bounds.midX - w / 2).rounded(), y: (bounds.midY - h / 2).rounded(), width: w, height: h)
    }

    // MARK: HUD placement (view-local coordinates, y up)

    enum HorizontalAlignment { case leading, center, trailing }

    /// Origin for a HUD (size badge, control bar) of `size` next to `selection`: below it when there is
    /// room, otherwise above, otherwise inside along its bottom edge. Always kept inside `bounds`.
    static func hudOrigin(size: CGSize, near selection: CGRect, in bounds: CGRect,
                          gap: CGFloat = 10, alignment: HorizontalAlignment = .center) -> CGPoint {
        let margin: CGFloat = 8
        var x: CGFloat
        switch alignment {
        case .center: x = selection.midX - size.width / 2
        case .leading: x = selection.minX
        case .trailing: x = selection.maxX - size.width
        }
        x = min(max(x, bounds.minX + margin), max(bounds.maxX - margin - size.width, bounds.minX + margin))

        let below = selection.minY - gap - size.height
        let above = selection.maxY + gap
        let y: CGFloat
        if below >= bounds.minY + margin {
            y = below
        } else if above + size.height <= bounds.maxY - margin {
            y = above
        } else {
            y = max(selection.minY + gap, bounds.minY + margin)
        }
        return CGPoint(x: x.rounded(), y: min(y, bounds.maxY - size.height).rounded())
    }

    /// Origin for the live size badge: where `hudOrigin(…, alignment: .leading)` puts it, unless that is
    /// on or right next to `obstacle` (the magnifier, which follows the pointer and so usually sits at a
    /// corner of the selection). Then the first free spot of: below / above the selection at its leading
    /// or trailing edge, inside it along its bottom or top edge, and finally beside the obstacle. The two
    /// glass HUDs never stack, so the size stays readable.
    static func badgeOrigin(size: CGSize, near selection: CGRect, in bounds: CGRect,
                            gap: CGFloat = 8, avoiding obstacle: CGRect?) -> CGPoint {
        let preferred = hudOrigin(size: size, near: selection, in: bounds, gap: gap, alignment: .leading)
        guard let obstacle, !obstacle.isNull, obstacle.width > 0, obstacle.height > 0 else { return preferred }
        let spacing: CGFloat = 4
        let keepOut = obstacle.insetBy(dx: -spacing, dy: -spacing)
        func isFree(_ origin: CGPoint) -> Bool {
            let r = CGRect(origin: origin, size: size)
            let overlap = r.intersection(keepOut)
            return overlap.isNull || overlap.width <= 0 || overlap.height <= 0
        }
        if isFree(preferred) { return preferred }

        let margin: CGFloat = 8
        func clampX(_ x: CGFloat) -> CGFloat {
            min(max(x, bounds.minX + margin), max(bounds.maxX - margin - size.width, bounds.minX + margin))
        }
        func fits(_ o: CGPoint) -> Bool {
            o.x >= bounds.minX + margin && o.x + size.width <= bounds.maxX - margin
                && o.y >= bounds.minY + margin && o.y + size.height <= bounds.maxY - margin
        }
        let leading = clampX(selection.minX), trailing = clampX(selection.maxX - size.width)
        let rows: [CGFloat] = [
            selection.minY - gap - size.height,   // below
            selection.maxY + gap,                 // above
            selection.minY + gap,                 // inside, along the bottom edge
            selection.maxY - gap - size.height,   // inside, along the top edge
        ]
        var candidates = rows.flatMap { y in [CGPoint(x: leading, y: y), CGPoint(x: trailing, y: y)] }
        candidates += [
            CGPoint(x: clampX(obstacle.minX), y: keepOut.maxY),                       // above the obstacle
            CGPoint(x: clampX(obstacle.minX), y: keepOut.minY - size.height),         // below it
            CGPoint(x: keepOut.minX - size.width, y: obstacle.maxY - size.height),    // left of it
            CGPoint(x: keepOut.maxX, y: obstacle.maxY - size.height),                 // right of it
        ]
        for c in candidates {
            let o = CGPoint(x: c.x.rounded(), y: c.y.rounded())
            if fits(o), isFree(o) { return o }
        }
        return preferred
    }

    /// Origin for the magnifier: below-right of the pointer, flipping to the other side near edges.
    static func loupeOrigin(pointer: CGPoint, size: CGSize, in bounds: CGRect, offset: CGFloat = 22) -> CGPoint {
        var x = pointer.x + offset
        if x + size.width > bounds.maxX { x = pointer.x - offset - size.width }
        var y = pointer.y - offset - size.height
        if y < bounds.minY { y = pointer.y + offset }
        x = min(max(x, bounds.minX), bounds.maxX - size.width)
        y = min(max(y, bounds.minY), bounds.maxY - size.height)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    // MARK: Text

    /// "640 × 480" (whole points).
    static func sizeLabel(_ size: CGSize) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    /// "640 by 480 points" for VoiceOver.
    static func spokenSize(_ size: CGSize) -> String {
        "\(Int(size.width.rounded())) by \(Int(size.height.rounded())) points"
    }
}

/// Coordinate conversions that only need a screen *frame* (testable without `NSScreen`).
enum FrameGeometry {
    /// AppKit-global rect → display-local (top-left origin) points for a screen with `screenFrame`.
    static func displayLocalRect(_ r: CGRect, screenFrame s: CGRect) -> CGRect {
        CGRect(x: r.minX - s.minX, y: s.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// AppKit-global rect → pixel rect (top-left origin) in a full-display image.
    static func pixelRect(_ r: CGRect, screenFrame s: CGRect, scale: CGFloat) -> CGRect {
        let l = displayLocalRect(r, screenFrame: s)
        return CGRect(x: l.minX * scale, y: l.minY * scale, width: l.width * scale, height: l.height * scale).integral
    }

    /// AppKit-global → overlay-view-local (bottom-left origin) for an overlay covering `screenFrame`.
    static func viewLocal(_ p: CGPoint, screenFrame s: CGRect) -> CGPoint {
        CGPoint(x: p.x - s.minX, y: p.y - s.minY)
    }

    static func viewLocal(_ r: CGRect, screenFrame s: CGRect) -> CGRect {
        r.offsetBy(dx: -s.minX, dy: -s.minY)
    }

    /// Pixel dimensions for `points` at `scale`, at least 1×1.
    static func pixelSize(points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        let k = scale > 0 && scale.isFinite ? scale : 1
        return (max(Int((points.width * k).rounded()), 1), max(Int((points.height * k).rounded()), 1))
    }
}
