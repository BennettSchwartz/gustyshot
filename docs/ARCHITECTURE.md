# Architecture

GustyShot is a SwiftPM package with one module per feature. It has no Xcode project and no
third-party dependencies.

```
GustyShot (executable)  menu bar item, capture flows; the only target that imports feature modules
 ├─ GustyCapture        ScreenCaptureKit capture, frozen-screen area/window picker, live region picker, capture toolbar, countdown
 ├─ GustyAnnotate       annotation editor, document model, renderer
 ├─ GustyQuickAccess    floating post-capture thumbnails
 ├─ GustyPin            always-on-top pinned images
 ├─ GustyHistory        history browser window
 ├─ GustyRecord         screen recording (MP4: H.264, or HEVC above 60 fps or for frames larger than 4096×2304) with the camera bubble, GIF export
 ├─ GustyScroll         scrolling capture + stitching
 ├─ GustyText           on-device OCR + QR/barcode decoding (Vision)
 ├─ GustySettings       Settings window, global hotkeys, onboarding, launch at login
 └─ GustyCore           shared models & services; every module depends on it
```

## Rules

- **Dependencies.** Feature modules depend only on `GustyCore`. When one feature needs another, it
  calls a closure on `AppRouter.shared`. `AppDelegate.wireRouter()` in the app target assigns every
  closure at launch. The defaults do nothing (GIF export throws), so tests can exercise each module
  alone.
- **Coordinates.** Public APIs exchange screen rectangles in AppKit global coordinates (origin at
  the bottom-left of the primary display). `ScreenGeometry` converts them to and from Quartz
  coordinates, and to a screen's local points or pixels.
- **Pixels and points.** `Capture.image` is in pixels and `Capture.scale` is pixels per point.
  `Capture.pointSize` is the on-screen size.
- **Concurrency.** UI types are `@MainActor`. Encoding, resampling, stitching, OCR and GIF export
  run off the main actor.
- **Capture exclusion.** Transient windows (HUDs, thumbnails, toasts, recording controls) are
  `FloatingPanel`s or call `CaptureExclusion.exclude(_:)`, so they never appear in captures or
  recordings. Pins and the camera bubble (`CameraOverlay`) stay capturable on purpose. The bubble
  belongs in the video, so `RecordingSession.makeFilter` never excludes it. A menu from the bubble
  would end up in the video too, so the bubble opens none during a recording.
- **Private preference keys.** A module prefixes its own keys with its name. The current ones:

  | Key | Module | Holds |
  |---|---|---|
  | `capture.toolbarTimer` | GustyCapture | The capture toolbar's timer (0, 5 or 10 seconds) |
  | `capture.toolbarArea` | GustyCapture | The last area the toolbar used |
  | `capture.toolbarMode` | GustyCapture | The mode the toolbar opens in (the last one used) |
  | `capture.toolbarRememberSelection` | GustyCapture | Options › Remember Last Selection |
  | `capture.toolbarOffset` | GustyCapture | How far the toolbar was dragged from its usual spot |
  | `record.cameraOrigin` | GustyRecord | Where the user last put the camera bubble |
  | `annotate.tool` | GustyAnnotate | The editor's last tool |
  | `annotate.style.<tool>` | GustyAnnotate | Each tool's last style |
  | `annotate.redactionKind` | GustyAnnotate | The redaction tool's last mode (pixelate or blur) |
  | `annotate.backdrop` | GustyAnnotate | The last backdrop settings |
  | `settings.lastTab` | GustySettings | The Settings tab shown last (a tab that no longer exists opens General) |
  | `settings.onboardingStep` | GustySettings | How far the welcome screen got |
  | `settings.screenRecordingRequested` | GustySettings | Whether macOS has shown its Screen Recording prompt |
- **No resources.** Every image is an SF Symbol or something the code draws. `scripts/build-app.sh`
  builds the app icon separately.

## GustyCore

