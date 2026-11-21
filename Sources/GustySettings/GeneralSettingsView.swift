import AppKit
import GustyCore
import SwiftUI

/// General: startup, sounds, what happens to each capture, and the thumbnail shown after one.
struct GeneralSettingsView: View {
    @StateObject private var launchAtLogin = LaunchAtLoginModel()

    @AppStorage(Prefs.Key.playSounds) private var playSounds = true
    @AppStorage(Prefs.Key.afterCaptureSave) private var saveToFolder = true
    @AppStorage(Prefs.Key.afterCaptureCopyToClipboard) private var copyToClipboard = true
    @AppStorage(Prefs.Key.afterCaptureOpenEditor) private var openEditor = false
    @AppStorage(Prefs.Key.historyEnabled) private var historyEnabled = true
    @AppStorage(Prefs.Key.afterCaptureShowQuickAccess) private var showThumbnail = true
    @AppStorage(Prefs.Key.quickAccessSide) private var thumbnailSide: QuickAccessSide = .right
    @AppStorage(Prefs.Key.quickAccessAutoClose) private var autoHide = true
    @AppStorage(Prefs.Key.quickAccessAutoCloseDelay) private var autoHideDelay = 10.0

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin.isOn }, set: { launchAtLogin.set($0) }))
                    .help("Open GustyShot automatically when you log in")
                if launchAtLogin.requiresApproval {
                    approvalHint
                }
                Toggle("Play sounds", isOn: $playSounds)
                    .help("Play a short sound when a capture or recording finishes")
            }

            Section {
                Toggle("Save as a file", isOn: $saveToFolder)
                    .help("Save each capture to the folder chosen in Capture settings")
                Toggle("Copy to the clipboard", isOn: $copyToClipboard)
                    .help("Put each capture on the clipboard, ready to paste")
                Toggle("Open in the editor", isOn: $openEditor)
                    .help("Open each capture in the editor to mark it up")
            } header: {
                Text("Each Capture")
            } footer: {
                if let note = SettingsFormat.afterCaptureNote(
                    showThumbnail: showThumbnail, copy: copyToClipboard, save: saveToFolder,
                    openEditor: openEditor, historyEnabled: historyEnabled
                ) {
                    Label(note, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle(isOn: $showThumbnail) {
                    Text("Show a thumbnail after each capture")
                    Text("A small preview at the edge of the screen. Mark up, copy, save, pin or drag the capture from there.")
                }

                Group {
                    Picker("Screen side", selection: $thumbnailSide) {
                        ForEach(QuickAccessSide.allCases) { side in
                            Text(side.displayName).tag(side)
                        }
                    }
                    .pickerStyle(.segmented)
                    .help("Which side of the screen the thumbnail appears on")

                    Toggle("Hide automatically", isOn: $autoHide)
                    if autoHide {
                        LabeledContent("Hide after") {
                            HStack(spacing: 10) {
                                Slider(value: $autoHideDelay, in: SettingsFormat.autoCloseRange, step: 5)
                                    .labelsHidden()
                                    .frame(maxWidth: 220)
                                    .accessibilityLabel("Hide after")
                                    .accessibilityValue(SettingsFormat.seconds(autoHideDelay, spoken: true))
                                Text(SettingsFormat.seconds(autoHideDelay))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 36, alignment: .trailing)
                                    .accessibilityHidden(true)
                            }
                        }
                        .help("How long the thumbnail stays before it hides on its own. Pointing at it keeps it open.")
                    }
                }
                .disabled(!showThumbnail)
            } header: {
                Text("Thumbnail")
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: LaunchAtLogin.didChange)) { _ in
            launchAtLogin.refresh()
        }
    }

    private var approvalHint: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("macOS needs your approval. Allow GustyShot in Login Items.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Open Login Items…") { LaunchAtLogin.openLoginItemsSettings() }
                .help("Open System Settings › General › Login Items")
        }
        .accessibilityElement(children: .contain)
    }
}
