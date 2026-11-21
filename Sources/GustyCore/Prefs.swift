import CoreGraphics
import Foundation

public enum QuickAccessSide: String, CaseIterable, Codable, Sendable, Identifiable {
    case left
    case right
    public var id: String { rawValue }
    public var displayName: String { self == .left ? "Left" : "Right" }
}

/// Diameter of the camera bubble shown while recording.
public enum CameraBubbleSize: String, CaseIterable, Codable, Sendable, Identifiable {
    case small
    case medium
    case large
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
    /// Diameter in points.
    public var diameter: CGFloat {
        switch self {
        case .small: 120
        case .medium: 180
        case .large: 260
        }
    }
}

/// A corner of the recorded area for the camera bubble (the capture toolbar's Camera menu › Position).
public enum CameraBubbleCorner: String, CaseIterable, Sendable {
    case bottomLeft
    case bottomRight
    case topLeft
    case topRight

    public var displayName: String {
        switch self {
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        }
    }
}

/// The largest video a recording makes: its shorter side at most this many pixels. A recording
/// never comes out larger than the screen shows it.
public enum RecordingResolution: String, CaseIterable, Sendable {
    case full
    case p2160
    case p1440
    case p1080
    case p720

    public var displayName: String {
        switch self {
        case .full: "Full"
        case .p2160: "2160p"
        case .p1440: "1440p"
        case .p1080: "1080p"
        case .p720: "720p"
        }
    }

    /// The most pixels on the video's shorter side, or nil for the screen's full resolution.
    public var maxShortSide: Int? {
        switch self {
        case .full: nil
        case .p2160: 2160
        case .p1440: 1440
        case .p1080: 1080
        case .p720: 720
        }
    }
}

public extension Notification.Name {
    /// Posted (on the main thread) after any global shortcut binding changes.
    static let gustyHotkeysDidChange = Notification.Name("GustyHotkeysDidChange")
}

/// Typed access to every user preference. Backed by `UserDefaults.standard`, so SwiftUI views
/// may bind the same keys with `@AppStorage(Prefs.Key.…)`.
///
/// Modules that need private settings (e.g. last-used annotation color) should use their own
/// keys prefixed with the module name, e.g. `"annotate.lastColor"`.
public enum Prefs {
    public enum Key {
        public static let imageFormat = "imageFormat"
        public static let jpegQuality = "jpegQuality"
        public static let fileNameTemplate = "fileNameTemplate"
        public static let saveFolderBookmark = "saveFolderBookmark"

        public static let afterCaptureShowQuickAccess = "afterCaptureShowQuickAccess"
        public static let afterCaptureCopyToClipboard = "afterCaptureCopyToClipboard"
        public static let afterCaptureSave = "afterCaptureSave"
        public static let afterCaptureOpenEditor = "afterCaptureOpenEditor"

        public static let quickAccessAutoClose = "quickAccessAutoClose"
        public static let quickAccessAutoCloseDelay = "quickAccessAutoCloseDelay"
        public static let quickAccessSide = "quickAccessSide"

        public static let playSounds = "playSounds"
        public static let includeWindowShadow = "includeWindowShadow"
        public static let hideDesktopIcons = "hideDesktopIcons"
        public static let showCursorInScreenshots = "showCursorInScreenshots"
        public static let showMagnifier = "showMagnifier"
        public static let downscaleRetina = "downscaleRetina"
        public static let selfTimerSeconds = "selfTimerSeconds"

        public static let recordFPS = "recordFPS"
        public static let recordResolution = "recordResolution"
        public static let recordShowCursor = "recordShowCursor"
        public static let recordShowClicks = "recordShowClicks"
        public static let recordMicrophone = "recordMicrophone"
        public static let recordMicrophoneDevice = "recordMicrophoneDevice"
        public static let recordSystemAudio = "recordSystemAudio"
        public static let recordCamera = "recordCamera"
        public static let recordCameraDevice = "recordCameraDevice"
        public static let recordCameraSize = "recordCameraSize"

