import AppKit
import GustyCore

/// What the capture toolbar (`CaptureSelection.runCaptureToolbar()`) produced.
public enum CaptureToolbarOutcome {
    /// A finished screenshot of an area, a window or a whole screen.
    case capture(Capture)
    /// Record `rect` (AppKit global coordinates, whole points) on `screen`.
    case record(rect: CGRect, screen: NSScreen)
}

// MARK: - Modes and options

/// The toolbar's modes, left to right: three kinds of screenshot, then two kinds of recording.
enum CaptureToolbarMode: String, CaseIterable, Sendable {
    case captureArea
    case captureWindow
    case captureScreen
    case recordArea
    case recordScreen

    static let screenshotModes: [CaptureToolbarMode] = [.captureArea, .captureWindow, .captureScreen]
    static let recordModes: [CaptureToolbarMode] = [.recordArea, .recordScreen]

    var isRecording: Bool { self == .recordArea || self == .recordScreen }
    /// An adjustable selection decides what is captured or recorded.
    var usesArea: Bool { self == .captureArea || self == .recordArea }
    /// A whole screen is captured or recorded.
    var usesScreen: Bool { self == .captureScreen || self == .recordScreen }

    var title: String {
        switch self {
        case .captureArea: "Capture Area"
        case .captureWindow: "Capture Window"
        case .captureScreen: "Capture Full Screen"
        case .recordArea: "Record Area"
        case .recordScreen: "Record Screen"
        }
    }

    var symbolName: String {
        switch self {
        case .captureArea: "rectangle.dashed"
        case .captureWindow: "macwindow"
        case .captureScreen: "menubar.dock.rectangle"
        case .recordArea: "rectangle.dashed.badge.record"
        case .recordScreen: "menubar.dock.rectangle.badge.record"
        }
    }
}

/// The self-timer choices in the Options menu.
enum CaptureToolbarTimer: Int, CaseIterable, Sendable {
    case none = 0
    case three = 3
    case five = 5
    case ten = 10

    var seconds: Int { rawValue }

    var title: String {
        self == .none ? "None" : "\(rawValue) Seconds"
    }

    /// The stored choice, or None for anything that isn't one of the choices.
    init(storedSeconds: Int) {
        self = CaptureToolbarTimer(rawValue: storedSeconds) ?? .none
    }
}

/// What confirming the toolbar does. Screen indices refer to the screens the toolbar was opened on.
enum CaptureToolbarAction: Equatable {
    case captureArea(CGRect, screenIndex: Int)
    case captureWindow(WindowCandidate, screenIndex: Int)
    case captureScreen(screenIndex: Int)
    case record(CGRect, screenIndex: Int)

    /// The screen the countdown (if any) runs on.
    var screenIndex: Int {
        switch self {
        case let .captureArea(_, index), let .captureWindow(_, index), let .captureScreen(index), let .record(_, index):
            index
        }
    }
}

// MARK: - Decisions

/// The pure decisions behind the capture toolbar. Rects and points are AppKit global coordinates.
enum CaptureToolbarLogic {
    /// The screen containing `point`, else the first one.
    static func screenIndex(containing point: CGPoint, in frames: [CGRect]) -> Int {
        frames.firstIndex { NSMouseInRect(point, $0, false) } ?? 0
    }

