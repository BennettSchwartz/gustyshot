<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="GustyShot app icon: white viewfinder corners and wind strokes on an orange squircle">
</p>

<h1 align="center">GustyShot</h1>

<p align="center">
  A private, open-source screenshot and screen-recording app for the macOS menu bar.<br>
  Built for macOS 26 with Liquid Glass. The App Sandbox makes sure it can never send anything off your Mac.
</p>

## Features

**Capture**

- **Area, window, full screen, or the previous area.** The screen freezes the moment you press the
  shortcut, so open menus, hover states and video frames stay put while you select. A size badge
  follows the selection, and an optional pixel magnifier (Settings › Capture) helps with exact edges.
- **Precise selection.** Hold <kbd>Shift</kbd> for a square, <kbd>Option</kbd> to draw from the
  centre, <kbd>Space</kbd> while dragging to move the selection. Arrow keys nudge it, and
  <kbd>Return</kbd> confirms. Before you drag, <kbd>Space</kbd> switches to window mode, and
  <kbd>Tab</kbd> steps through the windows on screen. Window captures can keep or drop the shadow.
- **Capture Text.** Select an area and its text, plus the contents of any QR code or barcode, goes
  to the clipboard. Recognition runs on your Mac with Apple's Vision framework.
- **Scrolling capture.** Pick a region and scroll it yourself. GustyShot stitches the frames as you
  go and keeps sticky headers and footers once. You do the scrolling, so it needs no Accessibility
  permission.
- **Screen recording** of a region or a whole screen to MP4. You can add microphone and system
  audio, the cursor and click highlights, and choose the frame rate. A recording's thumbnail can
  export it as an animated GIF.
- **Self-timer** for full-screen captures, with a countdown you can cancel with <kbd>Esc</kbd>.

**After the capture**

- **Floating thumbnail.** Click it to mark the capture up (or to play a recording), drag it into
  any app to share the file, or flick it toward the screen edge to dismiss it. Hover to copy, save,
  show in Finder, pin, or export a GIF. **Show Latest Thumbnail** in the menu reaches it from the
  keyboard and VoiceOver.
- **Annotation editor** with arrow, line, rectangle, ellipse, pen, highlighter, text, numbered
  steps, redaction (pixelate or blur, baked into the pixels), spotlight and crop. Every tool has a
  one-letter shortcut, and undo and redo cover every change. A **backdrop** adds a gradient, a
  solid colour or transparency around the image, with padding, rounded corners, a shadow and a
  fixed aspect ratio. Copy, save as PNG, JPEG or HEIC, share, or pin the result.
- **Pin to screen.** Keep a capture, or the image on the clipboard, floating above other windows.
  Zoom it, fade it, or lock its position.
- **History.** Browse, search and filter recent captures and recordings, and reopen, copy, pin or
  save them again. History stays in the app's private container and expires after the period you
  choose. You can also turn it off.

**Everyday use**

