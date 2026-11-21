import AppKit
import GustyCore
import SwiftUI

/// Privacy: a plain-language account of what GustyShot can and can't do, live permission status,
/// history controls and how to verify it all.
struct PrivacySettingsView: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var screenAccess: ScreenRecordingAccessModel

    @AppStorage(Prefs.Key.historyEnabled) private var historyEnabled = true
    @AppStorage(Prefs.Key.historyRetentionDays) private var retentionDays = 30
    @AppStorage(Prefs.Key.recordMicrophone) private var recordMicrophone = false

    private let sandboxed = SandboxFacts.isSandboxed
    private let network = SandboxFacts.networkStatus

    var body: some View {
        Form {
            promisesSection
            permissionsSection
            historySection
            verifySection
        }
        .formStyle(.grouped)
    }

    // MARK: Promises

    private var promisesSection: some View {
        Section {
            FactRow(
                symbol: "lock.shield",
                title: "Runs in the App Sandbox",
                detail: "It can only use your Pictures folder, folders you pick, and its own storage."
            )
            FactRow(
                symbol: "network.slash",
                title: "No network access at all",
                detail: "It has no network entitlement, so macOS blocks every connection."
            )
            FactRow(
                symbol: "eye.slash",
                title: "No analytics, accounts or auto-updates",
                detail: "Nothing to sign in to and nothing that reports back."
            )
        } header: {
            Text("Your Screen Stays Yours")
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
                        .help("Open Privacy & Security › Screen & System Audio Recording")
                }
            } label: {
                Text("Screen & System Audio Recording")
                Text("The only permission GustyShot needs.")
            }

            LabeledContent {
                StatusLabel(
                    text: recordMicrophone ? MicrophoneAccess.current.description : "Not used",
                    tone: recordMicrophone && MicrophoneAccess.current == .denied ? .attention : .neutral
                )
            } label: {
                Text("Microphone")
                Text("Only while recording with “Record microphone” on.")
            }

            LabeledContent {
                StatusLabel(text: "Never requested", tone: .good)
            } label: {
                Text("Accessibility & Input Monitoring")
                Text("Shortcuts need no permission. GustyShot can’t read your typing.")
            }
        } header: {
            Text("Permissions")
        }
    }

    // MARK: History

    private var historySection: some View {
        Section {
            Toggle(isOn: $historyEnabled) {
                Text("Keep capture history")
                Text("A private copy that stays on this Mac. Files you saved elsewhere are never touched.")
            }
            .help("Keep a private copy of recent captures so you can find them again")
            Picker("Keep captures for", selection: $retentionDays) {
                ForEach(SettingsFormat.retentionOptions(including: retentionDays), id: \.self) { days in
                    Text(SettingsFormat.retentionLabel(days)).tag(days)
                }
            }
            .disabled(!historyEnabled)
            .help("Older captures are removed automatically")

            HStack(spacing: 8) {
                Text(SettingsFormat.captureCount(history.items.count) + " on this Mac")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Show in Finder") { showHistoryFolder() }
                    .help("Open the folder where history is kept")
                Button("Clear History…", role: .destructive) { confirmClearHistory() }
                    .disabled(history.items.isEmpty)
                    .help("Delete every capture in history")
            }
        } header: {
            Text("History")
        }
    }

    // MARK: Verify

    private var verifySection: some View {
        Section {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 6) {
                    StatusLabel(
                        text: sandboxed ? "App Sandbox on" : "App Sandbox off (development build)",
                        tone: sandboxed ? .good : .attention
                    )
                    switch network {
                    case .blockedBySandbox: StatusLabel(text: "Network blocked", tone: .good)
                    case .notSandboxed: StatusLabel(text: "Network not blocked", tone: .attention)
                    case .allowed: StatusLabel(text: "Network allowed", tone: .attention)
                    }
                }
            } label: {
                Text("Enforced by macOS")
                Text("Read live from this copy’s code signature.")
            }
        } header: {
            Text("Verify It Yourself")
        } footer: {
            Text("GustyShot is open source. Build it yourself and run “make verify-privacy” to list the entitlements macOS enforces and scan the app for networking code.")
                .font(.footnote)
                .foregroundStyle(.secondary)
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
        alert.informativeText = "This permanently deletes GustyShot’s copies of \(SettingsFormat.captureCount(count).lowercased()). Screenshots and recordings you saved to a folder aren’t affected."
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