| Area | Types |
|---|---|
| Models | `Capture`, `CaptureKind`, `RecordingResult`, `GustyError` |
| Preferences | `Prefs` (typed accessors; `Prefs.Key` for `@AppStorage`), `QuickAccessSide`, `CameraBubbleSize`, `CameraBubbleCorner`, `RecordingResolution` (a recording's size cap), `KeyCombo`, `HotkeyAction` (each action's title and symbol, plus its `defaultCombo`) |
| Files & images | `ImageFormat`, `ImageEncoder`, `ImageOps`, `FileNamer` (name templates), `SaveLocation` (default folder, security-scoped custom folder) |
| Export | `CaptureExporter` (save, overwrite, temporary files, clipboard, recordings), `ClipboardImage` (encode off the main actor, write on it) |
| History | `HistoryStore` (`@MainActor`, `ObservableObject`), `HistoryItem` |
| Screens | `ScreenGeometry`, `NSScreen.displayID`, `NSScreen.underMouse`, `CaptureExclusion` |
| Navigation | `AppRouter` (including `showCameraPreview(_:_:)` and `moveCameraBubble(_:)` for the camera bubble), `Notification.Name.gustyEditorDidClose`, `EditorCloseInfo`, `.gustyHotkeysDidChange` |
| Floating UI | `FloatingPanel` (non-activating, all Spaces, excluded from capture), `Toast` |
| Support | `Sounds`, `Motion` (Reduce Motion), `announceForAccessibility(_:)`, `Log`, `AppInfo` |

## Module APIs

These are the public entry points the app target uses. The sources are the reference for exact
signatures.

### GustyCapture
```swift
@MainActor public enum ScreenCapture {
    public static func hasPermission() -> Bool
    @discardableResult public static func requestPermission() -> Bool
    public static func openPrivacySettings()
    public static func captureScreen(_ screen: NSScreen, kind: CaptureKind = .fullscreen) async throws -> Capture
    public static func captureRect(_ rect: CGRect, kind: CaptureKind = .previousArea) async throws -> Capture
    public static func captureWindow(_ windowID: CGWindowID) async throws -> Capture
    public static func captureImage(of rect: CGRect, on screen: NSScreen) async throws -> CGImage  // raw frame
}
@MainActor public enum CaptureSelection {
    public enum Mode { case area, window, areaOrWindow }
    /// Frozen-screen picker; nil when cancelled. Area captures update Prefs.lastCaptureRect.
    public static func capture(mode: Mode) async -> Capture?
    /// Live, adjustable region picker with a confirm button (e.g. "Start Scrolling Capture").
    /// A click without a drag never selects anything. Nil when cancelled.
    public static func selectRegion(confirmTitle: String, confirmSymbol: String) async -> (rect: CGRect, screen: NSScreen)?
    /// The capture toolbar over the live screen (Capture & Record Options opens it). Nil when cancelled or
    /// when the capture failed; it reports failures the way `capture(mode:)` does.
    public static func runCaptureToolbar() async -> CaptureToolbarOutcome?
}
public enum CaptureToolbarOutcome {
    case capture(Capture)                         // a finished screenshot
    case record(rect: CGRect, screen: NSScreen)   // hand to ScreenRecorder.start
}
@MainActor public enum Countdown {
    public static func run(seconds: Int, on screen: NSScreen) async -> Bool   // false if cancelled
}
```
The capture toolbar holds every recording-only option. `RecordingSession` also reads
`Prefs.hideDesktopIcons`, which Settings › Capture sets for screenshots and recordings alike. The
toolbar's controls and menus write `Prefs` directly, and the recorder reads them when a recording
starts. In the record modes each input toggle (`CaptureToolbarInput`) flips the `Prefs` setting
behind it, such as `Prefs.recordMicrophone`. The toolbar follows
`UserDefaults.didChangeNotification` to stay in step, such as when the bubble hides itself. The
Options menu's Save to section sets `Prefs.afterCaptureSave` and
`Prefs.afterCaptureCopyToClipboard` the way macOS does: the folder saves only, and Clipboard copies
only. Other Location… hides the overlay and picks a folder with `NSOpenPanel`.
`SaveLocation.setCustomFolder` then stores it. The Microphone and Camera menus (`CaptureToolbarMenuKind`) list
devices with `AVCaptureDevice.DiscoverySession`, which needs no permission and opens no device.
Picking None turns `Prefs.recordMicrophone` or `Prefs.recordCamera` off, and picking a device
stores it and turns the setting on. Options › Frame Rate offers the rates that the recorded
screen's `NSScreen.maximumFramesPerSecond` allows, and always every rate up to 60 fps. Its
Custom… item asks for any rate from 1 up to the screen's rate (at least 60) and stores it in
`Prefs.recordFPS`, which accepts any rate in `Prefs.recordFPSRange`. Options › Resolution writes
`Prefs.downscaleRetina` in the screenshot modes and `Prefs.recordResolution` in the record modes.
Other Location… and Custom… both run through the session's `runModal`, which hides the overlay
first. The toolbar
never opens a device:
the camera bubble shows a placeholder while you choose, and the camera starts only once a
recording takes the bubble over (step 7 of the capture flow).

