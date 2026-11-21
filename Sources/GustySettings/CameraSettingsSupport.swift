import AVFoundation

extension SystemSettingsLink {
    static let camera = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
}

/// Camera permission as the Privacy pane shows it (read-only; never prompts).
enum CameraPermission: Equatable {
    case notDetermined
    case granted
    /// Denied, or restricted by the system.
    case denied

    static func from(_ status: AVAuthorizationStatus) -> CameraPermission {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    static var current: CameraPermission {
        from(AVCaptureDevice.authorizationStatus(for: .video))
    }

    var description: String {
        switch self {
        case .notDetermined: "Not asked yet"
        case .granted: "Allowed"
        case .denied: "Not allowed"
        }
    }
}