- **Global shortcuts** for every action, recorded in Settings. You can also hand GustyShot the
  standard <kbd>⇧⌘3</kbd>, <kbd>⇧⌘4</kbd> and <kbd>⇧⌘5</kbd> shortcuts (see
  [Default shortcuts](#default-shortcuts)).
- **You choose what happens after each capture:** save a file, copy it, show the thumbnail, or
  open the editor. File names come from a template (`{date}`, `{time}`, `{kind}`, `{app}`,
  `{timestamp}`).
- **Built for keyboard and VoiceOver use.** The app also follows Reduce Motion, Reduce
  Transparency, and Light and Dark appearance.

## Why you can trust it

| | |
|---|---|
| **No network access, enforced by macOS** | The app runs in the App Sandbox **without** the `network.client`/`network.server` entitlements, so the OS refuses every connection it tries to make. |
| **Asks for one permission** | Screen & System Audio Recording, which every screenshot app needs. The microphone is requested only if you turn on "Record microphone". |
| **No Accessibility / Input Monitoring** | Global shortcuts use the Carbon hot-key API, which needs no permission. Nothing watches your keyboard. |
| **No dependencies, no analytics, no updater** | The package uses Apple frameworks only, and all of its code is in this repository. |
| **Your files stay yours** | Captures save to `~/Pictures/GustyShot` (or a folder you pick). History lives in the app's private container and expires after the period you choose. |

You can check all of this yourself:

```sh
make verify-privacy   # builds the app, checks its entitlements against an allowlist, and scans it for
                      # networking, Input Monitoring, Accessibility, scripting and process-spawning APIs
```

## Requirements

- macOS 26 or later.
- Swift 6.2 or later. The Command Line Tools are enough (`xcode-select --install`).
- Xcode is optional. When it's installed, the build compiles the layered Liquid Glass app icon
  (`Support/AppIcon.icon`, editable in Icon Composer) with `actool`. Without Xcode, the build uses a
  flat version of the icon drawn by `scripts/make-icon.swift`.

## Build & install

```sh
make app               # build/GustyShot.app: release build, sandboxed and signed
make run               # build and launch it
make install           # copy it to ~/Applications
make test              # run the test suite
make verify-privacy    # build, then audit entitlements, privacy prompts and linked APIs
make signing-identity  # one-time setup, see below
make clean
```

Build options, such as a debug build or a non-sandboxed development variant, are listed at the top
of [`scripts/build-app.sh`](scripts/build-app.sh).

**Keep the Screen Recording permission across rebuilds.** macOS ties the permission to the app's
code signature. Ad-hoc builds get a new signature every time, so macOS asks again after each
rebuild. Run this once:

```sh
make signing-identity   # creates a local, self-signed "GustyShot Local Signing" identity
```

From then on, `make app` signs with that identity and the permission survives rebuilds. The key
stays on your Mac, in your login keychain, and is trusted only for code signing.

To see the welcome screen again, run `open build/GustyShot.app --args --show-welcome`. To start
setup over, with default shortcuts, use `--reset-setup` instead.

## Default shortcuts

The defaults are ⌥⇧⌘ plus a number. They don't clash with the macOS shortcuts, so you don't have
to turn anything off. They also include ⌘, so they never get in the way of typing. (On many
keyboards, ⌥ and ⌥⇧ combinations type characters such as €, ° or \\.)

| Action | Shortcut |
|---|---|
| Capture Text | ⌥⇧⌘2 |
| Capture Full Screen | ⌥⇧⌘3 |
| Capture Area (<kbd>Space</kbd> for a window) | ⌥⇧⌘4 |
| Capture Window | ⌥⇧⌘5 |
| Capture Previous Area | ⌥⇧⌘6 |
| Capture Scrolling Area | ⌥⇧⌘7 |
| Record Screen (press again to stop) | ⌥⇧⌘8 |

Capture Full Screen with Timer, Pin Clipboard Image and Show History have no default shortcut. You
can assign one, or change any shortcut, in Settings › Shortcuts.

**Prefer the familiar keys?** The welcome screen, and Settings › Shortcuts › Standard Shortcuts,
can switch GustyShot to **⇧⌘3** for full screen, **⇧⌘4** for an area (<kbd>Space</kbd> for a
window) and **⇧⌘5** for recording. macOS answers those keys itself until you turn off its own
versions in System Settings › Keyboard › Keyboard Shortcuts › Screenshots. GustyShot checks that
setting and links you to it.

## Permissions

| Permission | When it's asked for |
|---|---|
| Screen & System Audio Recording | Required to capture anything. The welcome screen explains it and opens the right System Settings pane. Without it, the menu, Settings and History still work. |
| Microphone | Only the first time you record with "Record microphone" turned on. |
| Login Items | Only if you turn on "Launch at login". macOS may ask you to approve it in System Settings › General › Login Items. |

GustyShot never asks for Accessibility, Input Monitoring, Automation or Full Disk Access.

## Project layout

```
Sources/
  GustyShot/          the app: menu bar item, capture coordinator, module wiring
  GustyCore/          shared models and services (every module depends on it)
  GustyCapture/       ScreenCaptureKit capture, area/window and region pickers, countdown
  GustyAnnotate/      annotation editor and renderer
  GustyQuickAccess/   floating post-capture thumbnails
  GustyPin/           pinned images
  GustyHistory/       history browser
  GustyRecord/        screen recording and GIF export
  GustyScroll/        scrolling capture and stitching
  GustyText/          text recognition and QR/barcode decoding
  GustySettings/      Settings window, global shortcuts, onboarding, launch at login
Tests/                Swift Testing suites
Support/              Info.plist, entitlements, Liquid Glass app icon
scripts/              app bundle build, signing identity, privacy audit, fallback icon
docs/                 architecture and design notes
```

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) covers the module contracts and the capture flow.
[docs/DESIGN.md](docs/DESIGN.md) covers the Liquid Glass and Human Interface Guidelines rules the UI
follows.

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first. It covers
building, testing, and the privacy and design rules every change has to keep.

## License

MIT. See [LICENSE](LICENSE). GustyShot is an independent project, written from scratch, and is
not affiliated with any other screenshot app.
