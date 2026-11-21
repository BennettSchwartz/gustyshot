import AppKit
import GustyCore
import SwiftUI

/// The capture toolbar, left to right: Close, the modes (screenshots, then recordings), the
/// microphone and camera toggles (record modes only), Options and the primary button.
struct CaptureToolbarView: View {
    @ObservedObject var model: CaptureToolbarModel

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 10) {
                closeButton
                modePicker
                if model.mode.isRecording {
                    toggleButton("Microphone", isOn: model.microphone, on: "mic.fill", off: "mic.slash") {
                        model.microphone.toggle()
                    }
                    toggleButton("Camera", isOn: model.camera, on: "video.fill", off: "video.slash") {
                        model.onCameraChange(!model.camera)
                    }
                }
                optionsMenu
                primaryButton
            }
        }
        .controlSize(.large)
        .padding(CaptureToolbarLayout.outerPadding)
        .fixedSize()
    }

    // MARK: Controls

    private var closeButton: some View {
        Button {
            model.onClose()
        } label: {
            Image(systemName: "xmark")
                .frame(width: CaptureToolbarView.iconSize, height: CaptureToolbarView.iconSize)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help("Close")
        .accessibilityLabel("Close")
    }

    /// The modes share one glass capsule, with a divider between the screenshot and recording groups.
    /// The buttons on it are plain, since glass never goes on glass.
    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(CaptureToolbarMode.screenshotModes, id: \.self) { mode in
                modeButton(mode)
            }
            Divider()
                .frame(height: 16)
                .padding(.horizontal, 4)
            ForEach(CaptureToolbarMode.recordModes, id: \.self) { mode in
                modeButton(mode)
            }
        }
        .padding(2)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func modeButton(_ mode: CaptureToolbarMode) -> some View {
        let isSelected = model.mode == mode
        return Button {
            model.onSelectMode(mode)
        } label: {
            Image(systemName: mode.symbolName)
                .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                .frame(width: 36, height: 26)
                .contentShape(Capsule())
        }
        .buttonStyle(ModeButtonStyle(isSelected: isSelected))
        .help(mode.title)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func toggleButton(_ title: String, isOn: Bool, on: String, off: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isOn ? on : off)
                .frame(width: CaptureToolbarView.iconSize, height: CaptureToolbarView.iconSize)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    private var optionsMenu: some View {
        Menu {
            Section("Timer") {
                ForEach(CaptureToolbarTimer.allCases, id: \.self) { choice in
                    Toggle(choice.title, isOn: timerBinding(choice))
                }
            }
            if model.mode.isRecording {
                Section("Recording") {
                    Toggle("System Audio", isOn: $model.systemAudio)
                    Toggle("Show Pointer", isOn: $model.showPointer)
                    Toggle("Highlight Clicks", isOn: $model.highlightClicks)
                }
            }
        } label: {
            Text("Options")
        }
        .menuStyle(.button)
        .menuIndicator(.visible)
        .buttonStyle(.glass)
        .fixedSize()
    }

    /// A checkmark item per timer choice; choosing the checked one again keeps it.
    private func timerBinding(_ choice: CaptureToolbarTimer) -> Binding<Bool> {
        Binding(
            get: { model.timer == choice },
            set: { isOn in
                if isOn { model.timer = choice }
            }
        )
    }

    private var primaryButton: some View {
        Button {
            model.onConfirm()
        } label: {
            if model.mode.isRecording {
                Label("Record", systemImage: "record.circle")
                    .padding(.horizontal, 2)
            } else {
                Text("Capture")
                    .padding(.horizontal, 2)
            }
        }
        .buttonStyle(.glassProminent)
        .tint(model.mode.isRecording ? Color.red : nil)
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canConfirm)
    }

    static let iconSize: CGFloat = 18

    /// Every SF Symbol the toolbar shows (checked by the tests).
    nonisolated static let symbolNames: [String] = ["xmark", "mic.fill", "mic.slash", "video.fill", "video.slash", "record.circle"]
        + CaptureToolbarMode.allCases.map(\.symbolName)
}

/// A mode on the toolbar's mode capsule: the selected one sits on a highlight.
private struct ModeButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .background {
                Capsule()
                    .fill(Color.primary.opacity(highlightOpacity(pressed: configuration.isPressed)))
            }
    }

    private func highlightOpacity(pressed: Bool) -> Double {
        if isSelected { return 0.16 }
        return pressed ? 0.1 : 0
    }
}

/// Hosts the toolbar inside an overlay view. Takes the first click, and reports size changes (the
/// record modes add controls) so the session can keep it centred.
final class CaptureToolbarHostingView: NSHostingView<CaptureToolbarView> {
    var onSizeChange: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeChange?()
    }
}
