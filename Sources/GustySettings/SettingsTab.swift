/// The panes of the Settings window, in toolbar order.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case capture
    case shortcuts
    case privacy
    case about

    public var id: String { rawValue }

    /// The tab saved as `rawValue` (the last one shown), or General when nothing was saved or the saved
    /// tab no longer exists (such as the Recording tab of earlier versions).
    static func restored(_ rawValue: String?) -> SettingsTab {
        rawValue.flatMap(SettingsTab.init(rawValue:)) ?? .general
    }

    /// Toolbar label and window title (Title Case, per the HIG).
    public var title: String {
        switch self {
        case .general: "General"
        case .capture: "Capture"
        case .shortcuts: "Shortcuts"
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
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}