        public static let historyEnabled = "historyEnabled"
        public static let historyRetentionDays = "historyRetentionDays"

        public static let lastCaptureRect = "lastCaptureRect"
        public static let hotkeys = "hotkeys"
        public static let hasCompletedOnboarding = "hasCompletedOnboarding"
    }

    private static var d: UserDefaults { .standard }

    /// Call once at launch, before anything reads a preference.
    public static func registerDefaults() {
        d.register(defaults: [
            Key.imageFormat: ImageFormat.png.rawValue,
            Key.jpegQuality: 0.9,
            Key.fileNameTemplate: FileNamer.defaultTemplate,
            Key.afterCaptureShowQuickAccess: true,
            Key.afterCaptureCopyToClipboard: true,
            Key.afterCaptureSave: true,
            Key.afterCaptureOpenEditor: false,
            Key.quickAccessAutoClose: true,
            Key.quickAccessAutoCloseDelay: 10.0,
            Key.quickAccessSide: QuickAccessSide.right.rawValue,
            Key.playSounds: true,
            Key.includeWindowShadow: true,
            Key.hideDesktopIcons: false,
            Key.showCursorInScreenshots: false,
            Key.showMagnifier: false,
            Key.downscaleRetina: false,
            Key.selfTimerSeconds: 5,
            Key.recordFPS: 60,
            Key.recordResolution: RecordingResolution.full.rawValue,
            Key.recordShowCursor: true,
            Key.recordShowClicks: true,
            Key.recordMicrophone: false,
            Key.recordSystemAudio: false,
            Key.recordCamera: false,
            Key.recordCameraSize: CameraBubbleSize.medium.rawValue,
            Key.historyEnabled: true,
            Key.historyRetentionDays: 30,
            Key.hasCompletedOnboarding: false,
        ])
    }

    // MARK: Saving

    public static var imageFormat: ImageFormat {
        get { ImageFormat(rawValue: d.string(forKey: Key.imageFormat) ?? "") ?? .png }
        set { d.set(newValue.rawValue, forKey: Key.imageFormat) }
    }

    public static var jpegQuality: Double {
        get { d.double(forKey: Key.jpegQuality) }
        set { d.set(newValue, forKey: Key.jpegQuality) }
    }

    public static var fileNameTemplate: String {
        get { d.string(forKey: Key.fileNameTemplate) ?? FileNamer.defaultTemplate }
        set { d.set(newValue, forKey: Key.fileNameTemplate) }
    }

    // MARK: After capture

    public static var afterCaptureShowQuickAccess: Bool {
        get { d.bool(forKey: Key.afterCaptureShowQuickAccess) }
        set { d.set(newValue, forKey: Key.afterCaptureShowQuickAccess) }
    }

    public static var afterCaptureCopyToClipboard: Bool {
        get { d.bool(forKey: Key.afterCaptureCopyToClipboard) }
        set { d.set(newValue, forKey: Key.afterCaptureCopyToClipboard) }
    }

    public static var afterCaptureSave: Bool {
        get { d.bool(forKey: Key.afterCaptureSave) }
        set { d.set(newValue, forKey: Key.afterCaptureSave) }
    }

    public static var afterCaptureOpenEditor: Bool {
        get { d.bool(forKey: Key.afterCaptureOpenEditor) }
        set { d.set(newValue, forKey: Key.afterCaptureOpenEditor) }
    }

    // MARK: Quick Access

    public static var quickAccessAutoClose: Bool {
        get { d.bool(forKey: Key.quickAccessAutoClose) }
        set { d.set(newValue, forKey: Key.quickAccessAutoClose) }
    }

    public static var quickAccessAutoCloseDelay: TimeInterval {
        get { max(d.double(forKey: Key.quickAccessAutoCloseDelay), 2) }
        set { d.set(newValue, forKey: Key.quickAccessAutoCloseDelay) }
    }

