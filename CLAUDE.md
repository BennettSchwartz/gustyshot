# GustyShot: project rules

GustyShot is a native screenshot and screen-recording app for macOS 26 and later. It lives in the
menu bar.

- **Toolchain.** The Swift 6 toolchain in **Swift 5 language mode**, built with SwiftPM only. There's
  no Xcode project, and the Command Line Tools are enough to build.
- **Before you write code.** Read `docs/ARCHITECTURE.md` for the module contracts.
- **Before you write UI.** Read `docs/DESIGN.md` for the Liquid Glass and HIG rules.
- **For contributors.** `CONTRIBUTING.md` has the full guide.

## Non-negotiables

### Privacy and trust (the reason this app exists)

- **No networking of any kind.** No `URLSession`, `Network.framework`, sockets or `WKWebView`. No
  update checks, telemetry or crash reporters. The sandbox has no network entitlement, and it stays
  that way.
- **No Accessibility or Input Monitoring APIs.** No `CGEventTap`, `AXIsProcessTrusted`,
  `AXUIElement` or `NSEvent.addGlobalMonitorForEvents`, and no synthesized events. Global shortcuts
  use Carbon `RegisterEventHotKey`, which needs no permission.
- **No Apple Events, AppleScript or private APIs.** Also no `Process` spawning, dynamic code
  loading or third-party dependencies.
- **Never log user content** (image data, recognized text, file names) with `.public` privacy.
- **Stay inside the App Sandbox** (`Support/GustyShot.entitlements`). Write only to
  `SaveLocation.currentFolder()`, the container, the temporary directory, or locations the user
  picks in a panel. The only device entitlements are the microphone
  (`com.apple.security.device.audio-input` with `NSMicrophoneUsageDescription`) and the camera
  (`com.apple.security.device.camera` with `NSCameraUsageDescription`). Don't add any other
  entitlement or privacy usage description.
- **Check your work.** `make verify-privacy` must pass.

### Copyright

Everything is original work. Don't copy code, names, strings, icons, layouts or artwork from any
commercial screenshot app. Never use the name of another screenshot product in code, UI or docs.
SF Symbols and system sounds are fine. Gradients and presets must be original.

### Design

- Liquid Glass goes only on floating controls and HUDs. Windows use standard AppKit/SwiftUI
  chrome.
- Use SF Symbols and semantic colours.
- Support the full keyboard and VoiceOver.
- Honour Reduce Motion and Reduce Transparency.
- Keep visible copy minimal: labels, short tooltips, state, warnings and errors. Capture overlays
  show no instructional hints. VoiceOver help and announcements carry the key instructions.

See `docs/DESIGN.md` for the details.

## Build and test

- `swift build` builds everything in debug. `swift build --target <Module>` builds one module.
- `make test` runs all tests with Swift Testing (`import Testing`, `@Test`, `#expect`). XCTest isn't
  available.
  - `make test` passes the path to Swift Testing's macro plugin, which the Command Line Tools need.
    Plain `swift test` can fail with "plugin for module 'TestingMacros' not found".
  - To run one suite by hand:
    `swift test -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" --filter <Module>Tests`.
- `make app` builds and signs the sandboxed `build/GustyShot.app`.
- `make verify-privacy` audits the app's entitlements, privacy prompts and linked symbols.
- `build/GustyShot.app/Contents/MacOS/GustyShot --self-test` runs headless checks.
- Every module and test target already exists in `Package.swift`. Change it only to add a module.

## Conventions

- **Coordinates.** All public APIs exchange screen rectangles in **AppKit global coordinates** (see
  `ScreenGeometry`).
- **Pixels and points.** `Capture.image` is in pixels. `Capture.scale` is pixels per point.
- **Concurrency.** UI types are `@MainActor`. Prefer async/await to callbacks, and keep heavy image
  work off the main actor.
- **SwiftUI `@State`.** In the macOS 26 SDK, `@State` is a macro. Its plugin (`SwiftUIMacros`)
  isn't part of the Command Line Tools, so `@State` doesn't compile there. Keep view state in an
  `ObservableObject` held with `@StateObject` or `@ObservedObject`. `@Observable` does compile.
- **Capture exclusion.** Transient overlay windows must not show up in captures. Use
  `FloatingPanel` or `CaptureExclusion.exclude`. Pins (`PinPanel`) and the camera bubble
  (`CameraOverlay`) are the exceptions: they're content the user means to capture, so they stay
  capturable.
- **Module boundaries.** Feature modules import only `GustyCore`. Cross-module calls go through the
  `AppRouter.shared` closures, which the app target wires in `AppDelegate`. Feature modules never
  import each other.
- **Preferences.** Shared preferences go through `Prefs`. A module's private keys are prefixed with
  the module name.
- **Resources.** There are no SwiftPM resources. Use SF Symbols, or draw in code.