### GustyAnnotate
```swift
@MainActor public enum AnnotationEditor {
    /// `sourceURL`: the saved file that Save overwrites (nil: Save creates a new file).
    public static func open(_ capture: Capture, sourceURL: URL?)
    public static var hasUnsavedChanges: Bool
}
public enum AnnotationRenderer {           // pure CoreGraphics, thread-safe
    public static func render(_ document: AnnotationDocument) -> CGImage?
    public static func outputPixelSize(of document: AnnotationDocument) -> CGSize
}
// Value-type model: AnnotationDocument, Annotation, AnnotationKind, AnnotationStyle, RGBAColor,
// ColorSwatch, BackdropSettings, BackdropFill, BackdropGradient, BackdropAspect, BackdropLayout.
```
When an editor closes, it posts `.gustyEditorDidClose` with `EditorCloseInfo` keys. Quick Access
uses that to bring a thumbnail back.

### GustyQuickAccess
```swift
@MainActor public final class QuickAccess {
    public static let shared: QuickAccess
    /// savesOnClose: unsaved until the thumbnail goes away; Copy on it skips the save.
    public func show(_ capture: Capture, savedURL: URL?, savesOnClose: Bool = false)
    public func show(recording: RecordingResult, savedURL: URL?, savesOnClose: Bool = false)
    public var hasPendingSaves: Bool
    public func finishSaving(atMost limit: Duration) async   // before quitting
    public func temporaryFilesInUse() -> Set<URL>            // the temporary-file sweep skips these
    public func dismissAll()
    public var hasCards: Bool
    @discardableResult public func focusLatest() -> Bool   // keyboard focus without activating the app
}
```

### GustyPin
```swift
@MainActor public enum Pins {
    public static func pin(_ capture: Capture)   // over capture.sourceRect if on screen, else centred under the pointer
    public static func closeAll()
}
```

### GustyHistory
```swift
@MainActor public enum HistoryWindow { public static func show() }
```

### GustyRecord
```swift
@MainActor public final class ScreenRecorder: ObservableObject {
    public static let shared: ScreenRecorder
    @Published public private(set) var isRecording: Bool
    @Published public private(set) var elapsed: TimeInterval
    @Published public private(set) var isFinishing: Bool   // from Stop until deliverRecording is called
    public var isBusy: Bool                                 // starting or recording
    public var hasPendingWork: Bool                         // isBusy || isFinishing
    public func start(rect: CGRect, screen: NSScreen) async throws
    public func stop()                                      // finishes, then AppRouter.shared.deliverRecording(_:)
    public func cancel()                                    // stops and discards
    public func waitUntilFinished() async
}
@MainActor public final class CameraOverlay {
    public static let shared: CameraOverlay
    public var isShown: Bool
    public func show(keepingInside area: CGRect?, avoiding obstacle: CGRect? = nil)  // nil area: the visible frame under the pointer
    public func move(to corner: CameraBubbleCorner)  // ignored while a recording owns the bubble
    public func hide()                              // hides now and turns the camera off
    public func hidePreview()                       // hides now unless a recording owns the bubble
}
public enum GIFExporter {
    public static let maximumFrameCount: Int
    public static func export(videoURL: URL, fps: Int = 15, maxPixelWidth: Int = 960) async throws -> URL
}
```
`AppDelegate` wires `AppRouter.showCameraPreview` and `AppRouter.moveCameraBubble` to the camera
bubble. An area shows the bubble inside it when `Prefs.recordCamera` is on, and the second
argument, the capture toolbar's glass frame, keeps the bubble clear of the toolbar. The bubble
remembers the user's own spot, and a recording keeps it where the user last saw it. Nil calls
`hidePreview()`, unless `ScreenRecorder.shared.isBusy`. While a recording owns the bubble,
`CameraOverlay` ignores router calls. The bubble's window sits one level above `.screenSaver` and never becomes key, so the
capture overlays keep Esc and Return. It stays out of `CaptureExclusion`. With camera access
denied, the bubble shows a crossed-out camera while you choose. A recording hides it before
building the capture filter and shows a short toast.

