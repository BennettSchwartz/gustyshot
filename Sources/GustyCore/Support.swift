import AppKit
import os

public enum AppInfo {
    public static let name = "GustyShot"
    public static var bundleID: String { Bundle.main.bundleIdentifier ?? "dev.gustyshot.GustyShot" }
    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
    /// True when running inside the App Sandbox (the default build).
    public static var isSandboxed: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil }
}

/// Unified logging. Nothing is logged with `.public` privacy except non-identifying diagnostics.
public enum Log {
    public static let core = Logger(subsystem: "GustyShot", category: "core")
    public static func make(_ category: String) -> Logger { Logger(subsystem: "GustyShot", category: category) }
}

/// Small, polite feedback sounds (system alert sounds; muted when "Play sounds" is off).
@MainActor
public enum Sounds {
    public static func playCapture() { play("Tink") }
    public static func playRecordingStart() { play("Pop") }
    public static func playRecordingStop() { play("Bottle") }
    public static func playError() { NSSound.beep() }

    private static func play(_ name: String) {
        guard Prefs.playSounds else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}

/// Accessibility-aware motion helpers.
@MainActor
public enum Motion {
    /// Honour "Reduce motion": callers should skip non-essential animation when true.
    public static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Duration to use for a UI animation, 0 when Reduce Motion is on.
    public static func duration(_ seconds: TimeInterval) -> TimeInterval { reduced ? 0 : seconds }
}

/// Posts a VoiceOver announcement (e.g. "Screenshot copied").
@MainActor
public func announceForAccessibility(_ message: String) {
    guard let app = NSApp else { return }
    NSAccessibility.post(
        element: app,
        notification: .announcementRequested,
        userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
    )
}