    public static var quickAccessSide: QuickAccessSide {
        get { QuickAccessSide(rawValue: d.string(forKey: Key.quickAccessSide) ?? "") ?? .right }
        set { d.set(newValue.rawValue, forKey: Key.quickAccessSide) }
    }

    // MARK: Capture behaviour

    public static var playSounds: Bool {
        get { d.bool(forKey: Key.playSounds) }
        set { d.set(newValue, forKey: Key.playSounds) }
    }

    public static var includeWindowShadow: Bool {
        get { d.bool(forKey: Key.includeWindowShadow) }
        set { d.set(newValue, forKey: Key.includeWindowShadow) }
    }

    /// Leave Finder's desktop icons out of screenshots and recordings.
    public static var hideDesktopIcons: Bool {
        get { d.bool(forKey: Key.hideDesktopIcons) }
        set { d.set(newValue, forKey: Key.hideDesktopIcons) }
    }

    public static var showCursorInScreenshots: Bool {
        get { d.bool(forKey: Key.showCursorInScreenshots) }
        set { d.set(newValue, forKey: Key.showCursorInScreenshots) }
    }

    public static var showMagnifier: Bool {
        get { d.bool(forKey: Key.showMagnifier) }
        set { d.set(newValue, forKey: Key.showMagnifier) }
    }

    /// Whether a capture waits to be saved until its floating thumbnail goes away, the way the Mac's
    /// own thumbnail works: Copy on the thumbnail then takes the capture to the clipboard instead,
    /// and nothing is saved. With the editor opening after each capture, the editor needs the file
    /// at once.
    public static func savesWhenThumbnailCloses(save: Bool, showThumbnail: Bool, openEditor: Bool) -> Bool {
        save && showThumbnail && !openEditor
    }

    /// Save Retina captures at 1x (halves the pixel dimensions on 2x displays).
    public static var downscaleRetina: Bool {
        get { d.bool(forKey: Key.downscaleRetina) }
        set { d.set(newValue, forKey: Key.downscaleRetina) }
    }

    public static var selfTimerSeconds: Int {
        get { min(max(d.integer(forKey: Key.selfTimerSeconds), 1), 60) }
        set { d.set(newValue, forKey: Key.selfTimerSeconds) }
    }

    // MARK: Recording

    /// Frame rates offered for recordings. A recording never exceeds its display's refresh rate
    /// (`NSScreen.maximumFramesPerSecond`), so the recorder clamps to that at start.
    public static let recordFPSChoices = [24, 30, 60, 90, 120, 144, 165, 240]

    /// Every frame rate a recording can ask for: the choices, or a custom rate in between.
    public static let recordFPSRange = 1...240

    /// The requested recording frame rate: one of `recordFPSChoices` or a custom rate in
    /// `recordFPSRange`.
    public static var recordFPS: Int {
        get {
            let value = d.integer(forKey: Key.recordFPS)
            return recordFPSRange.contains(value) ? value : 60
        }
        set { d.set(newValue, forKey: Key.recordFPS) }
    }

    /// The largest video a recording makes.
    public static var recordResolution: RecordingResolution {
        get { RecordingResolution(rawValue: d.string(forKey: Key.recordResolution) ?? "") ?? .full }
        set { d.set(newValue.rawValue, forKey: Key.recordResolution) }
    }

    public static var recordShowCursor: Bool {
        get { d.bool(forKey: Key.recordShowCursor) }
        set { d.set(newValue, forKey: Key.recordShowCursor) }
    }

    public static var recordShowClicks: Bool {
        get { d.bool(forKey: Key.recordShowClicks) }
        set { d.set(newValue, forKey: Key.recordShowClicks) }
    }

    public static var recordMicrophone: Bool {
        get { d.bool(forKey: Key.recordMicrophone) }
        set { d.set(newValue, forKey: Key.recordMicrophone) }
    }

    public static var recordSystemAudio: Bool {
        get { d.bool(forKey: Key.recordSystemAudio) }
        set { d.set(newValue, forKey: Key.recordSystemAudio) }
    }

