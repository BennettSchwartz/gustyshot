import AppKit
import AVFoundation
import GustyCore

// MARK: - View

/// What one screen of the capture toolbar's overlay shows. Views diff against the previous state.
struct CaptureToolbarOverlayState: Equatable {
    /// View-local area selection (area modes).
    var selection: CGRect?
    /// Dim the whole screen (it isn't the one being captured or recorded).
    var dimAll = false
    var handles = false
    var sizeBadge = false
    /// View-local frame of the highlighted window (window mode).
    var highlight: CGRect?
    /// Name on the highlighted window, and the app whose icon it shows.
    var windowBadge: String?
    var windowBadgePID: pid_t?
    /// Outline the whole screen (screen modes).
    var outline = false
}

/// One screen of the capture toolbar's overlay. The live screen shows through; the toolbar itself is
/// added by the session to the screen it is on.
final class CaptureToolbarOverlayView: OverlayView {
    private let chrome = SelectionChrome()
    private let outline = CAShapeLayer()
    private let sizeBadge = GlassCapsuleLabel()
    private let windowBadge = GlassCapsuleLabel(font: .systemFont(ofSize: 13, weight: .semibold), height: 28)
    private var state = CaptureToolbarOverlayState()
    private var iconCache: [pid_t: NSImage] = [:]

    init(screenIndex: Int, screenFrame: CGRect, scale: CGFloat) {
        super.init(screenIndex: screenIndex, screenFrame: screenFrame)
        guard let root = canvas.layer else { return }
        // Nearly transparent fill so every pixel of the overlay receives the mouse.
        root.backgroundColor = NSColor.black.withAlphaComponent(0.003).cgColor
        chrome.install(in: root, bounds: bounds, scale: scale)

        let lineWidth: CGFloat = 3
        outline.actions = OverlayView.noActions
        outline.frame = bounds
        outline.contentsScale = max(scale, 1)
        outline.fillColor = nil
        outline.lineWidth = lineWidth
        outline.path = CGPath(rect: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), transform: nil)
        outline.isHidden = true
        root.addSublayer(outline)
        refreshOutlineColor()

        addSubview(windowBadge)
        addSubview(sizeBadge)
    }

    func apply(_ new: CaptureToolbarOverlayState) {
        guard new != state else { return }
        let old = state
        state = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        chrome.setSelection(new.selection, dimAll: new.dimAll, showHandles: new.handles)
        outline.isHidden = !new.outline

        if new.sizeBadge, let r = new.selection {
            sizeBadge.set(text: SelectionMath.sizeLabel(r.size))
            sizeBadge.setFrameOrigin(SelectionMath.hudOrigin(size: sizeBadge.frame.size, near: r, in: bounds,
                                                             gap: 8, alignment: .leading))
            sizeBadge.isHidden = false
        } else {
            sizeBadge.isHidden = true
        }

        if new.highlight != old.highlight || new.windowBadge != old.windowBadge || new.windowBadgePID != old.windowBadgePID {
            chrome.setHighlight(new.highlight)
            if let text = new.windowBadge, let r = new.highlight {
                windowBadge.set(text: text, icon: icon(for: new.windowBadgePID))
                windowBadge.setFrameOrigin(CaptureToolbarLayout.windowBadgeOrigin(size: windowBadge.frame.size,
                                                                                  window: r, in: bounds))
                windowBadge.isHidden = false
            } else {
                windowBadge.isHidden = true
            }
        }
    }

    func refreshColors() {
        chrome.refreshColors()
        refreshOutlineColor()
    }

    private func refreshOutlineColor() {
        let alpha: CGFloat = OverlayStyle.increasedContrast ? 1 : 0.8
        outline.strokeColor = NSColor.controlAccentColor.withAlphaComponent(alpha).cgColor
    }

    private func icon(for pid: pid_t?) -> NSImage? {
        guard let pid else { return nil }
        if let cached = iconCache[pid] { return cached }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        if let icon { iconCache[pid] = icon }
        return icon
    }

    /// The session sets the cursor itself as the pointer moves.
    override func resetCursorRects() {}
}

// MARK: - Session

/// Runs the capture toolbar: a live overlay on every screen with a Liquid Glass toolbar for choosing
/// between an area, window or screen screenshot and an area or screen recording.
@MainActor
final class CaptureToolbarSession: OverlayEventHandler {
    enum Result {
        case cancelled
        /// `timer`: seconds of countdown to run before acting (0 for none).
        case confirmed(CaptureToolbarAction, timer: Int)
    }

