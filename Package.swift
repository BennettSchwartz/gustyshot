// swift-tools-version: 6.2
//
// GustyShot — a private, open-source screenshot & screen-recording tool for macOS.
//
// Module layout (one feature per module; feature modules depend only on GustyCore,
// and the GustyShot executable wires them together through `AppRouter`):
//
//   GustyCore         shared models, preferences, export, history store, geometry, HUD
//   GustyCapture      ScreenCaptureKit capture + interactive area/window selection overlay
//   GustyAnnotate     annotation editor (arrows, shapes, text, blur, steps, crop, backdrop)
//   GustyQuickAccess  floating post-capture thumbnails
//   GustyPin          always-on-top pinned screenshots
//   GustyHistory      capture history browser
//   GustyRecord       screen recording (MP4) + GIF export
//   GustyScroll       scrolling capture + image stitching
//   GustyText         on-device text recognition (OCR) + QR/barcode decoding
//   GustySettings     settings window, global hotkeys, onboarding
//   GustyShot         the app: menu bar item, capture coordinator
//
// Build the .app with `make app` (see scripts/build-app.sh). There are no SwiftPM
// resources on purpose: every image is drawn in code or comes from SF Symbols.

import PackageDescription

let featureModules = [
    "GustyCapture", "GustyAnnotate", "GustyQuickAccess", "GustyPin", "GustyHistory",
    "GustyRecord", "GustyScroll", "GustyText", "GustySettings",
]

var targets: [Target] = [
    .target(name: "GustyCore"),
    .executableTarget(
        name: "GustyShot",
        dependencies: ["GustyCore"] + featureModules.map { .target(name: $0) }
    ),
    .testTarget(name: "GustyCoreTests", dependencies: ["GustyCore"]),
]

targets += featureModules.map { .target(name: $0, dependencies: ["GustyCore"]) }

for module in ["GustyCapture", "GustyAnnotate", "GustyScroll", "GustyText", "GustyRecord", "GustySettings"] {
    targets.append(.testTarget(name: "\(module)Tests", dependencies: ["GustyCore", .target(name: module)]))
}

let package = Package(
    name: "GustyShot",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "GustyShot", targets: ["GustyShot"]),
    ],
    targets: targets,
    swiftLanguageModes: [.v5]
)
