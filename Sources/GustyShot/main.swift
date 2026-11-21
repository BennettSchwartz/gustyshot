import AppKit
import GustyCore

// GustyShot entry point.
//
// `--self-test` runs headless checks (no windows, no permission prompts), prints one line per check
// and exits 0 when everything passes, 1 otherwise. It runs before any UI object is created.

Prefs.registerDefaults()

if CommandLine.arguments.contains("--self-test") {
    SelfTest.runAndExit()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    AppDelegate.instance = delegate   // NSApplication.delegate is weak
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
