import SwiftUI
import GustyCore

/// The floating Liquid Glass bar at the bottom of the canvas. It edits the selection's style, or
/// the current tool's style when nothing is selected; in crop mode it becomes the crop bar.
struct StyleBar: View {
    @ObservedObject var model: EditorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.isCropping {
                CropBar(model: model)
                    .transition(transition)
            } else if let subject = model.styleSubject {
                let controls = EditorTool.controls(for: subject.kind)
                if !controls.isEmpty {
                    StyleControlsBar(model: model, subject: subject, controls: controls)
                        .transition(transition)
                } else if subject.kind == .spotlight, !subject.isSelection {
                    HintBar(text: "Drag around what matters — everything else dims.")
                        .transition(transition)
                }
            }
        }
        .padding(4)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: identity)
    }

    private var identity: String {
        if model.isCropping { return "crop" }
        guard let s = model.styleSubject else { return "none" }
        return "\(s.kind.rawValue)-\(s.isSelection)"
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
    }
}

private struct StyleControlsBar: View {
    @ObservedObject var model: EditorModel
    let subject: StyleSubject
    let controls: StyleControls

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 12) {
                if controls.contains(.color) {
                    ColorSwatchRow(color: subject.style.color) { model.setColor($0) }
                }
                if controls.contains(.lineWidth) {
                    BarDivider()
                    ValueSlider(
                        symbol: "lineweight", label: "Line width", unit: "points",
                        value: subject.style.lineWidth, range: EditorTool.lineWidthRange(for: subject.kind)
                    ) { model.setLineWidth($0) }
                }
                if controls.contains(.fill) {
                    Toggle(isOn: Binding(get: { subject.style.filled }, set: { model.setFilled($0) })) {
                        Label("Fill", systemImage: subject.style.filled ? "square.fill" : "square")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(subject.style.filled ? "Filled — click for an outline" : "Outline — click to fill (a filled rectangle hides what's under it)")
                    .accessibilityLabel("Fill")
                }
                if controls.contains(.fontSize) || controls.contains(.badgeSize) {
                    BarDivider()
                    let isStep = controls.contains(.badgeSize)
                    ValueSlider(
                        symbol: isStep ? "number.circle" : "textformat.size", label: isStep ? "Step size" : "Font size",
                        unit: "points", value: subject.style.fontSize, range: EditorTool.fontSizeRange(for: subject.kind)
                    ) { model.setFontSize($0) }
                }
                if controls.contains(.textBackground) {
                    Toggle(isOn: Binding(get: { subject.style.filled }, set: { model.setFilled($0) })) {
                        Label("Background", systemImage: "character.textbox")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(subject.style.filled ? "Remove the text background" : "Put the text on a rounded background")
                    .accessibilityLabel("Text background")
                }
                if controls.contains(.redactionMode) {
                    Picker("Redaction", selection: Binding(get: { subject.kind }, set: { model.setRedactionKind($0) })) {
                        Label("Pixelate", systemImage: "checkerboard.rectangle").tag(AnnotationKind.pixelate)
                        Label("Blur", systemImage: "drop.fill").tag(AnnotationKind.blur)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Pixelate or blur the area (both permanently hide what's underneath)")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(subject.isSelection ? "\(subject.kind.displayName) style" : "\(EditorTool.forKind(subject.kind).name) tool style")
    }
}

private struct ColorSwatchRow: View {
    let color: RGBAColor
    let onSelect: (RGBAColor) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ColorSwatch.allCases) { swatch in
                let selected = swatch.color.isClose(to: color.withAlpha(1), tolerance: 0.02)
                Button {
                    onSelect(swatch.color)
                } label: {
                    Circle()
                        .fill(Color(nsColor: swatch.color.nsColor))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
                        .padding(3)
                        .overlay {
                            if selected {
                                Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(swatch.name)
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            ColorPicker(
                "Custom Colour",
                selection: Binding(
                    get: { Color(nsColor: color.nsColor) },
                    set: { onSelect(RGBAColor(NSColor($0))) }
                ),
                supportsOpacity: true
            )
            .labelsHidden()
            .help("Custom colour")
            .accessibilityLabel("Custom colour")
        }
    }
}

private struct ValueSlider: View {
    let symbol: String
    let label: String
    let unit: String
    let value: Double
    let range: ClosedRange<Double>
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { onChange($0.rounded()) }), in: range, step: 1)
                .controlSize(.small)
                .frame(width: 96)
                .accessibilityLabel(label)
                .accessibilityValue("\(Int(value)) \(unit)")
            Text("\(Int(value))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 20, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .help(label)
    }
}

private struct BarDivider: View {
    var body: some View {
        Divider().frame(height: 18)
    }
}

private struct HintBar: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
    }
}

private struct CropBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let scale = model.capture.scale
        let w = Int((model.cropDraft.width * scale).rounded())
        let h = Int((model.cropDraft.height * scale).rounded())
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Text("\(w) × \(h)")
                    .font(.callout)
                    .monospacedDigit()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityLabel("Crop size \(w) by \(h) pixels")
                Button("Reset") { model.resetCropDraft() }
                    .buttonStyle(.glass)
                    .help("Select the whole image")
                Button("Cancel") { model.cancelCrop() }
                    .buttonStyle(.glass)
                    .help("Leave without cropping (Esc)")
                Button("Apply") { model.applyCrop() }
                    .buttonStyle(.glassProminent)
                    .help("Crop to the frame (Return). You can undo this.")
            }
        }
    }
}
