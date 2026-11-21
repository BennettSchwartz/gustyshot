import AppKit
import GustyCore
import SwiftUI

/// Privacy: one plain statement with the sandbox and network status macOS enforces, live
/// permission status and history controls.
struct PrivacySettingsView: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var screenAccess: ScreenRecordingAccessModel

    @AppStorage(Prefs.Key.historyEnabled) private var historyEnabled = true
    @AppStorage(Prefs.Key.historyRetentionDays) private var retentionDays = 30
    @AppStorage(Prefs.Key.recordMicrophone) private var recordMicrophone = false
    @AppStorage(Prefs.Key.recordCamera) private var recordCamera = false

    private let sandboxed = SandboxFacts.isSandboxed
    private let network = SandboxFacts.networkStatus

    var body: some View {
        Form {
            statusSection
            permissionsSection
            historySection
        }
        .formStyle(.grouped)
    }

    // MARK: Status

    /// The one plain statement, backed by what this copy's code signature actually says.
    private var statusSection: some View {
        Section {
            Text("GustyShot has no network access. Nothing leaves this Mac.")
            LabeledContent("App Sandbox") {
                StatusLabel(text: sandboxed ? "On" : "Off (development build)", tone: sandboxed ? .good : .attention)
            }
            LabeledContent("Network") {
                switch network {
                case .blockedBySandbox: StatusLabel(text: "Blocked", tone: .good)
                case .notSandboxed: StatusLabel(text: "Not blocked", tone: .attention)
                case .allowed: StatusLabel(text: "Allowed", tone: .attention)
                }
            }
        }
    }

    // MARK: Permissions

    private var permissionsSection: some View {
        Section {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 6) {
                    StatusLabel(
                        text: screenAccess.isGranted ? "Allowed" : "Not allowed",
                        tone: screenAccess.isGranted ? .good : .attention
                    )
                    Button("Open System Settings…") { screenAccess.openSettings() }
                        .controlSize(.small)
                }
            } label: {
                Text("Screen & System Audio Recording")
            }

            LabeledContent {
                StatusLabel(
                    text: recordMicrophone ? MicrophoneAccess.current.description : "Not used",
                    tone: recordMicrophone && MicrophoneAccess.current == .denied ? .attention : .neutral
                )
            } label: {
                Text("Microphone")
            }

            LabeledContent {
                StatusLabel(
                    text: recordCamera ? CameraPermission.current.description : "Not used",
                    tone: recordCamera && CameraPermission.current == .denied ? .attention : .neutral
                )
            } label: {
                Text("Camera")
            }

            LabeledContent {
                StatusLabel(text: "Never requested", tone: .good)
            } label: {
                Text("Accessibility & Input Monitoring")
            }
        } header: {
            Text("Permissions")
        }
    }

    // MARK: History

    private var historySection: some View {
        Section {
            Toggle("Keep capture history", isOn: $historyEnabled)
            Picker("Keep captures for", selection: $retentionDays) {
                ForEach(SettingsFormat.retentionOptions(including: retentionDays), id: \.self) { days in
                    Text(SettingsFormat.retentionLabel(days)).tag(days)
                }
            }
            .disabled(!historyEnabled)

            HStack(spacing: 8) {
                Text(SettingsFormat.captureCount(history.items.count))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Show in Finder") { showHistoryFolder() }
                Button("Clear History…", role: .destructive) { confirmClearHistory() }
                    .disabled(history.items.isEmpty)
            }
        } header: {
            Text("History")
        }
    }

    // MARK: Actions

    private func showHistoryFolder() {
        let directory = history.directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !NSWorkspace.shared.open(directory) {
            Toast.showError(GustyError.failed("Couldn’t open the history folder in Finder."))
        }
    }

    private func confirmClearHistory() {
        let count = history.items.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear Capture History?"
        alert.informativeText = "This permanently deletes \(SettingsFormat.captureCount(count).lowercased()) from history. Files you saved aren’t affected."
        let clear = alert.addButton(withTitle: "Clear History")
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"

        let store = history
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                store.removeAll()
                Toast.show("History cleared", symbol: "trash")
            }
        }
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }
}
