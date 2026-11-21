import AppKit
import CoreGraphics
import GustyCore

/// An on-screen window as the window picker hit-tests it.
struct WindowCandidate: Equatable, Sendable {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let title: String
    /// AppKit global coordinates.
    let frame: CGRect
    /// False for system chrome in front of app windows (the Dock, the menu bar and its status items):
    /// it hides the windows behind it but can't be picked itself.
    var isPickable = true
}

/// A window the keyboard can move to (Tab), and where to put the pointer so that it hovers that window.
struct WindowTabStop: Equatable, Sendable {
    let window: WindowCandidate
    /// AppKit global coordinates.
    let point: CGPoint
}

/// Parses `CGWindowListCopyWindowInfo` output into the windows the picker hit-tests. Pure, so it is
/// tested with synthetic dictionaries.
enum WindowListFilter {
    /// Windows smaller than this (points) are skipped — they are tool tips, drag images, helper windows.
    static let minimumSize = CGSize(width: 32, height: 32)

    /// `kCGDockWindowLevel`. App windows below it (normal, floating, modal and utility windows) can be
    /// picked. Windows at or above it belong to the system (Dock, menu bar, status items, pop-up menus,
    /// notifications) or are always-on-top overlays.
    static let systemChromeLayer = 20

    /// Builds the hit-test list from a front-to-back window list, keeping order.
    ///
    /// - Pickable: visible windows below `systemChromeLayer` that are at least `minimumSize`, including
    ///   GustyShot's own editor, settings, history and pinned-image windows. GustyShot's transient UI is
    ///   left out through `excludedIDs` (it isn't in the frozen screenshot either).
    /// - Not pickable, but in front of what it covers: higher-level windows that lie entirely in the
    ///   menu bar or Dock area (outside every `visibleFrames` rect).
    /// - Ignored: everything else at those levels. System processes keep large, fully transparent windows
    ///   up there (Siri, the screenshot UI), and treating them as covering the screen would make every
    ///   window behind them unpickable.
    ///
    /// - Parameters:
    ///   - primaryHeight: height of the primary display, to flip Quartz bounds into AppKit coordinates.
    ///   - visibleFrames: every screen's `visibleFrame` (AppKit global).
    static func candidates(from list: [[String: Any]], excludedIDs: Set<CGWindowID> = [],
                           primaryHeight: CGFloat, visibleFrames: [CGRect] = []) -> [WindowCandidate] {
        list.compactMap { info in
            guard let id = number(info[kCGWindowNumber as String]).map({ CGWindowID($0) }),
                  !excludedIDs.contains(id),
                  let pid = number(info[kCGWindowOwnerPID as String]).map({ pid_t($0) }),
                  let layer = number(info[kCGWindowLayer as String]), layer >= 0,
                  let quartz = bounds(info[kCGWindowBounds as String]),
                  quartz.width > 0, quartz.height > 0
            else { return nil }
            if let alpha = number(info[kCGWindowAlpha as String]), alpha < 0.01 { return nil }
            if let onScreen = info[kCGWindowIsOnscreen as String] as? Bool, !onScreen { return nil }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let title = info[kCGWindowName as String] as? String ?? ""
            let frame = CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)

            if layer < Double(systemChromeLayer) {
                guard owner != "Window Server",
                      quartz.width >= minimumSize.width, quartz.height >= minimumSize.height else { return nil }
                return WindowCandidate(windowID: id, ownerPID: pid, ownerName: owner, title: title, frame: frame)
            }
            let inReservedArea = !visibleFrames.isEmpty && !visibleFrames.contains { overlaps($0, frame) }
            guard inReservedArea else { return nil }
            return WindowCandidate(windowID: id, ownerPID: pid, ownerName: owner, title: title, frame: frame,
                                   isPickable: false)
        }
    }

    /// The window under `point` (AppKit global), or nil when the front-most window there can't be picked
    /// (e.g. the Dock) or there is none. `windows` must be front-to-back.
    static func window(at point: CGPoint, in windows: [WindowCandidate]) -> WindowCandidate? {
        guard let front = windows.first(where: { $0.frame.contains(point) }), front.isPickable else { return nil }
        return front
    }

    // MARK: Keyboard selection

    /// The pickable windows that are at least partly visible on `screens`, front to back, each with a
    /// pointer position that hovers it (the centre of its largest uncovered part).
    static func tabStops(in windows: [WindowCandidate], screens: [CGRect]) -> [WindowTabStop] {
        windows.compactMap { w in
            guard w.isPickable, let point = visiblePoint(of: w, in: windows, screens: screens) else { return nil }
            return WindowTabStop(window: w, point: point)
        }
    }

    /// Index of the tab stop after (or, `backward`, before) `current`, wrapping around. With no current
    /// stop, Tab starts at the front-most window and Shift-Tab at the back-most. Nil when there are none.
    static func nextTabIndex(from current: Int?, count: Int, backward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return backward ? count - 1 : 0 }
        return (current + (backward ? count - 1 : 1)) % count
    }

    /// A point where `window(at:in:)` returns `target`: the centre of the largest part of it that no
    /// window in front covers and the pointer can reach. Nil when it is hidden or off screen.
    static func visiblePoint(of target: WindowCandidate, in windows: [WindowCandidate], screens: [CGRect]) -> CGPoint? {
        var parts = [target.frame]
        for w in windows {
            if w.windowID == target.windowID { break }
            parts = parts.flatMap { subtract(w.frame, from: $0) }
            if parts.isEmpty { return nil }
            if parts.count > 64 {
                // Many small holes: keep the biggest pieces; the pointer only needs one.
                parts = Array(parts.sorted { area($0) > area($1) }.prefix(64))
            }
        }
        var best: CGRect?
        for part in parts {
            for screen in screens {
                // The pointer can't sit on a screen's right or bottom edge (see `SelectionMath.clampPointer`).
                let reachable = CGRect(x: screen.minX, y: screen.minY + 1, width: screen.width - 1, height: screen.height - 1)
                let piece = part.intersection(reachable)
                guard !piece.isNull, piece.width >= 2, piece.height >= 2 else { continue }
                if best.map({ area(piece) > area($0) }) ?? true { best = piece }
            }
        }
        return best.map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// `rect` minus `hole`, as up to four non-overlapping rects.
    static func subtract(_ hole: CGRect, from rect: CGRect) -> [CGRect] {
        guard overlaps(rect, hole) else { return [rect] }
        let i = rect.intersection(hole)
        var pieces: [CGRect] = []
        if i.minY > rect.minY { pieces.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: i.minY - rect.minY)) }
        if i.maxY < rect.maxY { pieces.append(CGRect(x: rect.minX, y: i.maxY, width: rect.width, height: rect.maxY - i.maxY)) }
        if i.minX > rect.minX { pieces.append(CGRect(x: rect.minX, y: i.minY, width: i.minX - rect.minX, height: i.height)) }
        if i.maxX < rect.maxX { pieces.append(CGRect(x: i.maxX, y: i.minY, width: rect.maxX - i.maxX, height: i.height)) }
        return pieces
    }

    /// True when `a` and `b` share some area (touching edges don't count).
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 0 && i.height > 0
    }

    private static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    // MARK: Text

    /// Text for the hover badge: the owning app's name.
    static func badgeText(for w: WindowCandidate) -> String {
        w.ownerName.isEmpty ? "Window" : w.ownerName
    }

    /// VoiceOver description of a hovered window.
    static func spokenDescription(for w: WindowCandidate) -> String {
        let name = w.ownerName.isEmpty ? "Window" : w.ownerName
        return w.title.isEmpty ? name : "\(name), \(w.title)"
    }

    // MARK: Parsing helpers

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let f as CGFloat: return Double(f)
        default: return nil
        }
    }

    static func bounds(_ value: Any?) -> CGRect? {
        guard let dict = value as? [String: Any] else {
            if let cf = value as? NSDictionary, let r = CGRect(dictionaryRepresentation: cf) { return r }
            return nil
        }
        guard let x = number(dict["X"]), let y = number(dict["Y"]),
              let w = number(dict["Width"]), let h = number(dict["Height"]),
              w.isFinite, h.isFinite, x.isFinite, y.isFinite else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

@MainActor
enum WindowList {
    /// Snapshot of the on-screen windows the picker hit-tests, front to back (needs Screen Recording
    /// permission for titles; works without it for frames and owners).
    static func snapshot() -> [WindowCandidate] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return WindowListFilter.candidates(
            from: raw,
            excludedIDs: CaptureExclusion.excludedWindowIDs,
            primaryHeight: ScreenGeometry.primaryHeight,
            visibleFrames: NSScreen.screens.map(\.visibleFrame)
        )
    }
}
