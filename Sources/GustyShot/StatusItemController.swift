import AppKit
import Combine
import GustyCapture
import GustyCore
import GustyQuickAccess
import GustyRecord
import GustySettings

/// The menu bar extra: a template SF Symbol and a standard `NSMenu`, rebuilt each time it opens.
/// While recording, the icon turns into a red record symbol with the elapsed time and "Stop
/// Recording" becomes the first menu item.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private static let idleSymbol = "camera.aperture"
    private static let recordingSymbol = "record.circle.fill"

    private let coordinator: CaptureCoordinator
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var cancellables = Set<AnyCancellable>()
    /// The "Stop Recording" item while the menu is built for a recording, to update its time live.
    private weak var stopItem: NSMenuItem?

    init(coordinator: CaptureCoordinator) {
        self.coordinator = coordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        statusItem.button?.imagePosition = .imageLeading
        updateButton(isRecording: false, elapsed: 0)

        AppRouter.shared.statusItemButton = { [weak self] in self?.visibleButton }

        // @Published emits before the property changes, so use the emitted values. Deliver on
        // the main queue, not `RunLoop.main`: the run-loop scheduler only runs in the default
        // mode, so while the menu is open (event-tracking mode) the time would freeze.
        let recorder = ScreenRecorder.shared
        recorder.$isRecording
            .combineLatest(recorder.$elapsed)
            .removeDuplicates { $0.0 == $1.0 && Int($0.1) == Int($1.1) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecording, elapsed in
                MainActor.assumeIsolated {
                    self?.updateButton(isRecording: isRecording, elapsed: elapsed)
                    self?.stopItem?.subtitle = Self.elapsedSubtitle(elapsed)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: Status bar button

    /// The status item's button, if people can actually see it right now.
    var visibleButton: NSStatusBarButton? {
        guard statusItem.isVisible, let button = statusItem.button, let window = button.window,
              window.occlusionState.contains(.visible),
              NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else { return nil }
        return button
    }

    /// Opens the menu bar menu, as if the icon had been clicked. Falls back to Settings when the
    /// icon can't be seen (e.g. hidden behind the notch by too many menu bar items).
    func revealMenu() {
        guard let button = visibleButton else {
            SettingsWindow.show()
            return
        }
        button.performClick(nil)
    }

    private func updateButton(isRecording: Bool, elapsed: TimeInterval) {
        guard let button = statusItem.button else { return }
        if isRecording {
            let config = NSImage.SymbolConfiguration(hierarchicalColor: .systemRed)
            let image = NSImage(systemSymbolName: Self.recordingSymbol, accessibilityDescription: "GustyShot, recording")?
                .withSymbolConfiguration(config)
            image?.isTemplate = false
            button.image = image
            button.attributedTitle = NSAttributedString(
                string: " " + Self.format(elapsed),
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]
            )
            button.toolTip = "Recording \(Self.format(elapsed))"
        } else {
            let image = NSImage(systemSymbolName: Self.idleSymbol, accessibilityDescription: "GustyShot")
            image?.isTemplate = true
            button.image = image
            button.title = ""
            button.toolTip = "GustyShot"
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        stopItem = nil
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        let recorder = ScreenRecorder.shared

        if !ScreenCapture.hasPermission() {
            let allow = item("Allow Screen Recording…", symbol: "exclamationmark.lock", action: #selector(MenuActions.showOnboarding(_:)))
            allow.target = MenuActions.shared
            menu.addItem(allow)
            menu.addItem(.separator())
        }

        if recorder.isRecording {
            let stop = actionItem(.recordScreen, title: "Stop Recording", symbol: "stop.circle")
            // ⌃⌘⎋ stops a recording, as on any Mac (registered while one runs).
            let combo = HotkeyCenter.stopRecordingCombo
            stop.keyEquivalent = combo.menuKeyEquivalent
            stop.keyEquivalentModifierMask = combo.modifierFlags
            stop.toolTip = nil
            stop.subtitle = Self.elapsedSubtitle(recorder.elapsed)
            stop.setAccessibilityLabel("Stop Recording, \(Self.format(recorder.elapsed)) recorded")
            menu.addItem(stop)
            stopItem = stop
            menu.addItem(.separator())
        }

        menu.addItem(actionItem(.captureArea))
        menu.addItem(actionItem(.captureWindow))
        menu.addItem(actionItem(.captureFullscreen))
        let previous = actionItem(.capturePreviousArea)
        previous.isEnabled = Prefs.lastCaptureRect != nil
        menu.addItem(previous)
        menu.addItem(.separator())

        menu.addItem(actionItem(.captureText))
        menu.addItem(actionItem(.captureScrolling))
        menu.addItem(actionItem(.selfTimer))
        menu.addItem(.separator())

        if !recorder.isRecording {
            let record = actionItem(.recordScreen)
            if recorder.isBusy {
                record.isEnabled = false
                record.subtitle = "Starting…"
            }
            menu.addItem(record)
            menu.addItem(.separator())
        }

        let pin = actionItem(.pinFromClipboard)
        pin.isEnabled = Self.clipboardHasImage()
        menu.addItem(pin)
        menu.addItem(actionItem(.openHistory, title: "Show History…"))
        // The only keyboard / VoiceOver way into the thumbnails, which never take focus by themselves.
        let latest = item("Show Latest Thumbnail", symbol: "photo.on.rectangle", action: #selector(focusLatestThumbnail(_:)))
        latest.target = self
        latest.isEnabled = QuickAccess.shared.hasCards
        menu.addItem(latest)
        menu.addItem(.separator())

        let settings = item("Settings…", symbol: "gearshape", action: #selector(MenuActions.showSettings(_:)))
        settings.target = MenuActions.shared
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = .command
        menu.addItem(settings)

        let about = item("About GustyShot", symbol: "info.circle", action: #selector(MenuActions.showAbout(_:)))
        about.target = MenuActions.shared
        menu.addItem(about)

        let quit = item("Quit GustyShot", symbol: "power", action: #selector(MenuActions.quit(_:)))
        quit.target = MenuActions.shared
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = .command
        menu.addItem(quit)
    }

    private func item(_ title: String, symbol: String, action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.isEnabled = true
        return item
    }

    /// A menu item that runs `action` through the coordinator and shows its global shortcut.
    private func actionItem(_ action: HotkeyAction, title: String? = nil, symbol: String? = nil) -> NSMenuItem {
        let item = item(title ?? action.title, symbol: symbol ?? action.symbolName, action: #selector(performAction(_:)))
        item.target = self
        item.representedObject = action.rawValue
        if let combo = Prefs.hotkey(for: action) {
            if HotkeyCenter.shared.failedActions.contains(action) {
                // Display only what actually works; say why the shortcut is missing.
                item.toolTip = "Another app is using \(combo.displayString)."
            } else {
                item.keyEquivalent = combo.menuKeyEquivalent
                item.keyEquivalentModifierMask = combo.modifierFlags
            }
        }
        return item
    }

    @objc private func focusLatestThumbnail(_ sender: NSMenuItem) {
        QuickAccess.shared.focusLatest()
    }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = HotkeyAction(rawValue: raw) else { return }
        coordinator.perform(action)
    }

    // MARK: Helpers

    /// Checks the clipboard's types only (never reads its contents), for "Pin Clipboard Image".
    private static func clipboardHasImage() -> Bool {
        let pasteboard = NSPasteboard.general
        if pasteboard.availableType(from: [.png, .tiff]) != nil { return true }
        return pasteboard.availableType(from: [.fileURL]) != nil
    }

    private static func elapsedSubtitle(_ elapsed: TimeInterval) -> String {
        "\(format(elapsed)) recorded"
    }

    /// "0:07", "12:34", "1:02:03".
    static func format(_ elapsed: TimeInterval) -> String {
        let total = max(Int(elapsed), 0)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
