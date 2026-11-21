import GustyCore
import SwiftUI

/// State for the Shortcuts pane: current bindings plus per-row feedback.
@MainActor
final class ShortcutsModel: ObservableObject {
    @Published private(set) var bindings: [HotkeyAction: KeyCombo] = [:]
    @Published private(set) var notes: [HotkeyAction: ShortcutNote] = [:]
    @Published private(set) var recordingAction: HotkeyAction?
    /// Enabled macOS shortcuts (nil if they couldn't be read).
    private(set) var systemCombos: Set<KeyCombo>?

    init() { reload() }

    func reload() {
        let fresh = ShortcutRules.bindings { Prefs.hotkey(for: $0) }
        if fresh != bindings { bindings = fresh }
        systemCombos = SystemShortcuts.enabledCombos()
    }

    var hasCustomBindings: Bool {
        HotkeyAction.allCases.contains { bindings[$0] != $0.defaultCombo }
    }

    func record(_ combo: KeyCombo, for action: HotkeyAction) {
        let assignment = ShortcutRules.assign(combo, to: action, in: bindings)
        for other in assignment.displaced { Prefs.setHotkey(nil, for: other) }
        Prefs.setHotkey(combo, for: action)

        var newNotes: [HotkeyAction: ShortcutNote] = [:]
        if !assignment.displaced.isEmpty {
            newNotes[action] = .tookFrom(assignment.displaced)
            for other in assignment.displaced { newNotes[other] = .movedTo(action) }
            let names = assignment.displaced.map(\.title).joined(separator: ", ")
            announceForAccessibility("Removed from \(names)")
        }
        notes = newNotes
        reload()
    }

    func clear(_ action: HotkeyAction) {
        Prefs.setHotkey(nil, for: action)
        notes[action] = nil
        reload()
    }

    func reject(_ reason: ShortcutRejection, for action: HotkeyAction) {
        notes[action] = .rejected(reason)
    }

    func setRecording(_ recording: Bool, action: HotkeyAction) {
        if recording {
            recordingAction = action
            notes[action] = nil
        } else if recordingAction == action {
            recordingAction = nil
            if case .rejected = notes[action] { notes[action] = nil }
        }
    }

    func restoreDefaults() {
        Prefs.resetHotkeys()
        notes = [:]
        reload()
        announceForAccessibility("Shortcuts restored to defaults")
    }

    func messages(for action: HotkeyAction, failed: Set<HotkeyAction>) -> [ShortcutRowMessage] {
        let combo = bindings[action]
        return ShortcutRules.messages(
            combo: combo,
            note: notes[action],
            isRecording: recordingAction == action,
            registrationFailed: failed.contains(action),
            systemConflict: combo.flatMap { ShortcutRules.systemConflict(for: $0, enabledSystemCombos: systemCombos) }
        )
    }
}

/// Shortcuts: one recorder per action, with inline conflict and availability warnings.
struct ShortcutsSettingsView: View {
    @ObservedObject var hotkeys: HotkeyCenter
    @StateObject private var model = ShortcutsModel()
    @StateObject private var system = SystemScreenshotShortcuts()

    private var standardApplied: Bool { StandardShortcuts.isApplied(model.bindings) }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    if standardApplied {
                        Label {
                            Text("In Use")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    } else {
                        Button("Use These Shortcuts") { StandardShortcuts.apply(); model.reload() }
                            .disabled(system.state == .on)
                            .help(system.state == .on
                                  ? "Turn off the macOS Screenshot shortcuts first"
                                  : "Use \(StandardShortcuts.displayList) for GustyShot")
                    }
                } label: {
                    Text("Use \(StandardShortcuts.displayList)")
                    Text("Full screen, area and recording, like the built-in Screenshot tool.")
                }
                if system.state != .off {
                    LabeledContent {
                        Button("Open Keyboard Settings") { system.openKeyboardSettings() }
                            .help("Open System Settings › Keyboard")
                    } label: {
                        Label {
                            Text(system.state == .on ? "macOS is using these shortcuts" : "Check the macOS Screenshot shortcuts")
                        } icon: {
                            Image(systemName: system.state == .on ? "exclamationmark.triangle.fill" : "info.circle")
                                .foregroundStyle(system.state == .on ? Color.orange : Color.secondary)
                        }
                        Text("Turn them off in Keyboard Shortcuts › Screenshots.")
                    }
                }
            } header: {
                Text("Standard Shortcuts")
            }

            Section {
                ForEach(HotkeyAction.allCases) { action in
                    row(for: action)
                }
            } header: {
                Text("Global Shortcuts")
            } footer: {
                Text("These work from any app. GustyShot only learns when one of its own shortcuts is pressed — it can’t see anything else you type.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { model.restoreDefaults() }
                        .disabled(!model.hasCustomBindings)
                        .help("Use GustyShot’s original shortcuts")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.reload(); system.setMonitoring(true) }
        .onDisappear { system.setMonitoring(false) }
        .onReceive(NotificationCenter.default.publisher(for: .gustyHotkeysDidChange)) { _ in model.reload() }
    }

    @ViewBuilder
    private func row(for action: HotkeyAction) -> some View {
        let messages = model.messages(for: action, failed: hotkeys.failedActions)
        let combo = model.bindings[action]
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                HStack(spacing: 4) {
                    if hotkeys.failedActions.contains(action), combo != nil, model.recordingAction != action {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("Another app is using this shortcut")
                            .accessibilityLabel("Another app is using this shortcut")
                    }
                    ShortcutRecorder(
                        action: action,
                        combo: combo,
                        onRecord: { model.record($0, for: action) },
                        onClear: { model.clear(action) },
                        onReject: { model.reject($0, for: action) },
                        onRecordingChange: { model.setRecording($0, action: action) }
                    )
                    .frame(width: 150)
                    Button {
                        model.clear(action)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove Shortcut")
                    .accessibilityLabel("Remove \(action.title) shortcut")
                    .opacity(combo == nil ? 0 : 1)
                    .disabled(combo == nil)
                    .accessibilityHidden(combo == nil)
                }
            } label: {
                Label(action.title, systemImage: action.symbolName)
            }
            ForEach(messages) { message in
                InlineMessageView(message: message)
                    .padding(.leading, 28)
            }
        }
    }
}
