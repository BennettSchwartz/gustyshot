/// The panes of the Settings window, in toolbar order.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case capture
    case shortcuts
    case recording
    case privacy
    case about

    public var id: String { rawValue }

    /// Toolbar label and window title (Title Case, per the HIG).
    public var title: String {
        switch self {
        case .general: "General"
        case .capture: "Capture"
        case .shortcuts: "Shortcuts"
        case .recording: "Recording"
        case .privacy: "Privacy"
        case .about: "About"
        }
    }

    /// SF Symbol shown in the toolbar.
    public var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .capture: "camera.viewfinder"
        case .shortcuts: "command"
        case .recording: "record.circle"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }

    /// Tooltip for the toolbar item.
    var helpText: String {
        switch self {
        case .general: "Startup, sounds and what happens after a capture"
        case .capture: "Where and how screenshots are saved"
        case .shortcuts: "Global keyboard shortcuts"
        case .recording: "Screen recording options"
        case .privacy: "Permissions, history and how GustyShot protects your privacy"
        case .about: "Version and license"
        }
    }
}
