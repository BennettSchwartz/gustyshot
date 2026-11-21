<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="GustyShot app icon: white viewfinder corners and wind strokes on an orange squircle">
</p>

<h1 align="center">GustyShot</h1>

<p align="center">
  <a href="https://github.com/BennettSchwartz/gustyshot/actions/workflows/ci.yml"><img src="https://github.com/BennettSchwartz/gustyshot/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white" alt="Swift 6.2 or later">
  <img src="https://img.shields.io/badge/network%20access-none-2ea44f" alt="Network access: none">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
</p>

<p align="center">
  GustyShot takes screenshots and screen recordings from the macOS menu bar.<br>
  macOS itself keeps it offline: the App Sandbox blocks every network connection the app could make.
</p>

## Features

**Capturing**

- **Area, window, full screen or previous area.** GustyShot freezes the screen the moment you press
  the shortcut, so open menus and hover states stay put while you select. A size badge follows your
  selection, and an optional pixel magnifier in Settings › Capture helps you hit exact edges.
- **Precise selection.** Hold <kbd>Shift</kbd> for a square or <kbd>Option</kbd> to draw from the
  centre. Hold <kbd>Space</kbd> while dragging to move the selection, and nudge it with the arrow
  keys. Before you drag, <kbd>Space</kbd> switches to window mode and <kbd>Tab</kbd> steps through
  the windows on screen. Window captures keep or drop the shadow, as you prefer.
- **Text recognition.** Select an area and GustyShot copies its text to the clipboard, along with
  the contents of any QR code or barcode. Apple's Vision framework does the work on your Mac.
- **Scrolling capture.** Pick a region and scroll it yourself while GustyShot stitches the frames
  and keeps sticky headers in one piece. You do the scrolling, so GustyShot needs no Accessibility
  permission.
- **Screen recording** of a region or a whole screen to MP4, with microphone and system audio if you
  want them. Recordings run at up to 240 fps, as fast as your display refreshes (120 fps on a
  ProMotion display). You can also type a custom rate. Record at full resolution or cap the video
  at 2160p, 1440p, 1080p or 720p. GustyShot uses HEVC for recordings above 60 fps or larger than
  4096 × 2304, and H.264 for the rest. Export any recording as an animated GIF from its thumbnail.
- **Capture toolbar.** Capture & Record Options (<kbd>⇧⌘5</kbd> with the standard keys) works
  like the toolbar macOS shows for that shortcut. Its five modes come in the same order: Capture
  Full Screen, Capture Window, Capture Area, Record Full Screen and Record Area. In the screen and
  window modes, a click on a screen or a window captures or records it. In the area modes, adjust
  the area and press Capture or Record (or <kbd>Return</kbd>). The record modes put your inputs on
  the bar: turn the microphone or the camera on, and pick the device from the chevron beside it.
  System audio has its own toggle. The Options menu follows macOS. Save to picks where captures go,
  and Timer sets a countdown. Options holds the floating thumbnail and Remember Last Selection, and
  shows or hides the mouse pointer. Its Resolution menu sets the size of each capture. The record
  modes add mouse clicks and a Frame Rate menu that goes up to the display's refresh rate, with a
  custom rate too. Drag the toolbar to move it. It opens in the mode you used last, and
  <kbd>⌃⌘⎋</kbd> stops a recording. The Hide desktop icons toggle in Settings › Capture covers
  recordings as well as screenshots.
- **Camera bubble.** Turn the camera on in the capture toolbar, and a round, mirrored
  camera view floats over your recording so the video includes it. Until the recording starts, a
  placeholder stands in for the camera. Drag the bubble anywhere inside the recorded area, clear of
  the menu bar and the Dock, and it keeps that spot for next time. The camera's menu on the
  toolbar sets its size and moves it to any corner. Right-click it to change its size or hide it,
  or use Hide Camera in the control bar while you record.
