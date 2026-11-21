import AppKit
import GustyCore
import SwiftUI

/// Recording: frame rate, cursor, clicks, the camera bubble and audio sources.
struct RecordingSettingsView: View {
    @AppStorage(Prefs.Key.recordFPS) private var fps = 30
    @AppStorage(Prefs.Key.recordShowCursor) private var showCursor = true
    @AppStorage(Prefs.Key.recordShowClicks) private var showClicks = true
    @AppStorage(Prefs.Key.recordCamera) private var camera = false
    @AppStorage(Prefs.Key.recordCameraDevice) private var cameraDevice = ""
    @AppStorage(Prefs.Key.recordCameraSize) private var cameraSize = CameraBubbleSize.medium
    @AppStorage(Prefs.Key.recordMicrophone) private var microphone = false
    @AppStorage(Prefs.Key.recordSystemAudio) private var systemAudio = false

    @StateObject private var mic = MicrophoneStatusModel()
    @StateObject private var cameraStatus = CameraSettingsModel()

    var body: some View {
        Form {
            videoSection
            cameraSection
            audioSection
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshPermissions)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPermissions() }
    }

    private var videoSection: some View {
        Section {
            Picker("Frame rate", selection: $fps) {
                ForEach(SettingsFormat.options(SettingsFormat.frameRateChoices, including: fps), id: \.self) { value in
                    Text(SettingsFormat.framesPerSecond(value)).tag(value)
                }
            }
            .help("Higher frame rates look smoother but make larger files")
            Toggle("Show cursor", isOn: $showCursor)
                .help("Include the pointer in recordings")
            Toggle("Highlight clicks", isOn: $showClicks)
                .help("Draw a brief ring where you click")
        } header: {
            Text("Video")
        }
    }

    private var cameraSection: some View {
        Section {
            Toggle("Show camera", isOn: $camera)
                .help("Show your camera in a bubble while recording")
            if camera, cameraStatus.access == .denied {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusLabel(text: "Camera access is off for GustyShot.", tone: .attention)
                        .font(.callout)
                    Spacer(minLength: 8)
                    Button("Open System Settings…") { SystemSettingsLink.open(SystemSettingsLink.camera) }
                        .help("Open Privacy & Security › Camera")
                }
            }
            Picker("Camera", selection: $cameraDevice) {
                ForEach(CameraChoice.choices(connected: cameraStatus.cameras, selected: cameraDevice)) { choice in
                    Text(choice.name).tag(choice.id)
                }
            }
            .disabled(!camera)
            Picker("Size", selection: $cameraSize) {
                ForEach(CameraBubbleSize.allCases) { size in
                    Text(size.displayName).tag(size)
                }
            }
            .disabled(!camera)
        } header: {
            Text("Camera")
        }
        .onChange(of: camera) { _, isOn in
            if isOn { cameraStatus.requestAccessIfNeeded() }
        }
    }

    private var audioSection: some View {
        Section {
            Toggle("Record microphone", isOn: $microphone)
            if microphone, mic.access == .denied {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusLabel(text: "Microphone access is off for GustyShot.", tone: .attention)
                        .font(.callout)
                    Spacer(minLength: 8)
                    Button("Open System Settings…") { SystemSettingsLink.open(SystemSettingsLink.microphone) }
                        .help("Open Privacy & Security › Microphone")
                }
            }
            Toggle("Record system audio", isOn: $systemAudio)
        } header: {
            Text("Audio")
        }
    }

    private func refreshPermissions() {
        mic.refresh()
        cameraStatus.refresh()
    }
}

/// Microphone permission for the Recording pane, refreshed whenever GustyShot becomes active.
@MainActor
final class MicrophoneStatusModel: ObservableObject {
    @Published private(set) var access: MicrophoneAccess = MicrophoneAccess.current

    func refresh() {
        let current = MicrophoneAccess.current
        if current != access { access = current }
    }
}