    private let screens: [NSScreen]
    private let frames: [CGRect]
    private let memory: CaptureToolbarMemory
    private let model: CaptureToolbarModel
    private let editor: SelectionEditor
    private let activation = ActivationGuard()
    /// The app that was frontmost before the toolbar opened (focus goes back to it).
    private let previousApp: pid_t?

    private var overlays: [(window: OverlayWindow, view: CaptureToolbarOverlayView)] = []
    private var toolbar: CaptureToolbarHostingView?
    /// The toolbar's frame (AppKit global, including its transparent padding).
    private var toolbarFrame: CGRect?
    /// The screen `toolbarFrame` is on.
    private var toolbarScreen: Int?
    /// The toolbar's glass (AppKit global), which the camera bubble stays clear of.
    private var toolbarGlassFrame: CGRect?
    /// How far the toolbar was dragged from where it normally sits.
    private var toolbarOffset: CGSize
    /// `toolbarOffset` when the current drag began.
    private var dragStartOffset: CGSize?
    /// The screen the toolbar is on, which is also the one the screen modes capture or record.
    private var target: Int
    private var continuation: CheckedContinuation<Result, Never>?
    private var observers: [NSObjectProtocol] = []
    private var becameActive = false

    /// Front-to-back windows, snapshotted on entering window mode.
    private var windows: [WindowCandidate] = []
    private var hovered: WindowCandidate?
    private var windowClickPending = false
    /// The mouse went down on a screen in a screen mode: releasing it there captures or records it.
    private var screenClickPending = false
    /// A panel or an alert is open, such as Other Location's (the overlay is hidden meanwhile).
    private var runningModal = false
    /// The mouse went down on the toolbar: the drag and release that follow belong to it.
    private var pressOnToolbar = false
    /// The area was drawn, moved or resized during this session.
    private var areaChanged = false
    private var cameraShown = false
    /// Connected devices, refreshed as devices come and go and whenever a menu opens.
    private var microphones: [CaptureDeviceChoice] = []
    private var cameras: [CaptureDeviceChoice] = []
    /// The toolbar menu that's open, if any.
    private var openMenu: (kind: CaptureToolbarMenuKind, menu: NSMenu)?

    init(screens: [NSScreen], memory: CaptureToolbarMemory = CaptureToolbarMemory()) {
        self.screens = screens
        self.frames = screens.map(\.frame)
        self.memory = memory
        let pointer = NSEvent.mouseLocation
        editor = SelectionEditor(frames: frames, pointer: pointer)
        // The input toggles start from the settings and follow them (`settingsDidChange()`).
        model = CaptureToolbarModel(mode: memory.mode, microphoneOn: Prefs.recordMicrophone,
                                    systemAudioOn: Prefs.recordSystemAudio, cameraOn: Prefs.recordCamera)
        toolbarOffset = memory.offset
        // The toolbar starts on the screen under the pointer; the area may be on another screen.
        target = CaptureToolbarLogic.screenIndex(containing: pointer, in: frames)
        let remembered = memory.rememberSelection ? memory.area : nil
        if let initial = CaptureToolbarLogic.initialArea(remembered: remembered, screenFrames: frames, pointer: pointer) {
            editor.select(initial.rect, screenIndex: initial.screenIndex)
        }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front?.processIdentifier
    }

