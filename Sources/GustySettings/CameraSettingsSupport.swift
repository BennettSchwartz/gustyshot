import AVFoundation
import Combine
import GustyCore
import SwiftUI

extension SystemSettingsLink {
    static let camera = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
}

/// Camera permission as the Recording pane shows it.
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

/// One entry of the Camera picker.
struct CameraChoice: Identifiable, Equatable {
    /// `AVCaptureDevice.uniqueID`, or "" for the default camera (stored as no preference).
    let id: String
    let name: String

    static let defaultChoice = CameraChoice(id: "", name: "Default")

    /// "Default" first, then each connected camera. A chosen camera that isn't connected stays
    /// listed, so the picker never shows a blank selection (recordings use the default meanwhile).
    static func choices(connected: [CameraChoice], selected: String) -> [CameraChoice] {
        var list = [defaultChoice]
        list.append(contentsOf: connected)
        if !selected.isEmpty, !connected.contains(where: { $0.id == selected }) {
            list.append(CameraChoice(id: selected, name: "Unavailable Camera"))
        }
        return list
    }
}

/// Camera permission and the connected cameras for the Recording pane. The camera list follows
/// cameras being connected and disconnected.
@MainActor
final class CameraSettingsModel: ObservableObject {
    @Published private(set) var access = CameraPermission.current
    @Published private(set) var cameras: [CameraChoice] = []

    static let deviceTypes: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]

    private var cancellables: Set<AnyCancellable> = []

    init() {
        let center = NotificationCenter.default
        center.publisher(for: AVCaptureDevice.wasConnectedNotification)
            .merge(with: center.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            .store(in: &cancellables)
    }

    func refresh() {
        let current = CameraPermission.current
        if current != access { access = current }
        let found = Self.connectedCameras()
        if found != cameras { cameras = found }
    }

    /// Asks macOS for camera access if it hasn't been asked yet. Settings is a good moment: no
    /// capture overlay covers the prompt.
    func requestAccessIfNeeded() {
        guard CameraPermission.current == .notDetermined else {
            refresh()
            return
        }
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            refresh()
        }
    }

    static func connectedCameras() -> [CameraChoice] {
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: deviceTypes, mediaType: .video, position: .unspecified)
        return discovery.devices.map { CameraChoice(id: $0.uniqueID, name: $0.localizedName) }
    }
}
