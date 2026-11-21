import AppKit
import AVFoundation
import CoreGraphics
import GustyCore
import Security
import SwiftUI

// MARK: - System Settings links

/// Deep links into System Settings. Opening a URL with NSWorkspace needs no permission.
enum SystemSettingsLink {
    static let screenRecording = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    static let microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static let keyboardShortcuts = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"

    @MainActor
    static func open(_ link: String) {
        guard let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Screen Recording permission

/// Live Screen Recording permission state. Polls `CGPreflightScreenCaptureAccess` every 2 s while
/// someone is looking (the pane or onboarding window calls `setMonitoring`), since macOS posts no
/// notification when the user flips the switch in System Settings.
@MainActor
final class ScreenRecordingAccessModel: ObservableObject {
    @Published private(set) var isGranted: Bool
    /// macOS's own permission prompt has been shown (it only ever appears once per app).
    @Published private(set) var hasRequested = UserDefaults.standard.bool(forKey: ScreenRecordingAccessModel.requestedKey)
    private static let requestedKey = "settings.screenRecordingRequested"

    /// For a fresh setup (`--reset-setup`).
    static func forgetRequest() { UserDefaults.standard.removeObject(forKey: requestedKey) }

    private var timer: Timer?

    init() { isGranted = CGPreflightScreenCaptureAccess() }

    func setMonitoring(_ on: Bool) {
        if on {
            refresh()
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    func refresh() {
        let granted = CGPreflightScreenCaptureAccess()
        guard granted != isGranted else { return }
        isGranted = granted
        if granted { announceForAccessibility("Screen Recording is allowed") }
    }

    /// One request at a time: the first call shows macOS's own prompt (which has its own button
    /// to System Settings). The prompt never appears again, so later calls open the right pane.
    func request() {
        if !hasRequested {
            hasRequested = true
            UserDefaults.standard.set(true, forKey: Self.requestedKey)
            if CGRequestScreenCaptureAccess() { refresh() }
        } else {
            SystemSettingsLink.open(SystemSettingsLink.screenRecording)
        }
    }

    func openSettings() { SystemSettingsLink.open(SystemSettingsLink.screenRecording) }
}

/// Relaunches GustyShot (macOS sometimes only applies a new Screen Recording grant after a restart).
@MainActor
enum AppRelauncher {
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    Toast.showError(GustyError.failed("Couldn’t reopen GustyShot. \(error.localizedDescription)"))
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

// MARK: - Microphone permission (read-only; never prompts)

enum MicrophoneAccess: Equatable {
    case notDetermined, granted, denied

    static var current: MicrophoneAccess {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    var description: String {
        switch self {
        case .notDetermined: "Not asked yet"
        case .granted: "Allowed"
        case .denied: "Not allowed"
        }
    }
}

// MARK: - Entitlements of the running build

/// Reads this process's own entitlements with the public `SecTask` API, so the Privacy pane can show
/// what macOS actually enforces rather than just promising it.
enum SandboxFacts {
    static func hasEntitlement(_ key: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        return (value as? Bool) ?? false
    }

    static var isSandboxed: Bool {
        hasEntitlement("com.apple.security.app-sandbox") || AppInfo.isSandboxed
    }

    static var networkStatus: NetworkStatus {
        NetworkStatus.evaluate(
            sandboxed: isSandboxed,
            networkClient: hasEntitlement("com.apple.security.network.client"),
            networkServer: hasEntitlement("com.apple.security.network.server")
        )
    }
}

// MARK: - Shared views

/// A coloured status symbol plus text, e.g. ✓ Allowed / ⚠︎ Not allowed.
struct StatusLabel: View {
    enum Tone { case good, attention, neutral }

    let text: String
    let tone: Tone

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbolName)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private var symbolName: String {
        switch tone {
        case .good: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .neutral: "circle.dashed"
        }
    }

    private var color: Color {
        switch tone {
        case .good: .green
        case .attention: .orange
        case .neutral: .secondary
        }
    }
}

/// A row with an SF Symbol, a bold title and a secondary explanation (Privacy pane).
struct FactRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shows a `ShortcutRowMessage` under its row in the Shortcuts pane.
struct InlineMessageView: View {
    let message: ShortcutRowMessage

    var body: some View {
        Label {
            Text(message.text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: message.symbolName)
                .foregroundStyle(message.style == .warning ? Color.orange : Color.secondary)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Window behaviour

/// A standard titled window that also understands ⌘W and the basic editing shortcuts when the
/// app has no main menu providing them (GustyShot is a menu bar app).
class StandardKeyWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        if let menu = NSApp.mainMenu, menu.performKeyEquivalent(with: event) { return true }
        guard let selector = EditingKeys.action(
            for: event.charactersIgnoringModifiers ?? "",
            flags: event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        ) else { return false }
        if selector == #selector(NSWindow.performClose(_:)) {
            performClose(nil)
            return true
        }
        return NSApp.sendAction(selector, to: nil, from: self)
    }
}

/// Maps standard key equivalents to their actions (pure; used by `StandardKeyWindow`).
enum EditingKeys {
    static func action(for characters: String, flags: NSEvent.ModifierFlags) -> Selector? {
        let relevant = flags.intersection([.command, .shift, .option, .control])
        let key = characters.lowercased()
        if relevant == .command {
            switch key {
            case "w": return #selector(NSWindow.performClose(_:))
            case "x": return #selector(NSText.cut(_:))
            case "c": return #selector(NSText.copy(_:))
            case "v": return #selector(NSText.paste(_:))
            case "a": return #selector(NSText.selectAll(_:))
            case "z": return Selector(("undo:"))
            default: return nil
            }
        }
        if relevant == [.command, .shift], key == "z" { return Selector(("redo:")) }
        return nil
    }
}
