import AppKit
import AVFoundation
import GustyCore

// MARK: - Frame rates

/// The recording frame rates the Options menu offers on a screen.
enum CaptureToolbarFrameRates {
    /// Offered on every screen, whatever refresh rate it reports.
    static let alwaysOffered: Set<Int> = [24, 30, 60]

    /// The values of `choices` a screen that refreshes up to `screenMaximum` times a second can show,
    /// in order. 24, 30 and 60 are always offered.
    static func available(screenMaximum: Int, choices: [Int] = Prefs.recordFPSChoices) -> [Int] {
        choices.filter { $0 <= screenMaximum || alwaysOffered.contains($0) }
    }

    /// The offered rate that gets the checkmark: `stored` when it's offered, else the highest offered
    /// rate below it (the recorder caps a recording at the screen's rate).
    static func checked(stored: Int, available: [Int]) -> Int? {
        if available.contains(stored) { return stored }
        return available.last { $0 <= stored } ?? available.first
    }

    static func title(_ fps: Int) -> String { "\(fps) fps" }
}

// MARK: - Devices

/// A microphone or camera in the Options menu.
struct CaptureDeviceChoice: Equatable, Sendable {
    /// `AVCaptureDevice.uniqueID`; nil for the system default.
    let id: String?
    let name: String

    static let systemDefault = CaptureDeviceChoice(id: nil, name: "Default")
}

/// Lists microphones and cameras. Listing opens no device and needs no permission.
enum CaptureDevices {
    static let microphoneTypes: [AVCaptureDevice.DeviceType] = [.microphone, .external]
    static let cameraTypes: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]

    static func microphones() -> [CaptureDeviceChoice] {
        connected(microphoneTypes, mediaType: .audio)
    }

    static func cameras() -> [CaptureDeviceChoice] {
        connected(cameraTypes, mediaType: .video)
    }

    private static func connected(_ types: [AVCaptureDevice.DeviceType], mediaType: AVMediaType) -> [CaptureDeviceChoice] {
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: mediaType, position: .unspecified)
        return discovery.devices.map { CaptureDeviceChoice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// A device menu: Default, then each connected device once, by name.
    static func menuChoices(connected: [CaptureDeviceChoice]) -> [CaptureDeviceChoice] {
        var seen: Set<String> = []
        var devices: [CaptureDeviceChoice] = []
        for device in connected {
            guard let id = device.id, seen.insert(id).inserted else { continue }
            devices.append(device)
        }
        devices.sort(by: precedes)
        return [CaptureDeviceChoice.systemDefault] + devices
    }

    /// The device that gets the checkmark: the stored one while it's connected, else Default (which a
    /// recording uses meanwhile). Nil means Default.
    static func checked(stored: String?, connected: [CaptureDeviceChoice]) -> String? {
        guard let stored, connected.contains(where: { $0.id == stored }) else { return nil }
        return stored
    }

    private static func precedes(_ a: CaptureDeviceChoice, _ b: CaptureDeviceChoice) -> Bool {
        let order = a.name.localizedStandardCompare(b.name)
        if order != .orderedSame { return order == .orderedAscending }
        return (a.id ?? "") < (b.id ?? "")
    }
}

// MARK: - Menu contents

/// A choice made in the Options menu.
enum CaptureToolbarOption: Equatable {
    case timer(CaptureToolbarTimer)
    case frameRate(Int)
    /// A microphone (nil: Default). Also turns the microphone on.
    case microphone(String?)
    /// A camera (nil: Default). Also turns the camera on.
    case camera(String?)
    case cameraSize(CameraBubbleSize)
    /// Moves the camera bubble to a corner (an action, so never checked). Also turns the camera on.
    case cameraPosition(CameraBubbleCorner)
    case systemAudio(Bool)
    case showPointer(Bool)
    case highlightClicks(Bool)
}

/// One line of the Options menu.
enum CaptureToolbarMenuEntry: Equatable {
    case header(String)
    case separator
    case item(String, checked: Bool, option: CaptureToolbarOption)
    case submenu(String, enabled: Bool, entries: [CaptureToolbarMenuEntry])
}

/// What the Options menu shows: the current settings, the screen's frame rate limit and the
/// connected devices.
struct CaptureToolbarOptions: Equatable {
    var isRecording: Bool
    var timer: CaptureToolbarTimer
    var frameRate: Int
    /// `NSScreen.maximumFramesPerSecond` of the screen a recording would cover.
    var screenMaximumFPS: Int
    var microphones: [CaptureDeviceChoice]
    var microphoneDevice: String?
    var cameras: [CaptureDeviceChoice]
    var cameraDevice: String?
    var cameraSize: CameraBubbleSize
    var systemAudio: Bool
    var showPointer: Bool
    var highlightClicks: Bool