    func run() async -> Result {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            present()
        }
    }

    // MARK: Presentation

    private func present() {
        for (i, screen) in screens.enumerated() {
            let window = OverlayWindow(screen: screen)
            window.autorecalculatesKeyViewLoop = true
            let view = CaptureToolbarOverlayView(screenIndex: i, screenFrame: frames[i], scale: screen.backingScaleFactor)
            view.handler = self
            window.contentView = view
            window.initialFirstResponder = view
            overlays.append((window, view))
        }

        model.onClose = { [weak self] in self?.cancel() }
        model.onConfirm = { [weak self] in self?.confirm() }
        model.onSelectMode = { [weak self] mode in self?.select(mode) }
        model.onToggle = { [weak self] input in self?.toggle(input) }
        model.onShowMenu = { [weak self] menu in self?.scheduleMenu(menu) }
        model.onDrag = { [weak self] drag in self?.dragToolbar(drag) }
        let toolbar = CaptureToolbarHostingView(rootView: CaptureToolbarView(model: model))
        toolbar.sizingOptions = [.intrinsicContentSize]
        toolbar.onSizeChange = { [weak self] in self?.schedulePlacement() }
        self.toolbar = toolbar

        // The toolbar goes first, so the camera preview knows where to stay clear of it.
        placeToolbar()
        enterMode()

        activation.activateSelf()
        for (i, overlay) in overlays.enumerated() where i != target {
            overlay.window.orderFrontRegardless()
        }
        if overlays.indices.contains(target) {
            overlays[target].window.makeKeyAndOrderFront(nil)
            overlays[target].window.makeFirstResponder(overlays[target].view)
        }
        let pointer = editor.pointer
        let pointerScreen = CaptureToolbarLogic.screenIndex(containing: pointer, in: frames)
        if overlays.indices.contains(pointerScreen) {
            overlayCursor(overlays[pointerScreen].view, at: pointer).set()
        }

        observe()
        render()
        announceForAccessibility(spokenStatus())
        // Listing devices can take a moment the first time: after the overlay is up.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.cancelled) }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive = true }
        })
        // Keep the input toggles in step, such as when the camera bubble's Hide Camera item turns the
        // camera off.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsDidChange() }
        })
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.devicesDidChange() }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // The user switched apps (e.g. ⌘-Tab): Return and Esc would now go to that app while the
            // overlay still covers every screen, so cancel and leave focus where they put it.
            MainActor.assumeIsolated {
                guard let self, self.becameActive, !self.runningModal else { return }
                self.activation.forgo()
                self.finish(.cancelled)
            }
        })
        if NSApp.isActive { becameActive = true }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.overlays.forEach { $0.view.refreshColors() } }
        })
    }

    private func finish(_ result: Result) {
        guard let continuation else { return }
        self.continuation = nil
        for token in observers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers.removeAll()

        // A recording takes the camera preview over; everything else ends it.
        var recording = false
        if case let .confirmed(action, _) = result, case .record = action { recording = true }
        if !recording { hideCameraPreview(force: true) }

        toolbar?.onSizeChange = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
        model.onClose = {}
        model.onConfirm = {}
        model.onSelectMode = { _ in }
        model.onToggle = { _ in }
        model.onShowMenu = { _ in }
        model.onDrag = { _ in }
        openMenu?.menu.cancelTrackingWithoutAnimation()
        openMenu = nil
        for overlay in overlays {
            overlay.view.handler = nil
            overlay.window.orderOut(nil)
            overlay.window.close()
        }
        overlays.removeAll()
        NSCursor.arrow.set()
        // GustyShot stays active for now: `CaptureSelection` hands focus back once it knows whether the
        // capture opens the editor (which needs GustyShot to stay in front).
        continuation.resume(returning: result)
    }

    private func confirm() {
        if model.mode.usesArea, !editor.isIdle { return }
        guard let action = CaptureToolbarLogic.action(mode: model.mode, selection: editor.selection, target: target,
                                                      screenFrames: frames, hovered: hovered) else { return }
        if memory.rememberSelection, areaChanged || model.mode.usesArea, let selection = editor.selection {
            memory.area = selection.rect
        }
        memory.mode = model.mode
        finish(.confirmed(action, timer: memory.timer.seconds))
    }

    private func cancel() {
        finish(.cancelled)
    }

    // MARK: Focus

    /// Gives keyboard focus back to the app that was frontmost before the toolbar (once).
    func restoreFocus() {
        activation.restore()
    }

    /// `restoreFocus()`, then waits until that app has redrawn as active, so a live capture of the
    /// screen shows it the way the user saw it.
    func restoreFocusBeforeLiveCapture() async {
        await activation.restore(awaitingRedrawOf: previousApp ?? 0)
    }

    /// `restoreFocus()`, waiting until `window`'s app has redrawn as active when focus goes back to it,
    /// so a live capture of the window doesn't show it inactive.
    func restoreFocus(beforeCapturing window: WindowCandidate) async {
        await activation.restore(awaitingRedrawOf: window.ownerPID)
    }

    // MARK: Modes

    private func select(_ mode: CaptureToolbarMode) {
        guard mode != model.mode, continuation != nil else { return }
        model.mode = mode
        memory.mode = mode
        enterMode()
        render()
        // The record modes add the input toggles: place the toolbar for its new width.
        schedulePlacement()
        announceForAccessibility(spokenStatus())
    }

    /// Sets up the current mode: the window list for window mode, and the camera preview. The toolbar
    /// stays where it is.
    private func enterMode() {
        windowClickPending = false
        screenClickPending = false
        hovered = nil
        if model.mode == .captureWindow {
            windows = WindowList.snapshot()
            updateHover(at: editor.pointer)
        } else {
            windows = []
        }
        updateCameraPreview()
        refreshState()
    }

    /// Makes `index` the screen the toolbar is on (and the one the screen modes act on).
    private func setTarget(_ index: Int) {
        guard frames.indices.contains(index), index != target else { return }
        moveToolbar(to: index)
        updateCameraPreview()
        refreshState()
        render()
        if model.mode.usesScreen {
            announceForAccessibility(screens[index].localizedName)
        }
    }

    private func moveToolbar(to index: Int) {
        guard frames.indices.contains(index), index != target else { return }
        target = index
        placeToolbar()
        overlays[index].window.makeKey()
        overlays[index].window.makeFirstResponder(overlays[index].view)
    }

    private func placeToolbar() {
        guard let toolbar, overlays.indices.contains(target) else { return }
        let view = overlays[target].view
        if toolbar.superview !== view {
            toolbar.removeFromSuperview()
            view.addSubview(toolbar)
        }
        let size = toolbar.fittingSize
        // A mode switch changed the toolbar's width: keep Close and the modes where they were.
        if let previous = toolbarFrame, toolbarScreen == target, dragStartOffset == nil, previous.width != size.width {
            toolbarOffset = CaptureToolbarLayout.offset(keepingLeadingEdgeOf: previous, size: size,
                                                        screenFrame: frames[target],
                                                        visibleFrame: screens[target].visibleFrame)
        }
        let frame = CaptureToolbarLayout.toolbarFrame(size: size, screenFrame: frames[target],
                                                      visibleFrame: screens[target].visibleFrame, offset: toolbarOffset)
        toolbarFrame = frame
        toolbarScreen = target
        let local = view.local(frame)
        if toolbar.frame != local { toolbar.frame = local }
        let glass = CaptureToolbarLayout.glassFrame(toolbarFrame: frame)
        guard glass != toolbarGlassFrame else { return }
        toolbarGlassFrame = glass
        // The size changes after a mode switch, a moment after the bubble was placed.
        if cameraShown { updateCameraPreview() }
    }

    /// Re-centres the toolbar after the current layout pass (its new size isn't known while SwiftUI is
    /// mid-update).
    private func schedulePlacement() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.placeToolbar() }
        }
    }

    /// Moves the toolbar with a drag of its background, kept on its screen, and remembers where.
    private func dragToolbar(_ drag: CaptureToolbarDrag) {
        guard continuation != nil else { return }
        switch drag {
        case let .changed(translation):
            let start = dragStartOffset ?? appliedOffset()
            dragStartOffset = start
            toolbarOffset = CGSize(width: start.width + translation.width, height: start.height + translation.height)
            placeToolbar()
        case .ended:
            dragStartOffset = nil
            toolbarOffset = appliedOffset()
            memory.offset = toolbarOffset
        }
    }

    /// The offset the toolbar actually sits at, after keeping it on its screen.
    private func appliedOffset() -> CGSize {
        guard let toolbar, let toolbarFrame, frames.indices.contains(target) else { return toolbarOffset }
        return CaptureToolbarLayout.offset(of: toolbarFrame, size: toolbar.fittingSize, screenFrame: frames[target],
                                           visibleFrame: screens[target].visibleFrame)
    }

    private func toolbarContains(_ point: CGPoint) -> Bool {
        guard let toolbar, let view = toolbar.superview as? OverlayView else { return false }
        return toolbar.frame.contains(view.local(point))
    }

    // MARK: Inputs

    /// The microphone, system audio or camera toggle was clicked.
    private func toggle(_ input: CaptureToolbarInput) {
        guard continuation != nil else { return }
        let isOn = !model.isOn(input)
        // A toggle without a device can only be turned off (the button is disabled otherwise).
        guard !isOn || model.isAvailable(input) else { return }
        switch input {
        case .microphone:
            model.microphoneOn = isOn
            Prefs.recordMicrophone = isOn
        case .systemAudio:
            model.systemAudioOn = isOn
            Prefs.recordSystemAudio = isOn
        case .camera:
            setCamera(isOn)
        }
    }

    /// The model changes before the setting, so `settingsDidChange()` has nothing left to do.
    private func setCamera(_ isOn: Bool) {
        if isOn {
            model.cameraOn = true
            Prefs.recordCamera = true
            updateCameraPreview()
        } else {
            hideCameraPreview(force: true)
            model.cameraOn = false
            Prefs.recordCamera = false
        }
    }

    /// Shows the camera preview inside what would be recorded and clear of the toolbar, or hides it
    /// outside the record modes.
    private func updateCameraPreview() {
        guard model.cameraOn, !runningModal,
              let area = CaptureToolbarLogic.recordingArea(mode: model.mode, selection: editor.selection,
                                                           target: target, screenFrames: frames) else {
            hideCameraPreview(force: false)
            return
        }
        AppRouter.shared.showCameraPreview(area, toolbarGlassFrame)
        cameraShown = true
    }

    private func hideCameraPreview(force: Bool) {
        guard cameraShown || force else { return }
        cameraShown = false
        AppRouter.shared.showCameraPreview(nil, nil)
    }

    /// A preference changed, possibly outside the toolbar (the bubble hid itself from its own menu).
    private func settingsDidChange() {
        guard continuation != nil else { return }
        let microphoneOn = Prefs.recordMicrophone
        if microphoneOn != model.microphoneOn { model.microphoneOn = microphoneOn }
        let systemAudioOn = Prefs.recordSystemAudio
        if systemAudioOn != model.systemAudioOn { model.systemAudioOn = systemAudioOn }
        let cameraOn = Prefs.recordCamera
        guard cameraOn != model.cameraOn else { return }
        model.cameraOn = cameraOn
        if cameraOn {
            updateCameraPreview()
        } else {
            // The bubble has already gone.
            cameraShown = false
        }
    }

    // MARK: Devices

    private func refreshDevices() {
        guard continuation != nil else { return }
        microphones = CaptureDevices.microphones()
        cameras = CaptureDevices.cameras()
        let hasMicrophone = !microphones.isEmpty
        if hasMicrophone != model.hasMicrophone { model.hasMicrophone = hasMicrophone }
        let hasCamera = !cameras.isEmpty
        if hasCamera != model.hasCamera { model.hasCamera = hasCamera }
    }

    /// A microphone or camera was connected or disconnected: update the open menu, if any, and bring
    /// up or take down the bubble when the first camera arrives or the last one goes.
    private func devicesDidChange() {
        guard continuation != nil else { return }
        let hadCamera = model.hasCamera
        refreshDevices()
        if let openMenu { fill(openMenu.menu, as: openMenu.kind) }
        if model.cameraOn, model.hasCamera != hadCamera {
            hideCameraPreview(force: true)
            updateCameraPreview()
        }
    }

    // MARK: Menus

    /// Opens `kind` once its button's action has finished.
    private func scheduleMenu(_ kind: CaptureToolbarMenuKind) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.showMenu(kind) }
        }
    }

    /// Shows a toolbar menu above its button. It's built as it opens, so the device lists and the
    /// frame rates for the screen being recorded are current.
    private func showMenu(_ kind: CaptureToolbarMenuKind) {
        guard continuation != nil, openMenu == nil, let toolbar, let button = model.menuButtonFrames[kind] else { return }
        refreshDevices()
        let menu = NSMenu(title: kind.title)
        fill(menu, as: kind)
        let roomAbove = toolbarFrame.map { frames[target].maxY - $0.maxY } ?? .greatestFiniteMagnitude
        let origin = CaptureToolbarLayout.menuOrigin(button: button, menuHeight: menu.size.height,
                                                            viewHeight: toolbar.bounds.height, flipped: toolbar.isFlipped,
                                                            roomAbove: roomAbove)
        openMenu = (kind, menu)
        menu.popUp(positioning: nil, at: origin, in: toolbar)
        openMenu = nil
    }

    private func fill(_ menu: NSMenu, as kind: CaptureToolbarMenuKind) {
        CaptureToolbarOptionsMenu.fill(menu, with: currentOptions().entries(for: kind)) { [weak self] option in
            self?.choose(option)
        }
    }

    private func currentOptions() -> CaptureToolbarOptions {
        CaptureToolbarOptions.current(isRecording: model.mode.isRecording, timer: memory.timer,
                                      rememberSelection: memory.rememberSelection, screenMaximumFPS: screenMaximumFPS(),
                                      microphones: microphones, cameras: cameras)
    }

    /// The refresh rate of the screen a recording would cover, which limits its frame rate.
    private func screenMaximumFPS() -> Int {
        let index = CaptureToolbarLogic.frameRateScreen(mode: model.mode, selection: editor.selection, target: target,
                                                        screenFrames: frames)
        return screens.indices.contains(index) ? screens[index].maximumFramesPerSecond : 60
    }

    private func choose(_ option: CaptureToolbarOption) {
        guard continuation != nil else { return }
        switch option {
        case .saveToFolder:
            Prefs.afterCaptureSave = true
            Prefs.afterCaptureCopyToClipboard = false
        case .saveToClipboard:
            Prefs.afterCaptureCopyToClipboard = true
            Prefs.afterCaptureSave = false
        case .chooseFolder:
            // After the menu has closed.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.chooseFolder() }
            }
        case let .timer(choice):
            memory.timer = choice
        case let .microphone(deviceID):
            if let deviceID { Prefs.recordMicrophoneDevice = deviceID }
            model.microphoneOn = deviceID != nil
            Prefs.recordMicrophone = deviceID != nil
        case let .camera(deviceID):
            if let deviceID { Prefs.recordCameraDevice = deviceID }
            setCamera(deviceID != nil)
        case let .cameraSize(size):
            Prefs.recordCameraSize = size
        case let .cameraPosition(corner):
            AppRouter.shared.moveCameraBubble(corner)
        case let .frameRate(fps):
            Prefs.recordFPS = fps
        case .customFrameRate:
            // After the menu has closed.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.chooseCustomFrameRate() }
            }
        case let .recordResolution(resolution):
            Prefs.recordResolution = resolution
        case let .screenshotsAt1x(isOn):
            Prefs.downscaleRetina = isOn
        case let .showThumbnail(isOn):
            Prefs.afterCaptureShowQuickAccess = isOn
        case let .rememberSelection(isOn):
            memory.rememberSelection = isOn
        case let .showPointer(isOn):
            if model.mode.isRecording { Prefs.recordShowCursor = isOn } else { Prefs.showCursorInScreenshots = isOn }
        case let .showClicks(isOn):
            Prefs.recordShowClicks = isOn
        }
    }

    /// Other Location: a folder panel. Captures then save there.
    private func chooseFolder() {
        runModal {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.prompt = "Choose"
            panel.directoryURL = SaveLocation.currentFolder()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try SaveLocation.setCustomFolder(url)
                Prefs.afterCaptureSave = true
                Prefs.afterCaptureCopyToClipboard = false
            } catch {
                Toast.showError(error)
            }
        }
    }

    /// Frame Rate › Custom: asks for a rate the screen can show. Text that isn't a number beeps and
    /// asks again.
    private func chooseCustomFrameRate() {
        let range = CaptureToolbarFrameRates.customRange(screenMaximum: screenMaximumFPS())
        runModal {
            var text = String(min(max(Prefs.recordFPS, range.lowerBound), range.upperBound))
            while true {
                let field = NSTextField(string: text)
                field.frame = NSRect(x: 0, y: 0, width: 160, height: 24)
                field.placeholderString = "fps"
                field.setAccessibilityLabel("Frames per second")
                let alert = NSAlert()
                alert.messageText = "Custom Frame Rate"
                alert.informativeText = "\(range.lowerBound) to \(CaptureToolbarFrameRates.title(range.upperBound))"
                alert.accessoryView = field
                alert.addButton(withTitle: "Set")
                alert.addButton(withTitle: "Cancel")
                alert.window.initialFirstResponder = field
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                if let fps = CaptureToolbarFrameRates.parseCustom(field.stringValue, range: range) {
                    Prefs.recordFPS = fps
                    return
                }
                NSSound.beep()
                announceForAccessibility("Enter a number from \(range.lowerBound) to \(range.upperBound)")
                text = field.stringValue
            }
        }
    }

    /// Runs a panel or an alert with the overlay out of its way, then brings the overlay back.
    private func runModal(_ body: () -> Void) {
        guard continuation != nil, !runningModal else { return }
        runningModal = true
        hideCameraPreview(force: false)
        for overlay in overlays { overlay.window.orderOut(nil) }
        NSApp.activate()
        body()

        runningModal = false
        guard continuation != nil else { return }
        for (i, overlay) in overlays.enumerated() where i != target {
            overlay.window.orderFrontRegardless()
        }
        if overlays.indices.contains(target) {
            overlays[target].window.makeKeyAndOrderFront(nil)
            overlays[target].window.makeFirstResponder(overlays[target].view)
        }
        updateCameraPreview()
    }

    // MARK: State

    private func currentAction() -> CaptureToolbarAction? {
        CaptureToolbarLogic.action(mode: model.mode, selection: editor.selection, target: target,
                                   screenFrames: frames, hovered: hovered)
    }

    /// The primary button's state and what VoiceOver says about the overlay.
    private func refreshState() {
        let canConfirm = currentAction() != nil
        if model.canConfirm != canConfirm { model.canConfirm = canConfirm }
        let label = model.mode.title
        let value = spokenValue()
        let help = spokenHelp()
        for overlay in overlays {
            overlay.view.setAccessibilityLabel(label)
            overlay.view.setAccessibilityValue(value)
            overlay.view.setAccessibilityHelp(help)
        }
    }

    private func spokenValue() -> String? {
        switch model.mode {
        case .captureArea, .recordArea:
            return editor.selection.map { SelectionMath.spokenSize($0.rect.size) }
        case .captureWindow:
            return hovered.map(WindowListFilter.spokenDescription(for:))
        case .captureScreen, .recordScreen:
            return screens.indices.contains(target) ? screens[target].localizedName : nil
        }
    }

    private func spokenHelp() -> String {
        Self.spokenHelp(mode: model.mode, screenCount: frames.count)
    }

    /// The keys for `mode`, for VoiceOver only (the overlay shows no hints on screen). The arrow
    /// keys choose a screen only when there's more than one.
    static func spokenHelp(mode: CaptureToolbarMode, screenCount: Int) -> String {
        let confirm = mode.isRecording ? "Return records" : "Return captures"
        switch mode {
        case .captureArea, .recordArea:
            return "Drag to select an area. Arrow keys move it, Option-arrow keys resize it. \(confirm), Escape cancels."
        case .captureWindow:
            return "Click a window, or use the arrow keys to choose one. Return captures it, Escape cancels."
        case .captureScreen, .recordScreen:
            let verb = mode.isRecording ? "record" : "capture"
            let choose = screenCount > 1 ? "Click a screen to \(verb) it, or use the arrow keys to choose one. "
                : "Click the screen to \(verb) it. "
            return "\(choose)\(confirm), Escape cancels."
        }
    }

    private func spokenStatus() -> String {
        guard let value = spokenValue() else { return model.mode.title }
        return "\(model.mode.title), \(value)"
    }

    // MARK: Rendering

    private func render() {
        let mode = model.mode
        let shown = mode.usesArea ? editor.displayed() : nil
        let badgeScreen = hovered.flatMap { CaptureToolbarLogic.screenIndex(mostlyShowing: $0.frame, in: frames) }
        for (i, overlay) in overlays.enumerated() {
            let view = overlay.view
            var state = CaptureToolbarOverlayState()
            if let shown {
                if shown.screenIndex == i {
                    state.selection = view.local(shown.rect)
                    state.handles = !shown.isDrawing
                    state.sizeBadge = shown.isDrawing || editor.isResizing
                } else {
                    state.dimAll = true
                }
            } else if mode.usesScreen {
                state.outline = i == target
                state.dimAll = i != target
            } else if mode == .captureWindow, let w = hovered, w.frame.intersects(frames[i]) {
                state.highlight = view.local(w.frame)
                if i == badgeScreen {
                    state.windowBadge = WindowListFilter.badgeText(for: w)
                    state.windowBadgePID = w.ownerPID
                }
            }
            view.apply(state)
        }
    }

    /// The area was drawn, moved, resized or nudged. An area drawn on another screen takes the toolbar
    /// with it.
    private func areaDidChange(announce: Bool) {
        areaChanged = true
        if let selection = editor.selection { moveToolbar(to: selection.screenIndex) }
        updateCameraPreview()
        refreshState()
        render()
        if announce, let selection = editor.selection {
            announceForAccessibility("Selected \(SelectionMath.spokenSize(selection.rect.size))")
        }
    }

    // MARK: Window mode

    private func updateHover(at point: CGPoint) {
        guard model.mode == .captureWindow else { return }
        // Over the toolbar the highlight stays where it was, so the primary button can capture it.
        if toolbarContains(point) { return }
        let window = WindowListFilter.window(at: point, in: windows)
        guard window?.windowID != hovered?.windowID else { return }
        hovered = window
        refreshState()
    }

    /// Arrow keys in window mode: the next (or previous) visible window, front to back.
    private func selectNextWindow(backward: Bool) {
        let stops = WindowListFilter.tabStops(in: windows, screens: frames)
        let current = hovered.flatMap { h in stops.firstIndex { $0.window.windowID == h.windowID } }
        guard let next = WindowListFilter.nextTabIndex(from: current, count: stops.count, backward: backward) else {
            NSSound.beep()
            return
        }
        let stop = stops[next]
        PointerWarp.move(to: stop.point)
        editor.pointer = stop.point
        hovered = stop.window
        refreshState()
        render()
        announceForAccessibility(WindowListFilter.spokenDescription(for: stop.window))
    }

    // MARK: OverlayEventHandler

    func overlayMouseDown(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        editor.pointer = point
        pressOnToolbar = toolbarContains(point)
        guard !pressOnToolbar else { return }
        switch model.mode {
        case .captureArea, .recordArea:
            editor.modifiers = event.modifierFlags
            editor.mouseDown(at: point, screenIndex: view.screenIndex)
            overlayCursor(view, at: point).set()
        case .captureWindow:
            windowClickPending = true
            updateHover(at: point)
            render()
        case .captureScreen, .recordScreen:
            setTarget(view.screenIndex)
            screenClickPending = true
        }
    }

    func overlayMouseDragged(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        guard !pressOnToolbar else { return }
        switch model.mode {
        case .captureArea, .recordArea:
            editor.modifiers = event.modifierFlags
            editor.drag(to: point)
            render()
        case .captureWindow:
            editor.pointer = point
            updateHover(at: point)
            render()
        case .captureScreen, .recordScreen:
            editor.pointer = point
        }
    }

    func overlayMouseUp(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        if pressOnToolbar {
            pressOnToolbar = false
            return
        }
        switch model.mode {
        case .captureArea, .recordArea:
            editor.modifiers = event.modifierFlags
            switch editor.mouseUp(at: point) {
            case .drew:
                areaDidChange(announce: true)
            case .adjusted:
                areaDidChange(announce: false)
            case .click, .nothing:
                // A click without a drag never starts anything.
                render()
            }
            overlayCursor(view, at: point).set()
        case .captureWindow:
            editor.pointer = point
            guard windowClickPending else { return }
            windowClickPending = false
            updateHover(at: point)
            // Clicking a window is this mode's explicit action.
            if hovered != nil, !toolbarContains(point) { confirm() }
        case .captureScreen, .recordScreen:
            editor.pointer = point
            guard screenClickPending else { return }
            screenClickPending = false
            // Clicking a screen captures or records it, as with the Mac's own screenshot toolbar.
            if frames.indices.contains(target), NSMouseInRect(point, frames[target], false), !toolbarContains(point) {
                confirm()
            }
        }
    }

    func overlayMouseMoved(_ view: OverlayView, at point: CGPoint, event: NSEvent) {
        editor.pointer = point
        if model.mode == .captureWindow {
            updateHover(at: point)
            render()
        }
        overlayCursor(view, at: point).set()
    }

    func overlayCancel(_ view: OverlayView) {
        cancel()
    }

    func overlayKeyDown(_ view: OverlayView, event: NSEvent) {
        let code = event.keyCode
        let flags = event.modifierFlags
        if code == KeyCode.escape {
            cancel()
            return
        }
        if KeyCode.isConfirm(code) {
            confirm()
            return
        }
        if code == KeyCode.tab {
            // Into the toolbar, when Full Keyboard Access makes its controls focusable.
            if flags.contains(.shift) { view.window?.selectPreviousKeyView(nil) } else { view.window?.selectNextKeyView(nil) }
            return
        }
        if code == KeyCode.space {
            if model.mode.usesArea, !event.isARepeat { editor.beginDrawMove() }
            return
        }
        guard let direction = KeyCode.arrowDirection(code) else { return }
        let backward = direction.x < 0 || direction.y > 0
        switch model.mode {
        case .captureArea, .recordArea:
            editor.modifiers = flags
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            if editor.nudge(direction, step: step, resize: flags.contains(.option)) {
                areaDidChange(announce: false)
            } else {
                render()
            }
        case .captureWindow:
            selectNextWindow(backward: backward)
        case .captureScreen, .recordScreen:
            guard frames.count > 1 else { return }
            setTarget(CaptureToolbarLogic.nextScreen(after: target, count: frames.count, backward: backward))
        }
    }

    func overlayKeyUp(_ view: OverlayView, event: NSEvent) {
        if event.keyCode == KeyCode.space { editor.endDrawMove() }
    }

    func overlayFlagsChanged(_ view: OverlayView, event: NSEvent) {
        editor.modifiers = event.modifierFlags
        if model.mode.usesArea, editor.isDrawing { render() }
    }

    func overlayCursor(_ view: OverlayView, at point: CGPoint) -> NSCursor {
        if toolbarContains(point) { return .arrow }
        switch model.mode {
        case .captureArea, .recordArea:
            return editor.cursor(at: point, screenIndex: view.screenIndex)
        case .captureWindow, .captureScreen, .recordScreen:
            return CameraCursor.shared
        }
    }
}