A recording runs at `min(Prefs.recordFPS, NSScreen.maximumFramesPerSecond)` of the recorded
screen. A screen that reports no rate counts as 60 Hz. `Prefs.recordResolution` caps the video's
shorter side (`RecordingLayout.cappedScale`) and never upscales. `RecordingLayout.format` then
picks the codec for the capped size:
H.264 at 60 fps or less when the frame fits 4096×2304, and HEVC otherwise. HEVC goes up to 8192
pixels per side and about 1.07 billion pixels per second, and the recorder scales the frame down to
fit. Without an HEVC encoder, H.264 records at up to 60 fps, scaled to its limits. The microphone is
`Prefs.recordMicrophoneDevice` while it's connected, otherwise the system default. The camera
follows the same rule with `Prefs.recordCameraDevice`.

### GustyScroll
```swift
@MainActor public enum ScrollingCapture {
    /// The user scrolls inside `rect`; frames come from `frameProvider` and are stitched live.
    /// Returns a `.scrolling` capture, or nil if cancelled or nothing was captured.
    public static func run(rect: CGRect, screen: NSScreen,
                           frameProvider: @escaping @MainActor (CGRect, NSScreen) async throws -> CGImage) async -> Capture?
}
public enum ScrollStitcher { public static func stitch(_ frames: [CGImage]) -> CGImage? }
public final class ScrollStitchSession { /* incremental: addFrame(_:) -> Outcome, result(), preview(...) */ }
```

### GustyText
```swift
public enum TextRecognizer {
    public struct Result: Sendable, Equatable { public var text: String; public var barcodes: [String]; public var isEmpty: Bool }
    public static func recognize(in image: CGImage) async throws -> Result   // always off the main actor
}
```

### GustySettings
```swift
@MainActor public final class HotkeyCenter: ObservableObject {
    public static let shared: HotkeyCenter
    public var handler: (HotkeyAction) -> Void
    @Published public private(set) var failedActions: Set<HotkeyAction>   // combos another app owns
    public private(set) var isSuspended: Bool
    public func start()                       // registers from Prefs; re-registers on .gustyHotkeysDidChange
    public func setSuspended(_ suspended: Bool)
    public static let stopRecordingCombo: KeyCombo          // ⌃⌘⎋
    public func setStopRecordingShortcut(_ handler: (() -> Void)?)   // set while recording, nil after
}
public enum SettingsTab: String, CaseIterable, Identifiable { case general, capture, shortcuts, privacy, about }
@MainActor public enum SettingsWindow { public static func show(tab: SettingsTab? = nil) }
@MainActor public enum OnboardingWindow { public static func show(); public static func resetSetup() }
@MainActor public enum LaunchAtLogin {
    public static var isEnabled: Bool { get set }   // SMAppService.mainApp
    public static func openLoginItemsSettings()
}
```
The Settings window reopens on the tab shown last. A saved tab that no longer exists, such as
"recording", opens General.

## The app target

| File | Role |
|---|---|
| `main.swift` | Registers preference defaults, handles `--self-test`, starts `NSApplication` as an accessory (menu bar) app |
| `AppDelegate.swift` | Main menu for standard key equivalents, `AppRouter` wiring, hotkeys, status item, onboarding on first launch (`--show-welcome`, `--reset-setup`), quitting safely while work is in flight |
| `CaptureCoordinator.swift` | Runs every `HotkeyAction` and delivers captures and recordings |
| `StatusItemController.swift` | The menu bar extra and its `NSMenu` (recording state, shortcut key equivalents) |
| `Housekeeping.swift` | History retention and temporary-file cleanup |
| `TextRecognitionWarmUp.swift` | Runs one tiny recognition in the background shortly after launch, so the first Capture Text doesn't wait for Vision to load its models |
| `SelfTest.swift` | `GustyShot --self-test`: headless checks with no windows and no permission prompts |

## Capture flow

1. A hotkey or menu item calls `CaptureCoordinator.perform(_:)`.
2. Without Screen Recording permission (`ScreenCapture.hasPermission()`), the onboarding window
   opens instead.
