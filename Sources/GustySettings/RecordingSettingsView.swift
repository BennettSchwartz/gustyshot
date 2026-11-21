import AppKit
import GustyCore
import SwiftUI

/// Recording: frame rate, cursor, clicks and audio sources.
struct RecordingSettingsView: View {
    @AppStorage(Prefs.Key.recordFPS) private var fps = 30
    @AppStorage(Prefs.Key.recordShowCursor) private var showCursor = true
    @AppStorage(Prefs.Key.recordShowClicks) private var showClicks = true
    @AppStorage(Prefs.Key.recordMicrophone) private var microphone = false
    @AppStorage(Prefs.Key.recordSystemAudio) private var systemAudio = false

    @StateObject private var mic = MicrophoneStatusModel()

    var body: some View {
        Form {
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

            Section {
                Toggle(isOn: $microphone) {
                    Text("Record microphone")
                    Text("macOS asks for access the first time you record with it.")
                }
                if microphone, mic.access == .denied {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StatusLabel(text: "Microphone access is off for GustyShot.", tone: .attention)
                            .font(.callout)
                        Spacer(minLength: 8)
                        Button("Open System Settings…") { SystemSettingsLink.open(SystemSettingsLink.microphone) }
                            .help("Open Privacy & Security › Microphone")
                    }
                }
                Toggle(isOn: $systemAudio) {
                    Text("Record system audio")
                    Text("Sound playing on your Mac, such as videos and calls.")
                }
            } header: {
                Text("Audio")
            } footer: {
                Text("Audio is recorded into the video file and never leaves your Mac.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { mic.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in mic.refresh() }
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
