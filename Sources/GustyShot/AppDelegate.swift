import AppKit
import Combine
import GustyAnnotate
import GustyCore
import GustyHistory
import GustyPin
import GustyQuickAccess
import GustyRecord
import GustySettings

/// Launches the menu bar app: preferences, housekeeping, cross-module wiring, global shortcuts,
/// the status item and (on first launch) onboarding.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Strong reference; `NSApplication.delegate` is weak.
    static var instance: AppDelegate?

    private let coordinator = CaptureCoordinator.shared
    private var statusItem: StatusItemController?
    private var stopShortcut: AnyCancellable?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A menu bar app has no visible menu bar, but a main menu still gives every window the
        // standard key equivalents (⌘W, ⌘C, ⌘V, ⌘Z…) through the responder chain.
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `open GustyShot.app --args --reset-setup` starts setup over: welcome screen and default
        // shortcuts. (The sandbox keeps preferences private, so this is the way to reset them.)
        if CommandLine.arguments.contains("--reset-setup") {
            OnboardingWindow.resetSetup()
        }
        // Start the custom save folder's security scope now, so files saved there (and listed in
        // History) are reachable before this session's first save. Off the main thread, as
        // resolving a bookmark to an external or network volume can take a moment.
        Task.detached(priority: .userInitiated) { SaveLocation.activateCustomFolder() }
        // History retention and temporary-file cleanup, now and while the app runs.
        Housekeeping.shared.start()

        wireRouter()

        let hotkeys = HotkeyCenter.shared
        hotkeys.handler = { [coordinator] action in coordinator.perform(action) }
        hotkeys.start()
        // ⌃⌘⎋ stops a recording, as on any Mac. It's registered only while one runs. `@Published`
        // emits before the property changes, so use the emitted value.
        stopShortcut = ScreenRecorder.shared.$isRecording
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { isRecording in
                MainActor.assumeIsolated {
                    HotkeyCenter.shared.setStopRecordingShortcut(isRecording ? { ScreenRecorder.shared.stop() } : nil)
                }
            }

        statusItem = StatusItemController(coordinator: coordinator)

        // `open GustyShot.app --args --show-welcome` replays the welcome screen (handy after setup).
        if !Prefs.hasCompletedOnboarding || CommandLine.arguments.contains("--show-welcome") {
            OnboardingWindow.show()
        }

        TextRecognitionWarmUp.schedule()
    }

    /// Every cross-module call goes through `AppRouter`; this is the only place that knows all modules.
    private func wireRouter() {
        let router = AppRouter.shared
        let coordinator = self.coordinator
        router.openEditor = { capture, sourceURL in AnnotationEditor.open(capture, sourceURL: sourceURL) }
        router.pin = { capture in Pins.pin(capture) }
        router.showQuickAccess = { capture, savedURL in QuickAccess.shared.show(capture, savedURL: savedURL) }
        router.showRecordingQuickAccess = { result, savedURL in QuickAccess.shared.show(recording: result, savedURL: savedURL) }
        router.deliverRecording = { result in coordinator.startDeliveringRecording(result) }
        router.exportGIF = { videoURL in try await GIFExporter.export(videoURL: videoURL) }
        router.perform = { action in coordinator.perform(action) }
        router.openSettings = { SettingsWindow.show() }
        router.openHistory = { HistoryWindow.show() }
        router.showOnboarding = { OnboardingWindow.show() }
        // An area shows the camera bubble inside it, clear of the capture toolbar; nil hides it,
        // except while a recording owns it.
        router.showCameraPreview = { area, avoiding in
            if let area, Prefs.recordCamera {
                CameraOverlay.shared.show(keepingInside: area, avoiding: avoiding)
            } else if !ScreenRecorder.shared.isBusy {
                CameraOverlay.shared.hidePreview()
            }
        }
        router.moveCameraBubble = { corner in CameraOverlay.shared.move(to: corner) }
    }

    /// Opening the app again from Finder or Spotlight while it runs should visibly do something —
    /// but not throw a window at people. Mid-setup, bring back the welcome screen; otherwise
    /// open the menu bar menu so it's clear where GustyShot lives (Settings… is right there).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !Prefs.hasCompletedOnboarding || !CGPreflightScreenCaptureAccess() {
            OnboardingWindow.show()
        } else if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
            // Pins and thumbnails don't count as windows here. Let the reopen event finish
            // before menu tracking starts.
            DispatchQueue.main.async { [weak self] in self?.statusItem?.revealMenu() }
        }
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recording = ScreenRecorder.shared.isBusy
        let unsavedEdits = AnnotationEditor.hasUnsavedChanges
        guard recording || unsavedEdits else {
            guard hasWorkInFlight else { return .terminateNow }
            finishStoppedRecordingsThenTerminate()
            return .terminateLater
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        switch (recording, unsavedEdits) {
        case (true, true):
            alert.messageText = "Quit GustyShot While Recording?"
            alert.informativeText = "The screen recording in progress will be discarded, and changes in open editor windows will be lost."
        case (true, false):
            alert.messageText = "Quit GustyShot While Recording?"
            alert.informativeText = "The screen recording in progress will be discarded."
        default:
            alert.messageText = "Quit GustyShot Without Saving?"
            alert.informativeText = "Changes in open editor windows will be lost."
        }
        let quit = alert.addButton(withTitle: "Quit")
        quit.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        if recording {
            discardRecordingThenTerminate()
            return .terminateLater
        }
        guard hasWorkInFlight else { return .terminateNow }
        finishStoppedRecordingsThenTerminate()
        return .terminateLater
    }

    /// A stopped recording is still on its way, or a thumbnail holds back a save that quitting
    /// would lose.
    private var hasWorkInFlight: Bool {
        hasStoppedRecordingInFlight || QuickAccess.shared.hasPendingSaves
    }

    /// A recording was stopped but is still being finalised (by the recorder) or moved, recorded
    /// in history and shown (by the coordinator). Quitting now would lose it.
    private var hasStoppedRecordingInFlight: Bool {
        ScreenRecorder.shared.isFinishing || coordinator.pendingRecordingDeliveries > 0
    }

    /// Lets a stopped recording finish being delivered, then saves what the thumbnails hold back,
    /// before quitting. Each step waits at most a minute (moving a long recording to a slow volume
    /// can take a while; quitting must never hang).
    private func finishStoppedRecordingsThenTerminate() {
        Task { @MainActor in
            await self.waitForStoppedRecordings(atMost: .seconds(60))
            await QuickAccess.shared.finishSaving(atMost: .seconds(60))
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private func waitForStoppedRecordings(atMost limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while hasStoppedRecordingInFlight, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The alert promised to discard the recording, but `ScreenRecorder.cancel()` only starts
    /// that (stop the stream, then delete the file) in a task that wouldn't run if the process
    /// exited right away. Wait for the partial file to go (briefly), delete it ourselves if it's
    /// still there, then quit.
    private func discardRecordingThenTerminate() {
        let recorder = ScreenRecorder.shared
        let partial = recorder.isRecording ? Housekeeping.activeRecordingFile(elapsed: recorder.elapsed) : nil
        recorder.cancel()
        Task { @MainActor in
            let fm = FileManager.default
            // While still starting there may be no file yet; give `start` a moment to clean up.
            let deadline = ContinuousClock.now + (partial == nil ? .seconds(1) : .seconds(3))
            while ContinuousClock.now < deadline {
                if let partial, !fm.fileExists(atPath: partial.path) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if let partial { try? fm.removeItem(at: partial) }
            // An earlier recording stopped just before may still be on its way to the save folder.
            await self.waitForStoppedRecordings(atMost: .seconds(60))
            await QuickAccess.shared.finishSaving(atMost: .seconds(60))
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}

/// The (invisible) main menu of an accessory app: it exists so standard key equivalents reach
/// whichever GustyShot window is key.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu(title: AppInfo.name)
        appMenu.addItem(withTitle: "About \(AppInfo.name)", action: #selector(MenuActions.showAbout(_:)), keyEquivalent: "")
            .target = MenuActions.shared
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(MenuActions.showSettings(_:)), keyEquivalent: ",")
            .target = MenuActions.shared
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(AppInfo.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        addSubmenu(appMenu, to: main)

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        addSubmenu(fileMenu, to: main)

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: #selector(UndoResponder.undo(_:)), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: #selector(UndoResponder.redo(_:)), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        addSubmenu(editMenu, to: main)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        addSubmenu(windowMenu, to: main)
        NSApp.windowsMenu = windowMenu

        return main
    }

    private static func addSubmenu(_ menu: NSMenu, to main: NSMenu) {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
    }
}

/// The standard `undo:` / `redo:` responder actions (implemented by NSWindow and text views), so
/// the Edit menu can name them with `#selector`.
@objc protocol UndoResponder {
    func undo(_ sender: Any?)
    func redo(_ sender: Any?)
}

/// Targets for menu items that open GustyShot windows.
@MainActor
final class MenuActions: NSObject {
    static let shared = MenuActions()

    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }
    @objc func showAbout(_ sender: Any?) { SettingsWindow.show(tab: .about) }
    @objc func showOnboarding(_ sender: Any?) { OnboardingWindow.show() }
    @objc func quit(_ sender: Any?) { NSApp.terminate(sender) }
}