    /// The screen showing most of `rect`, or nil when it is on none of them.
    static func screenIndex(mostlyShowing rect: CGRect, in frames: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (i, frame) in frames.enumerated() {
            let overlap = frame.intersection(rect)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (i, area) }
        }
        return best?.index
    }

    /// The area selection the toolbar starts with: the area remembered from last time when it still
    /// fits entirely on one of the screens, else a centred default on the screen under the pointer.
    static func initialArea(remembered: CGRect?, screenFrames: [CGRect],
                            pointer: CGPoint) -> (rect: CGRect, screenIndex: Int)? {
        guard !screenFrames.isEmpty else { return nil }
        if let rect = remembered, isUsable(rect),
           let index = screenFrames.firstIndex(where: { $0.contains(rect) }) {
            return (rect, index)
        }
        let index = screenIndex(containing: pointer, in: screenFrames)
        return (SelectionMath.defaultSelection(in: screenFrames[index]), index)
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        guard !rect.isNull, !rect.isInfinite else { return false }
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return false }
        return SelectionMath.isCapturable(rect)
    }

    /// What the primary button (or Return) does in `mode`, or nil when there's nothing to act on.
    ///
    /// - Parameters:
    ///   - selection: the area selection (used by the area modes).
    ///   - target: the screen the screen modes act on.
    ///   - hovered: the highlighted window (used by window mode).
    static func action(mode: CaptureToolbarMode, selection: (rect: CGRect, screenIndex: Int)?, target: Int,
                       screenFrames: [CGRect], hovered: WindowCandidate?) -> CaptureToolbarAction? {
        switch mode {
        case .captureArea, .recordArea:
            guard let selection, screenFrames.indices.contains(selection.screenIndex),
                  SelectionMath.isCapturable(selection.rect) else { return nil }
            let rect = selection.rect.integral
            if mode == .recordArea { return .record(rect, screenIndex: selection.screenIndex) }
            return .captureArea(rect, screenIndex: selection.screenIndex)
        case .captureScreen:
            guard screenFrames.indices.contains(target) else { return nil }
            return .captureScreen(screenIndex: target)
        case .recordScreen:
            guard screenFrames.indices.contains(target) else { return nil }
            return .record(screenFrames[target].integral, screenIndex: target)
        case .captureWindow:
            guard let hovered else { return nil }
            let index = screenIndex(mostlyShowing: hovered.frame, in: screenFrames) ?? target
            return .captureWindow(hovered, screenIndex: index)
        }
    }

    /// Whether the primary button is enabled.
    static func canConfirm(mode: CaptureToolbarMode, selection: (rect: CGRect, screenIndex: Int)?, target: Int,
                           screenFrames: [CGRect], hovered: WindowCandidate?) -> Bool {
        action(mode: mode, selection: selection, target: target, screenFrames: screenFrames, hovered: hovered) != nil
    }

    /// The area a recording in `mode` would cover (where the camera preview has to stay), or nil in the
    /// screenshot modes.
    static func recordingArea(mode: CaptureToolbarMode, selection: (rect: CGRect, screenIndex: Int)?, target: Int,
                              screenFrames: [CGRect]) -> CGRect? {
        guard mode.isRecording else { return nil }
        let action = action(mode: mode, selection: selection, target: target, screenFrames: screenFrames, hovered: nil)
        if case let .record(rect, _)? = action { return rect }
        return nil
    }

    /// The screen whose refresh rate limits a recording's frame rate: the one the recording would
    /// cover, else the toolbar's `target` (such as in the screenshot modes).
    static func frameRateScreen(mode: CaptureToolbarMode, selection: (rect: CGRect, screenIndex: Int)?, target: Int,
                                screenFrames: [CGRect]) -> Int {
        guard mode.isRecording else { return target }
        let action = action(mode: mode, selection: selection, target: target, screenFrames: screenFrames, hovered: nil)
        if case let .record(_, index)? = action { return index }
        return target
    }

    /// The record mode the toolbar opens in: the one stored, else Record Area.
    static func recordMode(stored: String?) -> CaptureToolbarMode {
        guard let mode = stored.flatMap(CaptureToolbarMode.init(rawValue:)), mode.isRecording else { return .recordArea }
        return mode
    }

    /// The next target screen for the arrow keys in the screen modes (wrapping around).
    static func nextScreen(after index: Int, count: Int, backward: Bool) -> Int {
        guard count > 0 else { return 0 }
        let step = backward ? count - 1 : 1
        return (min(max(index, 0), count - 1) + step) % count
    }
}

// MARK: - Layout

/// Where the toolbar and the window badge go.
enum CaptureToolbarLayout {
    /// Transparent padding around the toolbar's glass, so its shadow isn't clipped.
    static let outerPadding: CGFloat = 12
    /// Gap between the bottom of the toolbar's glass and the bottom of the screen's visible frame, so
    /// it clears the Dock.
    static let dockClearance: CGFloat = 24
    /// Minimum distance between the glass and the screen's edges.
    static let margin: CGFloat = 8

