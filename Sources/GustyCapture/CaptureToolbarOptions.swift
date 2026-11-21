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

/// A microphone or camera in the toolbar's Microphone or Camera menu.
struct CaptureDeviceChoice: Equatable, Sendable {
    /// `AVCaptureDevice.uniqueID`.
    let id: String
    let name: String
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

    /// The system's default microphone, which a recording uses when no other is chosen.
    static func defaultMicrophone() -> String? {
        AVCaptureDevice.default(for: .audio)?.uniqueID
    }

    /// The system's default camera, which the bubble uses when no other is chosen.
    static func defaultCamera() -> String? {
        AVCaptureDevice.default(for: .video)?.uniqueID
    }

    private static func connected(_ types: [AVCaptureDevice.DeviceType], mediaType: AVMediaType) -> [CaptureDeviceChoice] {
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: mediaType, position: .unspecified)
        return discovery.devices.map { CaptureDeviceChoice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// A device section: each connected device once, by name.
    static func menuChoices(connected: [CaptureDeviceChoice]) -> [CaptureDeviceChoice] {
        var seen: Set<String> = []
        var devices: [CaptureDeviceChoice] = []
        for device in connected where seen.insert(device.id).inserted {
            devices.append(device)
        }
        return devices.sorted(by: precedes)
    }

    /// The device that gets the checkmark: the stored one while it's connected, else the system
    /// default (which a recording uses meanwhile), else the first one. Nil when none is connected.
    static func checked(stored: String?, systemDefault: String?, connected: [CaptureDeviceChoice]) -> String? {
        let ids = connected.map(\.id)
        if let stored, ids.contains(stored) { return stored }
        if let systemDefault, ids.contains(systemDefault) { return systemDefault }
        return menuChoices(connected: connected).first?.id
    }

    private static func precedes(_ a: CaptureDeviceChoice, _ b: CaptureDeviceChoice) -> Bool {
        let order = a.name.localizedStandardCompare(b.name)
        if order != .orderedSame { return order == .orderedAscending }
        return a.id < b.id
    }
}

// MARK: - Menu contents

/// A choice made in one of the toolbar's menus.
enum CaptureToolbarOption: Equatable {
    /// Save captures to the save folder (instead of only copying them).
    case saveToFolder
    /// Copy captures to the clipboard (instead of saving them).
    case saveToClipboard
    /// Pick another save folder in a panel, then save there.
    case chooseFolder
    case timer(CaptureToolbarTimer)
    /// A microphone, or nil for None.
    case microphone(String?)
    /// A camera, or nil for None.
    case camera(String?)
    case cameraSize(CameraBubbleSize)
    /// Moves the camera bubble to a corner (an action, so never checked).
    case cameraPosition(CameraBubbleCorner)
    case frameRate(Int)
    case showThumbnail(Bool)
    case rememberSelection(Bool)
    case showPointer(Bool)
    case showClicks(Bool)
}

/// One line of a toolbar menu.
enum CaptureToolbarMenuEntry: Equatable {
    case header(String)
    case separator
    case item(String, checked: Bool, option: CaptureToolbarOption)
    case submenu(String, enabled: Bool, entries: [CaptureToolbarMenuEntry])
}

/// What the toolbar's menus show: the current settings, the connected devices and the screen's frame
/// rate limit.
struct CaptureToolbarOptions: Equatable {
    var isRecording: Bool
    /// The name of the folder captures save to.
    var saveFolderName: String
    var saves: Bool
    var copies: Bool
    var timer: CaptureToolbarTimer
    var microphoneOn: Bool
    var microphones: [CaptureDeviceChoice]
    var microphoneDevice: String?
    var defaultMicrophone: String?
    var cameraOn: Bool
    var cameras: [CaptureDeviceChoice]
    var cameraDevice: String?
    var defaultCamera: String?
    var cameraSize: CameraBubbleSize
    var frameRate: Int
    /// `NSScreen.maximumFramesPerSecond` of the screen a recording would cover.
    var screenMaximumFPS: Int
    var showThumbnail: Bool
    var rememberSelection: Bool
    /// Screenshots or recordings show the pointer, whichever the mode makes.
    var showPointer: Bool
    var showClicks: Bool

    /// The settings as they are now (from `Prefs`), with the toolbar's own state.
    static func current(isRecording: Bool, timer: CaptureToolbarTimer, rememberSelection: Bool, screenMaximumFPS: Int,
                        microphones: [CaptureDeviceChoice], cameras: [CaptureDeviceChoice]) -> CaptureToolbarOptions {
        CaptureToolbarOptions(
            isRecording: isRecording,
            saveFolderName: FileManager.default.displayName(atPath: SaveLocation.currentFolder().path),
            saves: Prefs.afterCaptureSave,
            copies: Prefs.afterCaptureCopyToClipboard,
            timer: timer,
            microphoneOn: Prefs.recordMicrophone,
            microphones: microphones,
            microphoneDevice: Prefs.recordMicrophoneDevice,
            defaultMicrophone: CaptureDevices.defaultMicrophone(),
            cameraOn: Prefs.recordCamera,
            cameras: cameras,
            cameraDevice: Prefs.recordCameraDevice,
            defaultCamera: CaptureDevices.defaultCamera(),
            cameraSize: Prefs.recordCameraSize,
            frameRate: Prefs.recordFPS,
            screenMaximumFPS: screenMaximumFPS,
            showThumbnail: Prefs.afterCaptureShowQuickAccess,
            rememberSelection: rememberSelection,
            showPointer: isRecording ? Prefs.recordShowCursor : Prefs.showCursorInScreenshots,
            showClicks: Prefs.recordShowClicks
        )
    }

