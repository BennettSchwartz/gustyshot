import AppKit
import GustyCore
import SwiftUI

/// State shown by the scrolling-capture panel.
@MainActor
final class ScrollCaptureModel: ObservableObject {
    enum Status: Equatable {
        /// Waiting for the first frame.
        case starting
        case capturing
        /// The user scrolled up past the last captured frame.
        case scrolledBack
        /// Several frames in a row couldn't be matched (usually: scrolled too fast).
        case lostTrack
        /// Frame grabbing stopped after repeated errors; Done keeps what was captured.
        case stopped
        /// The display's resolution, scaling or arrangement changed, so frames can't line up any
        /// more; grabbing stopped and Done keeps what was captured.
        case displayChanged
        case finishing
    }

    @Published var status: Status = .starting
    @Published var preview: NSImage?
    /// True when the preview shows only the bottom of a taller result.
    @Published var previewIsCropped = false
    @Published var pixelHeight = 0
    @Published var hasFrames = false

    var onCancel: () -> Void = {}
    var onDone: () -> Void = {}

    struct Hint: Equatable {
        var text: String
        var symbol: String
        var isWarning: Bool
    }

    var hint: Hint {
        switch status {
        case .starting, .capturing:
            Hint(text: "Scroll down inside the outlined area.", symbol: "arrow.down", isWarning: false)
        case .scrolledBack:
            Hint(text: "Scroll down to keep capturing.", symbol: "arrow.down.circle", isWarning: true)
        case .lostTrack:
            Hint(text: "Too fast. Scroll back up a little.", symbol: "tortoise", isWarning: true)
        case .stopped:
            Hint(text: "Capturing stopped. Click Done to keep it.", symbol: "exclamationmark.triangle", isWarning: true)
        case .displayChanged:
            Hint(text: "The display changed. Click Done to keep what was captured.", symbol: "display", isWarning: true)
        case .finishing:
            Hint(text: "Finishing…", symbol: "hourglass", isWarning: false)
        }
    }

    var canFinish: Bool { hasFrames && status != .finishing }
}

/// The floating Liquid Glass panel beside the region: title, instruction, a live preview of the
/// stitched result (pinned to its newest, bottom end), the captured height, Cancel and Done.
struct ScrollCapturePanelView: View {
    @ObservedObject var model: ScrollCaptureModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let contentWidth: CGFloat = 196
    static let previewHeight: CGFloat = 300
    static let cornerRadius: CGFloat = 26
    static let padding: CGFloat = 16
    /// Concentric with the panel: outer radius minus padding.
    static var innerRadius: CGFloat { cornerRadius - padding }

    /// One glass shape: the controls inside it use non-glass styles (no glass on glass).
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            hintLabel
            PreviewWell(model: model)
                .frame(width: Self.contentWidth, height: Self.previewHeight)
            heightReadout
            buttons
        }
        .frame(width: Self.contentWidth)
        .padding(Self.padding)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .padding(12)   // room for the glass shadow inside the borderless panel
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scrolling Capture")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: CaptureKind.scrolling.symbolName)
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Scroll Slowly")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// Warnings colour only the icon; the text stays a semantic label colour so it keeps its
    /// contrast on glass over any content (and follows Increase Contrast).
    private var hintLabel: some View {
        let hint = model.hint
        return Label {
            Text(hint.text)
                .foregroundStyle(hint.isWarning ? HierarchicalShapeStyle.primary : .secondary)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: hint.symbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hint.isWarning ? Color.orange : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .font(.callout)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hint)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var heightReadout: some View {
        HStack {
            Text("Height")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                Text(model.pixelHeight, format: .number)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("px")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Captured height")
        .accessibilityValue("\(model.pixelHeight.formatted()) pixels")
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(action: model.onCancel) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .help("Discard this scrolling capture (Esc)")

            Button(action: model.onDone) {
                Text("Done").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canFinish)
            .help("Finish and keep the stitched image (Return)")
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}

/// The preview: an opaque well (no glass on content) showing the newest end of the stitched image.
private struct PreviewWell: View {
    @ObservedObject var model: ScrollCaptureModel

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ScrollCapturePanelView.innerRadius, style: .continuous)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            shape.fill(Color(nsColor: .textBackgroundColor))
            if let preview = model.preview {
                Image(nsImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                if model.previewIsCropped {
                    // A soft edge at the top says "there's more above".
                    LinearGradient(
                        colors: [Color(nsColor: .textBackgroundColor), Color(nsColor: .textBackgroundColor).opacity(0)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 28)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                }
            } else {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the first frame")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the stitched capture")
        .accessibilityValue(model.preview == nil
            ? "Waiting for the first frame"
            : "\(model.pixelHeight.formatted()) pixels tall, showing the most recent part")
        .accessibilityAddTraits(.isImage)
    }
}

/// The key-capable panel hosting the controls; Esc cancels even if focus is elsewhere in it.
final class ScrollControlPanel: FloatingPanel {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