    /// The settings as they are now (from `Prefs`), with the toolbar's own state.
    static func current(isRecording: Bool, timer: CaptureToolbarTimer, screenMaximumFPS: Int,
                        microphones: [CaptureDeviceChoice], cameras: [CaptureDeviceChoice]) -> CaptureToolbarOptions {
        CaptureToolbarOptions(
            isRecording: isRecording,
            timer: timer,
            frameRate: Prefs.recordFPS,
            screenMaximumFPS: screenMaximumFPS,
            microphones: microphones,
            microphoneDevice: Prefs.recordMicrophoneDevice,
            cameras: cameras,
            cameraDevice: Prefs.recordCameraDevice,
            cameraSize: Prefs.recordCameraSize,
            systemAudio: Prefs.recordSystemAudio,
            showPointer: Prefs.recordShowCursor,
            highlightClicks: Prefs.recordShowClicks
        )
    }

    /// Timer in every mode; in the record modes also Frame Rate, then Recording (the microphone and
    /// camera submenus and the recording toggles). Checkmarks mark the current choices.
    var menuEntries: [CaptureToolbarMenuEntry] {
        var entries: [CaptureToolbarMenuEntry] = [.header("Timer")]
        for choice in CaptureToolbarTimer.allCases {
            entries.append(.item(choice.title, checked: choice == timer, option: .timer(choice)))
        }
        guard isRecording else { return entries }

        entries.append(.separator)
        entries.append(.header("Frame Rate"))
        let rates = CaptureToolbarFrameRates.available(screenMaximum: screenMaximumFPS)
        let checkedRate = CaptureToolbarFrameRates.checked(stored: frameRate, available: rates)
        for rate in rates {
            entries.append(.item(CaptureToolbarFrameRates.title(rate), checked: rate == checkedRate, option: .frameRate(rate)))
        }

        entries.append(.separator)
        entries.append(.header("Recording"))
        entries.append(.submenu("Microphone", enabled: !microphones.isEmpty, entries: microphoneEntries))
        entries.append(.submenu("Camera", enabled: !cameras.isEmpty, entries: cameraEntries))
        entries.append(.item("System Audio", checked: systemAudio, option: .systemAudio(!systemAudio)))
        entries.append(.item("Show Pointer", checked: showPointer, option: .showPointer(!showPointer)))
        entries.append(.item("Highlight Clicks", checked: highlightClicks, option: .highlightClicks(!highlightClicks)))
        return entries
    }

    private var microphoneEntries: [CaptureToolbarMenuEntry] {
        let checked = CaptureDevices.checked(stored: microphoneDevice, connected: microphones)
        return CaptureDevices.menuChoices(connected: microphones).map { device in
            .item(device.name, checked: device.id == checked, option: .microphone(device.id))
        }
    }

    /// The cameras, then the bubble sizes, then the corners the bubble can move to.
    private var cameraEntries: [CaptureToolbarMenuEntry] {
        let checked = CaptureDevices.checked(stored: cameraDevice, connected: cameras)
        var entries: [CaptureToolbarMenuEntry] = CaptureDevices.menuChoices(connected: cameras).map { device in
            .item(device.name, checked: device.id == checked, option: .camera(device.id))
        }
        entries.append(.separator)
        entries.append(.header("Size"))
        for size in CameraBubbleSize.allCases {
            entries.append(.item(size.displayName, checked: size == cameraSize, option: .cameraSize(size)))
        }
        entries.append(.separator)
        entries.append(.header("Position"))
        for corner in CameraBubbleCorner.allCases {
            entries.append(.item(corner.displayName, checked: false, option: .cameraPosition(corner)))
        }
        return entries
    }
}

// MARK: - Menu

/// Builds the Options menu as a standard `NSMenu`: section headers, checkmarks and submenus.
@MainActor
enum CaptureToolbarOptionsMenu {
    static func make(_ entries: [CaptureToolbarMenuEntry],
                     handler: @escaping @MainActor (CaptureToolbarOption) -> Void) -> NSMenu {
        let menu = NSMenu(title: "Options")
        fill(menu, with: entries, handler: handler)
        return menu
    }

    /// Replaces `menu`'s items (it may be open).
    static func fill(_ menu: NSMenu, with entries: [CaptureToolbarMenuEntry],
                     handler: @escaping @MainActor (CaptureToolbarOption) -> Void) {
        menu.autoenablesItems = false
        menu.removeAllItems()
        for entry in entries {
            menu.addItem(item(for: entry, handler: handler))
        }
    }

    private static func item(for entry: CaptureToolbarMenuEntry,
                             handler: @escaping @MainActor (CaptureToolbarOption) -> Void) -> NSMenuItem {
        switch entry {
        case let .header(title):
            return NSMenuItem.sectionHeader(title: title)
        case .separator:
            return NSMenuItem.separator()
        case let .item(title, checked, option):
            let item = CaptureToolbarMenuItem(title: title) { handler(option) }
            item.state = checked ? .on : .off
            return item
        case let .submenu(title, enabled, entries):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            fill(submenu, with: entries, handler: handler)
            item.submenu = submenu
            item.isEnabled = enabled
            return item
        }
    }
}

/// A menu item that runs a closure.
final class CaptureToolbarMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc func fire(_ sender: Any?) {
        MainActor.assumeIsolated { handler() }
    }
}
