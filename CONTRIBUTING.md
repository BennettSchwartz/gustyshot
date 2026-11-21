# Contributing to GustyShot

Thanks for helping. GustyShot is small on purpose. It's a native menu bar app with no dependencies
and a strict privacy promise. This guide covers how to build it, and the rules that keep that
promise true.

## Building and testing

You need macOS 26 or later and Swift 6.2 or later. The Command Line Tools are enough. You need
Xcode only to compile the Liquid Glass app icon.

```sh
swift build                           # debug build of every module
swift build --target GustyCapture     # just one module
make test                             # the whole test suite
make app                              # build/GustyShot.app (release, sandboxed, signed)
make run                              # build and launch
make verify-privacy                   # build, then audit the app bundle
```

Run `make signing-identity` once, so that macOS keeps the Screen Recording permission across
rebuilds (see the README). For a quick check without the UI, `GustyShot --self-test` runs headless
checks and exits non-zero on failure:
`build/GustyShot.app/Contents/MacOS/GustyShot --self-test`.

### Tests

Tests use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`, `#require`). Don't
write XCTest tests, because XCTest isn't available with only the Command Line Tools.

`make test` points the compiler at Swift Testing's macro plugin, which SwiftPM doesn't always find
with the Command Line Tools ("plugin for module 'TestingMacros' not found"). To run one suite by
hand:

```sh
swift test -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" \
    --filter GustyCoreTests
```

Tests must run headless, without Screen Recording permission. Keep the logic you want to test
(geometry, stitching, layout, naming, rendering) in plain types that take values in and return
values out, and test those.

## Non-negotiables

We won't merge a pull request that breaks one of these, however useful it is.

### Privacy

GustyShot exists to be a screenshot tool you don't have to trust blindly.

- **No networking of any kind.** That rules out `URLSession`, `Network.framework`, sockets,
  `WKWebView`, update checks, telemetry and crash reporters. The sandbox has no network entitlement,
  and it stays that way.
- **No Accessibility or Input Monitoring.** That rules out `CGEventTap`, `AXIsProcessTrusted`,
  `AXUIElement`, `NSEvent.addGlobalMonitorForEvents` and synthesized events. Global shortcuts use
  Carbon `RegisterEventHotKey`, which needs no permission. Scrolling capture lets the user scroll.
- **No Apple Events or AppleScript.** Also no private APIs and no dynamic code loading. Don't spawn
  processes, with `Process` or any other way.
- **No third-party dependencies.** `Package.swift` declares none. Use Apple frameworks only.
- **Never log user content** (image data, recognized text, file names or paths) with `.public`
  privacy.

`make verify-privacy` checks the built binary for most of these. Run it before you open a pull
request.

### Sandbox-safe

The app must work inside the App Sandbox with the entitlements in
`Support/GustyShot.entitlements`. Write only to `SaveLocation.currentFolder()`, the app's container,
the temporary directory, or a location the user picked in an open or save panel.

The only device entitlements are the microphone (`com.apple.security.device.audio-input`) and the
camera (`com.apple.security.device.camera`). Each one comes with its usage description
(`NSMicrophoneUsageDescription`, `NSCameraUsageDescription`). `scripts/verify-privacy.sh` requires
the camera entitlement and `NSCameraUsageDescription` together or neither. Don't add any other
entitlement or `NS…UsageDescription` key. The privacy audit checks an allowlist and fails on
anything else.

### Design

Follow [docs/DESIGN.md](docs/DESIGN.md):

- Liquid Glass only on controls that float above content, and standard AppKit/SwiftUI chrome for
  windows.
- SF Symbols and semantic colours.
- Full keyboard and VoiceOver support.
- Respect Reduce Motion and Reduce Transparency.
- Follow the Human Interface Guidelines for text, menus, alerts and permissions.
- Keep visible copy minimal. Capture overlays show no instructional hints, and VoiceOver help
  carries the key instructions.

### Copyright

Contribute only your own original work, under the MIT License. Don't copy code, names, strings,
icons, layouts or artwork from any commercial screenshot app. Don't use the name of any other
screenshot product in code, UI strings, documentation or commit messages. SF Symbols and system
sounds are fine. Gradients and presets must be original.

## How the code fits together

GustyShot is a SwiftPM package with one module per feature. See
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for each module's public API.

| Module | Responsibility |
|---|---|
| `GustyShot` | The executable: menu bar item, capture coordinator, and wiring of every module |
| `GustyCore` | Shared models and services: `Capture`, preferences, export, history store, geometry, floating panels, toasts |
| `GustyCapture` | ScreenCaptureKit capture, frozen-screen area/window picker, live region picker, capture toolbar, countdown |
| `GustyAnnotate` | Annotation editor and renderer |
| `GustyQuickAccess` | Floating post-capture thumbnails |
| `GustyPin` | Always-on-top pinned images |
| `GustyHistory` | History browser window |
| `GustyRecord` | Screen recording (MP4) with the camera bubble, and GIF export |
| `GustyScroll` | Scrolling capture and image stitching |
| `GustyText` | On-device text recognition and QR/barcode decoding |
| `GustySettings` | Settings window, global shortcuts, onboarding, launch at login |

**The AppRouter rule.** Feature modules depend on `GustyCore` alone. When one feature needs another
(say, a thumbnail opening the editor), it calls a closure on `AppRouter.shared`. The `GustyShot`
target assigns those closures at launch, and it is the only target that imports feature modules.
Adding a module or a target means changing `Package.swift`, so open an issue first.

### Conventions

- Public APIs exchange screen rectangles in **AppKit global coordinates**. `ScreenGeometry` converts
  to and from Quartz and pixel coordinates.
- `Capture.image` is in pixels, and `Capture.scale` is pixels per point.
- UI types are `@MainActor`. Prefer async/await to callbacks. Do heavy image work off the main
  actor.
- Transient overlay windows (HUDs, thumbnails, toasts, recording controls) must not show up in
  captures. Use `FloatingPanel`, or call `CaptureExclusion.exclude(_:)`. Pins (`PinPanel`) and the
  camera bubble (`CameraOverlay`) are the exceptions: they're content the user means to capture, so
  they stay capturable.
- Module-private preferences use keys prefixed with the module name (`"annotate.lastColor"`).
  Shared preferences go through `Prefs`.
- The package builds with the Swift 6 toolchain in **Swift 5 language mode**.
- There are no SwiftPM resources. Images come from SF Symbols or from drawing code.

### SwiftUI `@State` and the Command Line Tools

In the macOS 26 SDK, SwiftUI's `@State` is a macro. Its plugin (`SwiftUIMacros`) doesn't ship with
the Command Line Tools, so a view that uses `@State` won't compile without Xcode. Keep view state in
an `ObservableObject` held with `@StateObject` or `@ObservedObject` instead. The `@Observable` macro
compiles, and the `@AppStorage` and `@Environment` property wrappers work.

## Pull request checklist

- [ ] `make test` passes, and new logic has tests.
- [ ] `make verify-privacy` passes.
- [ ] No new dependencies or entitlements, and no new privacy prompts.
- [ ] No network, Accessibility, Input Monitoring or scripting APIs.
- [ ] UI changes checked in Light and Dark appearance, with Reduce Motion on, with Increase
      Contrast on, and with VoiceOver.
- [ ] Every new control works from the keyboard, and icon-only buttons have an accessibility label
      and a tooltip.
- [ ] Docs updated if behaviour, a public API, a default or a shortcut changed: README, `CLAUDE.md`,
      `docs/ARCHITECTURE.md` and `docs/DESIGN.md`.
- [ ] All of it is your own original work.