    /// Core Audio unique ID of the microphone to record (`AVCaptureDevice.uniqueID`, which
    /// `SCStreamConfiguration.microphoneCaptureDeviceID` accepts); nil means the system default.
    public static var recordMicrophoneDevice: String? {
        get { d.string(forKey: Key.recordMicrophoneDevice).flatMap { $0.isEmpty ? nil : $0 } }
        set { d.set(newValue, forKey: Key.recordMicrophoneDevice) }
    }

    /// Show a live camera bubble on screen while recording, so the camera ends up in the video.
    public static var recordCamera: Bool {
        get { d.bool(forKey: Key.recordCamera) }
        set { d.set(newValue, forKey: Key.recordCamera) }
    }

    /// `AVCaptureDevice.uniqueID` of the camera to show; nil means the system default camera.
    public static var recordCameraDevice: String? {
        get { d.string(forKey: Key.recordCameraDevice).flatMap { $0.isEmpty ? nil : $0 } }
        set { d.set(newValue, forKey: Key.recordCameraDevice) }
    }

    public static var recordCameraSize: CameraBubbleSize {
        get { CameraBubbleSize(rawValue: d.string(forKey: Key.recordCameraSize) ?? "") ?? .medium }
        set { d.set(newValue.rawValue, forKey: Key.recordCameraSize) }
    }

    // MARK: History

    public static var historyEnabled: Bool {
        get { d.bool(forKey: Key.historyEnabled) }
        set { d.set(newValue, forKey: Key.historyEnabled) }
    }

    /// 0 means "keep forever".
    public static var historyRetentionDays: Int {
        get { max(d.integer(forKey: Key.historyRetentionDays), 0) }
        set { d.set(newValue, forKey: Key.historyRetentionDays) }
    }

    // MARK: State

    /// The last area captured, in global AppKit coordinates (points). Powers "Capture Previous Area".
    public static var lastCaptureRect: CGRect? {
        get {
            guard let a = d.array(forKey: Key.lastCaptureRect) as? [Double], a.count == 4 else { return nil }
            let r = CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
            return r.width >= 1 && r.height >= 1 ? r : nil
        }
        set {
            if let r = newValue {
                d.set([Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)], forKey: Key.lastCaptureRect)
            } else {
                d.removeObject(forKey: Key.lastCaptureRect)
            }
        }
    }

    public static var hasCompletedOnboarding: Bool {
        get { d.bool(forKey: Key.hasCompletedOnboarding) }
        set { d.set(newValue, forKey: Key.hasCompletedOnboarding) }
    }

    // MARK: Hotkeys

    /// Stored as JSON `{ action: combo | null }`. A missing entry means "use the default";
    /// an explicit `null` means the user cleared the shortcut.
    private static func storedHotkeys() -> [String: KeyCombo?] {
        guard let data = d.data(forKey: Key.hotkeys),
              let map = try? JSONDecoder().decode([String: KeyCombo?].self, from: data) else { return [:] }
        return map
    }

    public static func hotkey(for action: HotkeyAction) -> KeyCombo? {
        if let entry = storedHotkeys()[action.rawValue] { return entry }
        return action.defaultCombo
    }

    public static func setHotkey(_ combo: KeyCombo?, for action: HotkeyAction) {
        var map = storedHotkeys()
        map[action.rawValue] = .some(combo)
        if let data = try? JSONEncoder().encode(map) { d.set(data, forKey: Key.hotkeys) }
        postHotkeysChanged()
    }

    public static func resetHotkeys() {
        d.removeObject(forKey: Key.hotkeys)
        postHotkeysChanged()
    }

    /// The action currently bound to `combo`, if any (for conflict detection).
    public static func action(boundTo combo: KeyCombo) -> HotkeyAction? {
        HotkeyAction.allCases.first { hotkey(for: $0) == combo }
    }

    private static func postHotkeysChanged() {
        let post = { NotificationCenter.default.post(name: .gustyHotkeysDidChange, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}