    /// What `menu` shows.
    func entries(for menu: CaptureToolbarMenuKind) -> [CaptureToolbarMenuEntry] {
        switch menu {
        case .options: menuEntries
        case .microphone: microphoneEntries
        case .camera: cameraEntries
        }
    }

    /// The Options menu: Save to, Timer and Options, the sections of the Mac's own screenshot toolbar.
    /// The record modes add Show Mouse Clicks and the frame rate to Options. Checkmarks mark the
    /// current choices.
    var menuEntries: [CaptureToolbarMenuEntry] {
        var entries: [CaptureToolbarMenuEntry] = [.header("Save to")]
        entries.append(.item(saveFolderName, checked: saves, option: .saveToFolder))
        entries.append(.item("Clipboard", checked: copies, option: .saveToClipboard))
        entries.append(.item("Other Location…", checked: false, option: .chooseFolder))

        entries.append(.separator)
        entries.append(.header("Timer"))
        for choice in CaptureToolbarTimer.allCases {
            entries.append(.item(choice.title, checked: choice == timer, option: .timer(choice)))
        }


        entries.append(.separator)
        entries.append(.header("Options"))
        entries.append(.item("Show Floating Thumbnail", checked: showThumbnail, option: .showThumbnail(!showThumbnail)))
        entries.append(.item("Remember Last Selection", checked: rememberSelection,
                             option: .rememberSelection(!rememberSelection)))
        entries.append(.item("Show Mouse Pointer", checked: showPointer, option: .showPointer(!showPointer)))
        guard isRecording else { return entries }
        entries.append(.item("Show Mouse Clicks", checked: showClicks, option: .showClicks(!showClicks)))
        entries.append(.submenu("Frame Rate", enabled: true, entries: frameRateEntries))
        return entries
    }

    /// The microphone toggle's menu: None, then each connected microphone.
    var microphoneEntries: [CaptureToolbarMenuEntry] {
        [.header("Microphone")]
            + deviceEntries(isOn: microphoneOn, devices: microphones, stored: microphoneDevice,
                            systemDefault: defaultMicrophone, option: CaptureToolbarOption.microphone)
    }

    /// The camera toggle's menu: None, then each connected camera, then the bubble's sizes. The corners
    /// the bubble can move to follow while it's showing.
    var cameraEntries: [CaptureToolbarMenuEntry] {
        var entries: [CaptureToolbarMenuEntry] = [.header("Camera")]
        entries += deviceEntries(isOn: cameraOn, devices: cameras, stored: cameraDevice,
                                 systemDefault: defaultCamera, option: CaptureToolbarOption.camera)
        entries.append(.separator)
        entries.append(.header("Size"))
        for size in CameraBubbleSize.allCases {
            entries.append(.item(size.displayName, checked: size == cameraSize, option: .cameraSize(size)))
        }
        guard cameraOn, !cameras.isEmpty else { return entries }
        entries.append(.separator)
        entries.append(.header("Position"))
        for corner in CameraBubbleCorner.allCases {
            entries.append(.item(corner.displayName, checked: false, option: .cameraPosition(corner)))
        }
        return entries
    }

    /// None, then each connected device. The checkmark is on None while it's off.
    private func deviceEntries(isOn: Bool, devices: [CaptureDeviceChoice], stored: String?, systemDefault: String?,
                               option: (String?) -> CaptureToolbarOption) -> [CaptureToolbarMenuEntry] {
        let checked = isOn ? CaptureDevices.checked(stored: stored, systemDefault: systemDefault, connected: devices) : nil
        var entries: [CaptureToolbarMenuEntry] = [.item("None", checked: !isOn || checked == nil, option: option(nil))]
        for device in CaptureDevices.menuChoices(connected: devices) {
            entries.append(.item(device.name, checked: device.id == checked, option: option(device.id)))
        }
        return entries
    }

    private var frameRateEntries: [CaptureToolbarMenuEntry] {
        let rates = CaptureToolbarFrameRates.available(screenMaximum: screenMaximumFPS)
        let checkedRate = CaptureToolbarFrameRates.checked(stored: frameRate, available: rates)
        return rates.map { rate in
            .item(CaptureToolbarFrameRates.title(rate), checked: rate == checkedRate, option: .frameRate(rate))
        }
    }
}

// MARK: - Menu

/// Builds a toolbar menu as a standard `NSMenu`: section headers, checkmarks and submenus.
@MainActor
enum CaptureToolbarOptionsMenu {
    static func make(_ entries: [CaptureToolbarMenuEntry], title: String = CaptureToolbarMenuKind.options.title,
                     handler: @escaping @MainActor (CaptureToolbarOption) -> Void) -> NSMenu {
        let menu = NSMenu(title: title)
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