3. The coordinator produces a `Capture`. Area and Window use `CaptureSelection.capture(mode:)`.
   Full screen and the self-timer capture the screen under the pointer. Previous Area reuses
   `Prefs.lastCaptureRect`. Scrolling uses `selectRegion` followed by `ScrollingCapture.run`. Then
   it applies `applyingOutputPreferences()`.
4. Delivery: sound, then save (if enabled), then clipboard (if enabled), then
   `HistoryStore.record`, then Quick Access or the editor (per preferences). Resampling and encoding
   run off the main actor. Overlapping deliveries publish their results in capture order. With the
   thumbnail on and the editor off (`Prefs.savesWhenThumbnailCloses`), the save waits, as it does
   in macOS. The card saves when it goes away for any reason except Copy, which puts the capture on
   the clipboard and closes the card unsaved. The card then calls `HistoryStore.setSavedURL`.
   Marking up saves first, so the editor's Save overwrites that file. Quitting saves what the cards
   still hold and waits (up to a minute) for saves in progress. A card saves a recording by
   copying it (`CaptureExporter.copyRecordingToSaveFolder`), so a drop or a paste that has the
   temporary original keeps working. The temporary-file sweep skips
   `QuickAccess.temporaryFilesInUse()`: unsaved recordings whose cards show or that the clipboard
   still holds. A save that fails after its card went away brings the card back.
5. Capture Text takes an area, runs `TextRecognizer`, puts the text and any barcode payloads on the
   clipboard, and shows a toast.
6. Capture & Record Options (`HotkeyAction.recordScreen`) opens the capture toolbar
   (`CaptureSelection.runCaptureToolbar()`). Its five modes follow the macOS order: Capture Full
   Screen, Capture Window, Capture Area, Record Full Screen and Record Area. A `.capture` outcome
   takes the delivery path in step 4. A `.record` outcome goes to `ScreenRecorder.start`. While a
   recording runs, the same shortcut stops it, and so does ⌃⌘⎋, which `HotkeyCenter` registers
   only for the length of each recording.
7. While you choose what to record, the toolbar calls `AppRouter.showCameraPreview` with the area
   a recording would cover and the toolbar's glass frame. The bubble shows a placeholder while you
   choose, so the camera stays off. The toolbar calls it with nil when it leaves the record modes
   or closes without recording, and the bubble hides at once, so a screenshot taken next never
   contains it. After a `.record` outcome it leaves the bubble up for the recorder.
   `ScreenRecorder.start` takes the bubble over before it builds the capture filter, and the
   camera starts then. If macOS hasn't asked for camera access yet, the recorder asks first, after
   the overlays have gone. It hides the bubble the moment you press Stop or the recording ends on
   its own. Each recording owns the bubble through a token, so a finishing recording never hides a
   bubble that a newly opened toolbar has shown. When `start` throws, it has already hidden the
   bubble the toolbar left up for it, so the coordinator leaves the bubble alone.
8. Stopping calls `AppRouter.deliverRecording`, which moves the file to the save folder and records
   it in history. Quick Access then shows it. With the thumbnail on, the move waits until the card
   goes away, as a screenshot's save does in step 4. Quitting waits (up to a minute) while a recording is
   still finishing or the app is still delivering it.

## Packaging

`scripts/build-app.sh` (run by `make app`) does the following:

- Builds the `GustyShot` product.
- Assembles `build/GustyShot.app` from `Support/Info.plist` (`LSUIElement`, so there's no Dock
  icon).
- Compiles the icon, using `actool` on `Support/AppIcon.icon` when Xcode is present and
  `scripts/make-icon.swift` otherwise.
- Signs with the hardened runtime and `Support/GustyShot.entitlements` (App Sandbox without
  network access). `SANDBOX=0` uses the development-only unsandboxed entitlements instead.

`scripts/verify-privacy.sh` audits the result against an entitlement allowlist and a list of
forbidden APIs. The allowlist admits two device entitlements, the microphone and the camera. The
camera entitlement and `NSCameraUsageDescription` must come together or not at all.

## Tests

Swift Testing suites cover `GustyCore`, `GustyCapture`, `GustyAnnotate`, `GustyScroll`,
`GustyText`, `GustyRecord` and `GustySettings` (`Tests/<Module>Tests`). They run headless and
need no permissions. Run them with `make test`.
