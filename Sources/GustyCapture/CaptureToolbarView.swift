import AppKit
import GustyCore
import SwiftUI

/// The capture toolbar, left to right: Close, the modes (screenshots, then recordings), Options and
/// the primary button. Dragging it by its background moves it.
struct CaptureToolbarView: View {
    @ObservedObject var model: CaptureToolbarModel

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 10) {
                closeButton
                modePicker
                optionsButton
                primaryButton
            }
        }
        .controlSize(.large)
        .padding(CaptureToolbarLayout.outerPadding)
        .contentShape(Rectangle())
        .gesture(moveGesture)
        .fixedSize()
        .coordinateSpace(.named(CaptureToolbarView.coordinateSpace))
    }

    /// Drags that start on a control belong to it; the rest move the toolbar. Window coordinates stay
    /// put while the toolbar moves, so the translation is measured in them.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                let translation = CGSize(width: value.translation.width, height: -value.translation.height)
                model.onDrag(.changed(translation: translation))
            }
            .onEnded { _ in model.onDrag(.ended) }
    }

    /// The toolbar view's own coordinate space (its top-left corner is the origin).
    nonisolated static let coordinateSpace = "captureToolbar"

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

    /// Opens the Options menu (a standard `NSMenu` the session builds as it opens, so its device lists
    /// are current).
    private var optionsButton: some View {
        Button {
            model.onShowOptions()
        } label: {
            HStack(spacing: 4) {
                Text("Options")
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .fontWeight(.semibold)
            }
        }
        .buttonStyle(.glass)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(CaptureToolbarView.coordinateSpace))
        } action: { frame in
            model.optionsButtonFrame = frame
        }
        .accessibilityLabel("Options")
        .accessibilityHint("Opens a menu of capture settings.")
        .accessibilityAction(.showMenu) { model.onShowOptions() }
    }

    private var primaryButton: some View {
        Button {
            model.onConfirm()
        } label: {
            Text(model.mode.isRecording ? "Record" : "Capture")
                .padding(.horizontal, 2)
        }
        .buttonStyle(.glassProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canConfirm)
    }

    static let iconSize: CGFloat = 18

    /// Every SF Symbol the toolbar shows (checked by the tests).
    nonisolated static let symbolNames: [String] = ["xmark", "chevron.down", CameraCursor.symbolName]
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