- **Self-timer** for full-screen captures and for the capture toolbar. Press <kbd>Esc</kbd> to
  cancel the countdown.
- **Global shortcuts** for every action. Record your own in Settings, or hand GustyShot the standard
  macOS screenshot keys (see [Default shortcuts](#default-shortcuts)).

**Working with captures**

- **Floating thumbnail.** Click it to mark up the capture or play a recording. Drag it into any app
  to share the file, or flick it toward the screen edge to dismiss it. Hover over it to copy, save,
  pin or export a GIF. With Save as a file on, the capture saves once the thumbnail goes away, as in
  macOS. Copy puts it on the clipboard and closes the thumbnail without saving it. **Show Latest Thumbnail** in the menu brings it within reach of the keyboard
  and VoiceOver.
- **Annotation editor.** Draw arrows, lines, rectangles, ellipses, freehand strokes, highlights,
  text and numbered steps. Redact with pixelate or blur, which the editor bakes into the pixels, and
  finish with spotlight and crop. Every tool has a one-letter shortcut, and undo covers every change.
  Copy the result, save it, share it or pin it.
- **Backdrops.** Place a capture on a gradient or a solid colour, then adjust the padding, corner
  radius, shadow and aspect ratio.
- **Pin to screen.** Float a capture, or the image on your clipboard, above other windows. Zoom it,
  change its opacity, lock its position or copy it.
- **History.** Search and filter recent captures and recordings, then reopen, copy, pin or save any
  of them. History lives in the app's private container and expires on your schedule. You can
  also switch it off.
- **Your choice after each capture.** Save a file, copy the image, show the thumbnail or open the
  editor. A template sets file names using `{date}`, `{time}`, `{kind}`, `{app}` and `{timestamp}`.
- **Keyboard and VoiceOver** reach every feature. GustyShot respects Reduce Motion and Reduce
  Transparency, and it adapts to Light and Dark Mode.

## Why you can trust it

| | |
|---|---|
| **macOS blocks all network access** | GustyShot runs in the App Sandbox without the `network.client` or `network.server` entitlement, so the system refuses every connection the app attempts. |
| **One required permission** | GustyShot needs Screen & System Audio Recording, like every screenshot app. The microphone and the camera stay optional. GustyShot asks for the microphone or the camera only when you start a recording with it turned on. The camera feed appears on screen and goes into your recording on your Mac. |
| **Nothing watches your keyboard** | Global shortcuts use the Carbon hot-key API, which works without Accessibility or Input Monitoring access. |
| **Apple frameworks only** | The package depends on Apple frameworks alone, and this repository holds every line of code that runs. GustyShot collects no analytics. |
| **Your files stay on your Mac** | Captures save to `~/Pictures/GustyShot` or a folder you pick. History lives in the app's private container and expires on your schedule. |

Check it yourself:

```sh
make verify-privacy   # builds the app, then audits its entitlements and the APIs it links
```

## Requirements

- macOS 26 or later.
- Swift 6.2 or later. The Command Line Tools cover it (`xcode-select --install`). If you have
  Xcode, the build also compiles the layered Liquid Glass icon (`Support/AppIcon.icon`) with
  `actool`. Without Xcode, the build draws a flat version of the icon instead.

## Build and install

```sh
make app               # build/GustyShot.app: release build, sandboxed and signed
make run               # build and launch it
make install           # copy it to ~/Applications
make test              # run the test suite
make verify-privacy    # build, then audit entitlements, privacy prompts and linked APIs
make signing-identity  # one-time setup, see below
make clean
```

The top of [`scripts/build-app.sh`](scripts/build-app.sh) lists the build options, such as a debug
build or an unsandboxed development variant.

**Keep the Screen Recording permission across rebuilds.** macOS ties the permission to the app's
code signature. Ad-hoc builds get a new signature every time, so macOS asks again after each
rebuild. Run this once:

```sh
make signing-identity   # creates a local, self-signed "GustyShot Local Signing" identity
```

From then on, `make app` signs with that identity and the permission survives rebuilds. The key
stays in your login keychain, and macOS trusts it for code signing only.

To see the welcome screen again, run `open build/GustyShot.app --args --show-welcome`. To start
setup over with the default shortcuts, use `--reset-setup` instead.

## Default shortcuts

The defaults use ⌥⇧⌘ plus a number. They stay clear of the macOS screenshot shortcuts, and because
they include ⌘, they never interfere with typing. On many keyboards, ⌥ and ⌥⇧ combinations type
characters such as € or °.

| Action | Shortcut |
|---|---|
| Capture Text | ⌥⇧⌘2 |
| Capture Full Screen | ⌥⇧⌘3, or ⇧⌘3 with standard keys |
| Capture Area (<kbd>Space</kbd> for a window) | ⌥⇧⌘4, or ⇧⌘4 with standard keys |
| Capture Window | ⌥⇧⌘5 |
| Capture Previous Area | ⌥⇧⌘6 |
| Capture Scrolling Area | ⌥⇧⌘7 |
| Capture & Record Options (the capture toolbar) | ⌥⇧⌘8, or ⇧⌘5 with standard keys |
| Stop Recording | ⌃⌘⎋, or the Capture & Record Options shortcut |

The other actions start without a shortcut. Assign one, or change any shortcut, in
Settings › Shortcuts.

**Prefer the standard keys?** The welcome screen and Settings › Shortcuts can switch GustyShot to
the standard keys shown above. macOS answers its own screenshot shortcuts until you turn them off in
System Settings › Keyboard › Keyboard Shortcuts › Screenshots, and GustyShot checks that setting
for you.

## Permissions

| Permission | When GustyShot asks |
|---|---|
| Screen & System Audio Recording | GustyShot needs it for every capture. The welcome screen explains why and opens the right System Settings pane. Without it, everything except capturing keeps working. |
| Microphone | The first time you start a recording with the microphone turned on in the capture toolbar. |
| Camera | The first time you start a recording with the camera turned on in the capture toolbar. The feed shows on screen, and the recording captures it on your Mac. |
| Login Items | Only if you turn on "Launch at login". macOS may ask you to approve GustyShot in System Settings. |

When macOS denies the microphone or the camera, Settings › Privacy offers a button that opens the
right System Settings pane.

GustyShot never asks for Accessibility, Input Monitoring, Automation or Full Disk Access.

## Project layout

```
Sources/
  GustyShot/          the app: menu bar item, capture coordinator, module wiring
  GustyCore/          shared models and services (every module depends on it)
  GustyCapture/       ScreenCaptureKit capture, area/window and region pickers, capture toolbar, countdown
  GustyAnnotate/      annotation editor and renderer
  GustyQuickAccess/   floating post-capture thumbnails
  GustyPin/           pinned images
  GustyHistory/       history browser
  GustyRecord/        screen recording with the camera bubble, GIF export
  GustyScroll/        scrolling capture and stitching
  GustyText/          text recognition and QR/barcode decoding
  GustySettings/      Settings window, global shortcuts, onboarding, launch at login
Tests/                Swift Testing suites
Support/              Info.plist, entitlements, Liquid Glass app icon
scripts/              app bundle build, signing identity, privacy audit, fallback icon
docs/                 architecture and design notes
```

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) covers the module contracts and the capture flow.
[docs/DESIGN.md](docs/DESIGN.md) covers the Liquid Glass and Human Interface Guidelines rules that the
UI follows.

## Contributing

We welcome issues and pull requests. Read [CONTRIBUTING.md](CONTRIBUTING.md) first. It covers
the build and test workflow plus the privacy and design rules every change has to keep.

## License

GustyShot uses the MIT License (see [LICENSE](LICENSE)). It's an independent project, and all of
its code is original.
