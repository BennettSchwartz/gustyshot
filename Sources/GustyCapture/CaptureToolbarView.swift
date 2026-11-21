import AppKit
import GustyCore
import SwiftUI

/// The capture toolbar, left to right: Close, the modes (screenshots, then recordings), the
/// microphone, system audio and camera toggles (record modes only), Options and the primary button.
/// Dragging it by its background moves it.
struct CaptureToolbarView: View {
    @ObservedObject var model: CaptureToolbarModel

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 12) {
                closeButton
                modePicker
                if model.mode.isRecording {
                    inputPicker
                }
                optionsButton
                primaryButton
            }
        }
        .controlSize(.extraLarge)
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
            divider
            ForEach(CaptureToolbarMode.recordModes, id: \.self) { mode in
                modeButton(mode)
            }
        }
        .padding(CaptureToolbarView.capsulePadding)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var divider: some View {
        Divider()
            .frame(height: 20)
            .padding(.horizontal, 4)
    }

    private func modeButton(_ mode: CaptureToolbarMode) -> some View {
        let isSelected = model.mode == mode
        return Button {
            model.onSelectMode(mode)
        } label: {
            Image(systemName: mode.symbolName)
                .font(.system(size: CaptureToolbarView.symbolSize, weight: isSelected ? .semibold : .regular))
                .frame(width: CaptureToolbarView.segmentSize.width, height: CaptureToolbarView.segmentSize.height)
                .contentShape(Capsule())
        }
        .buttonStyle(SegmentButtonStyle(isSelected: isSelected))
        .help(mode.title)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The microphone, system audio and camera share one glass capsule, like the modes. Each is a
    /// toggle; the microphone and the camera add a chevron that opens their menu of devices.
    private var inputPicker: some View {
        HStack(spacing: 2) {
            ForEach(Array(CaptureToolbarInput.allCases.enumerated()), id: \.element) { index, input in
                if index > 0 { divider }
                inputControl(input)
            }
        }
        .padding(CaptureToolbarView.capsulePadding)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func inputControl(_ input: CaptureToolbarInput) -> some View {
        HStack(spacing: 0) {
            inputToggle(input)
            if let menu = input.menu {
                menuChevron(menu, for: input)
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(CaptureToolbarView.coordinateSpace))
        } action: { frame in
            if let menu = input.menu { model.menuButtonFrames[menu] = frame }
        }
    }

    /// Without a connected device the toggle dims and won't turn on (one that's on can still be turned
    /// off), and its tooltip says why.
    private func inputToggle(_ input: CaptureToolbarInput) -> some View {
        let isOn = model.isOn(input)
        let isAvailable = model.isAvailable(input)
        return Button {
            model.onToggle(input)
        } label: {
            Image(systemName: input.symbolName(isOn: isOn))
                .font(.system(size: CaptureToolbarView.symbolSize, weight: isOn ? .semibold : .regular))
                .frame(width: CaptureToolbarView.segmentSize.width, height: CaptureToolbarView.segmentSize.height)
                .contentShape(Capsule())
        }
        .buttonStyle(SegmentButtonStyle(isSelected: isOn, isDimmed: !isAvailable))
        .disabled(!isAvailable && !isOn)
        .help(isAvailable ? input.title : input.unavailableHelp ?? input.title)
        .accessibilityLabel(input.title)
        .accessibilityValue(Self.spokenState(isOn: isOn, unavailable: isAvailable ? nil : input.unavailableHelp))
        .accessibilityAddTraits(.isToggle)
    }

    private func menuChevron(_ menu: CaptureToolbarMenuKind, for input: CaptureToolbarInput) -> some View {
        Button {
            model.onShowMenu(menu)
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 20, height: CaptureToolbarView.segmentSize.height)
                .contentShape(Capsule())
        }
        .buttonStyle(SegmentButtonStyle(isSelected: false))
        .help("\(input.title) Options")
        .accessibilityLabel("\(input.title) Options")
        .accessibilityHint(input == .camera ? "Opens a menu of cameras and bubble settings." : "Opens a menu of microphones.")
        .accessibilityAction(.showMenu) { model.onShowMenu(menu) }
    }

    /// Opens the Options menu (a standard `NSMenu` the session builds as it opens).
    private var optionsButton: some View {
        Button {
            model.onShowMenu(.options)
        } label: {
            HStack(spacing: 5) {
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
            model.menuButtonFrames[.options] = frame
        }
        .accessibilityLabel("Options")
        .accessibilityHint("Opens a menu of capture settings.")
        .accessibilityAction(.showMenu) { model.onShowMenu(.options) }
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

    /// What VoiceOver reads as an input toggle's value, such as "On, no microphone".
    nonisolated static func spokenState(isOn: Bool, unavailable: String?) -> String {
        let state = isOn ? "On" : "Off"
        guard isOn, let unavailable else { return state }
        return "\(state), \(unavailable.lowercased())"
    }

    static let iconSize: CGFloat = 20
    /// A button on one of the glass capsules.
    static let segmentSize = CGSize(width: 44, height: 34)
    static let symbolSize: CGFloat = 18
    static let capsulePadding: CGFloat = 3

    /// Every SF Symbol the toolbar shows (checked by the tests).
    nonisolated static let symbolNames: [String] = ["xmark", "chevron.down", CameraCursor.symbolName]
        + CaptureToolbarMode.allCases.map(\.symbolName)
        + CaptureToolbarInput.allCases.flatMap { [$0.symbolName(isOn: true), $0.symbolName(isOn: false)] }
}

/// A button on one of the toolbar's glass capsules: a selected mode or an input that's on sits on a
/// highlight. A disabled one, or an input without a device, is dimmed.
private struct SegmentButtonStyle: ButtonStyle {
    let isSelected: Bool
    var isDimmed = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .opacity(isEnabled && !isDimmed ? 1 : 0.4)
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
/// record modes add the input toggles) so the session can keep it centred.
final class CaptureToolbarHostingView: NSHostingView<CaptureToolbarView> {
    var onSizeChange: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeChange?()
    }
}