    /// The toolbar's frame (AppKit global, including `outerPadding`) for a toolbar of `size` on a
    /// screen: centred horizontally, with its glass `dockClearance` above the visible frame's bottom,
    /// kept on the screen.
    static func toolbarFrame(size: CGSize, screenFrame: CGRect, visibleFrame: CGRect) -> CGRect {
        let inset = margin - outerPadding
        let minX = screenFrame.minX + inset
        let maxX = screenFrame.maxX - inset - size.width
        let centred = screenFrame.midX - size.width / 2
        let x = min(max(centred, minX), max(maxX, minX))

        let minY = screenFrame.minY + inset
        let maxY = screenFrame.maxY - inset - size.height
        let preferred = visibleFrame.minY + dockClearance - outerPadding
        let y = max(min(preferred, maxY), minY)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// The toolbar's glass inside a frame from `toolbarFrame(size:screenFrame:visibleFrame:)`.
    static func glassFrame(toolbarFrame: CGRect) -> CGRect {
        toolbarFrame.insetBy(dx: outerPadding, dy: outerPadding)
    }

    /// Origin for the badge naming a highlighted window: centred on the part of it inside `bounds`,
    /// kept inside `bounds`. All view-local.
    static func windowBadgeOrigin(size: CGSize, window: CGRect, in bounds: CGRect) -> CGPoint {
        let visible = window.intersection(bounds)
        let centre = visible.isNull ? CGPoint(x: bounds.midX, y: bounds.midY) : CGPoint(x: visible.midX, y: visible.midY)
        let maxX = max(bounds.maxX - size.width - margin, bounds.minX + margin)
        let maxY = max(bounds.maxY - size.height - margin, bounds.minY + margin)
        let x = min(max(centre.x - size.width / 2, bounds.minX + margin), maxX)
        let y = min(max(centre.y - size.height / 2, bounds.minY + margin), maxY)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Gap between the Options button and its menu.
    static let menuGap: CGFloat = 6

    /// Where the Options menu's top-left corner goes, in the toolbar view's coordinates: above the
    /// button (the toolbar sits at the bottom of the screen), aligned with its leading edge.
    ///
    /// - Parameters:
    ///   - button: the button's frame measured from the toolbar view's top-left corner.
    ///   - viewHeight: the toolbar view's height.
    ///   - flipped: whether the toolbar view's y axis points down.
    static func optionsMenuOrigin(button: CGRect, menuHeight: CGFloat, viewHeight: CGFloat, flipped: Bool) -> CGPoint {
        let top: CGFloat = button.minY - menuGap - menuHeight
        let y: CGFloat = flipped ? top : viewHeight - top
        return CGPoint(x: button.minX, y: y)
    }
}

// MARK: - Memory

/// The toolbar's own settings (private keys of this module).
struct CaptureToolbarMemory {
    static let timerKey = "capture.toolbarTimer"
    static let areaKey = "capture.toolbarArea"
    static let recordModeKey = "capture.toolbarRecordMode"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var timer: CaptureToolbarTimer {
        get { CaptureToolbarTimer(storedSeconds: defaults.integer(forKey: Self.timerKey)) }
        nonmutating set { defaults.set(newValue.seconds, forKey: Self.timerKey) }
    }

    /// The last area used, AppKit global.
    var area: CGRect? {
        get {
            guard let a = defaults.array(forKey: Self.areaKey) as? [Double], a.count == 4 else { return nil }
            return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
        }
        nonmutating set {
            guard let r = newValue else {
                defaults.removeObject(forKey: Self.areaKey)
                return
            }
            let values: [Double] = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
            defaults.set(values, forKey: Self.areaKey)
        }
    }

    /// The last record mode used. Screenshot modes aren't stored.
    var recordMode: CaptureToolbarMode {
        get { CaptureToolbarLogic.recordMode(stored: defaults.string(forKey: Self.recordModeKey)) }
        nonmutating set {
            guard newValue.isRecording else { return }
            defaults.set(newValue.rawValue, forKey: Self.recordModeKey)
        }
    }
}

// MARK: - Model

/// State of the toolbar's controls. The microphone writes through to `Prefs` as it changes; the
/// session handles everything else through the callbacks. The Options menu reads and writes its
/// settings when it opens (`CaptureToolbarOptions`).
@MainActor
final class CaptureToolbarModel: ObservableObject {
    @Published var mode: CaptureToolbarMode
    @Published var canConfirm = false
    @Published var microphone: Bool {
        didSet { if microphone != oldValue { Prefs.recordMicrophone = microphone } }
    }
    /// Changed through `onCameraChange`, which also shows or hides the camera preview.
    @Published var camera: Bool
    /// A microphone is connected. Without one the microphone toggle can only be turned off.
    @Published var hasMicrophone = true
    /// A camera is connected. Without one the camera toggle can only be turned off.
    @Published var hasCamera = true

    /// The Options button's frame, measured from the toolbar view's top-left corner.
    var optionsButtonFrame: CGRect = .zero

    var onClose: () -> Void = {}
    var onConfirm: () -> Void = {}
    var onSelectMode: (CaptureToolbarMode) -> Void = { _ in }
    var onCameraChange: (Bool) -> Void = { _ in }
    var onShowOptions: () -> Void = {}

    init(mode: CaptureToolbarMode) {
        self.mode = mode
        microphone = Prefs.recordMicrophone
        camera = Prefs.recordCamera
    }
}
