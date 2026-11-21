import AppKit
import GustyCore
import ServiceManagement

/// Open GustyShot automatically when you log in, via `SMAppService.mainApp` (the modern,
/// sandbox-friendly login item API — it appears in System Settings › General › Login Items).
@MainActor
public enum LaunchAtLogin {
    /// Posted after GustyShot changes the login item.
    static let didChange = Notification.Name("GustySettings.LaunchAtLoginDidChange")

    /// Whether the login item is enabled (not merely awaiting approval). Setting it registers or
    /// unregisters the login item.
    public static var isEnabled: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { setEnabled(newValue) }
    }

    /// Opens System Settings › General › Login Items.
    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Registers or unregisters the login item. Errors are shown as a toast. Returns success.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        defer { NotificationCenter.default.post(name: didChange, object: nil) }
        do {
            if enabled {
                guard service.status != .enabled else { return true }
                try service.register()
            } else {
                guard service.status == .enabled || service.status == .requiresApproval else { return true }
                try service.unregister()
            }
            return true
        } catch {
            let verb = enabled ? "turn on" : "turn off"
            Toast.showError(GustyError.failed("Couldn’t \(verb) Launch at Login. \(error.localizedDescription)"))
            return false
        }
    }
}

/// Observable mirror of the login-item state for the General pane.
@MainActor
final class LaunchAtLoginModel: ObservableObject {
    /// On when enabled *or* waiting for approval — that is what the user asked for.
    @Published private(set) var isOn = false
    /// Registered, but macOS is waiting for the user to allow it in Login Items.
    @Published private(set) var requiresApproval = false

    init() { refresh() }

    func refresh() {
        let status = SMAppService.mainApp.status
        let on = status == .enabled || status == .requiresApproval
        if on != isOn { isOn = on }
        if (status == .requiresApproval) != requiresApproval { requiresApproval = status == .requiresApproval }
    }

    func set(_ on: Bool) {
        LaunchAtLogin.setEnabled(on)
        refresh()
    }
}
