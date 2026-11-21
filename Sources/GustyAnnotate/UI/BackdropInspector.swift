import SwiftUI

/// Inspector for presenting the screenshot on a background. Changing any option switches the
/// backdrop on, so picking a gradient shows it straight away.
struct BackdropInspector: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Form {
            Section {
                Toggle("Show backdrop", isOn: binding(\.isEnabled, key: "enabled", enables: false))
            } footer: {
                Text("Frames the image on a background — handy for sharing.")
                    .foregroundStyle(.secondary)
            }

            Section("Background") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46, maximum: 64), spacing: 10)], spacing: 10) {
                    BackgroundSwatch(name: "None", isSelected: model.backdrop.fill == .none) {
                        model.updateBackdrop(key: "fill") { $0.fill = .none; $0.isEnabled = true }
                    } content: {
                        TransparentPreview()
                    }
                    ForEach(BackdropGradient.allCases) { preset in
                        BackgroundSwatch(name: preset.name, isSelected: model.backdrop.fill == .gradient(preset)) {
                            model.updateBackdrop(key: "fill") { $0.fill = .gradient(preset); $0.isEnabled = true }
                        } content: {
                            GradientPreview(preset: preset)
                        }
                    }
                }
                .padding(.vertical, 4)
                ColorPicker("Solid colour", selection: solidColor, supportsOpacity: false)
            }

            Section("Layout") {
                SliderRow(title: "Padding", value: binding(\.padding, key: "padding"), range: BackdropSettings.paddingRange)
                SliderRow(title: "Corner radius", value: binding(\.cornerRadius, key: "radius"), range: BackdropSettings.cornerRadiusRange)
                Toggle("Drop shadow", isOn: binding(\.shadow, key: "shadow"))
                Picker("Aspect ratio", selection: binding(\.aspect, key: "aspect")) {
                    ForEach(BackdropAspect.allCases) { aspect in
                        Text(aspect.displayName).tag(aspect).accessibilityLabel(aspect.accessibilityName)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                LabeledContent("Output size") {
                    Text(outputSize)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Button("Restore Defaults") {
                    model.updateBackdrop("Restore Backdrop Defaults", key: "reset") { settings in
                        let enabled = settings.isEnabled
                        settings = BackdropSettings()
                        settings.isEnabled = enabled
                    }
                }
                .help("Go back to the standard backdrop look")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 240)
    }

    private var outputSize: String {
        let size = model.outputPixelSize
        return "\(Int(size.width)) × \(Int(size.height)) px"
    }

    private var solidColor: Binding<Color> {
        Binding(
            get: {
                if case .solid(let c) = model.backdrop.fill { return Color(nsColor: c.nsColor) }
                return .white
            },
            set: { newValue in
                let c = RGBAColor(NSColor(newValue))
                model.updateBackdrop(key: "fill") { $0.fill = .solid(c.withAlpha(1)); $0.isEnabled = true }
            }
        )
    }

    private func binding<T: Equatable>(_ keyPath: WritableKeyPath<BackdropSettings, T>, key: String, enables: Bool = true) -> Binding<T> {
        Binding(
            get: { model.backdrop[keyPath: keyPath] },
            set: { newValue in
                model.updateBackdrop(key: key) { settings in
                    settings[keyPath: keyPath] = newValue
                    if enables { settings.isEnabled = true }
                }
            }
        )
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: $value, in: range, step: 1)
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .accessibilityValue("\(Int(value)) points")
                Text("\(Int(value))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            Text(title)
        }
    }
}

private struct BackgroundSwatch<Content: View>: View {
    let name: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            content()
                .frame(height: 40)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                )
                .padding(3)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct GradientPreview: View {
    let preset: BackdropGradient

    var body: some View {
        let radians = preset.angle * .pi / 180
        let dx = cos(radians) / 2, dy = sin(radians) / 2
        LinearGradient(
            colors: preset.colors.map { Color(nsColor: $0.nsColor) },
            startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
            endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
        )
        .overlay(
            RadialGradient(colors: [.white.opacity(preset.bloom), .clear], center: UnitPoint(x: 0.2, y: 0.08), startRadius: 0, endRadius: 60)
        )
    }
}

private struct TransparentPreview: View {
    var body: some View {
        Canvas { ctx, size in
            let tile: CGFloat = 6
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var y: CGFloat = 0
            var row = 0
            while y < size.height {
                var x: CGFloat = row % 2 == 0 ? 0 : tile
                while x < size.width {
                    ctx.fill(Path(CGRect(x: x, y: y, width: tile, height: tile)), with: .color(Color(white: 0.84)))
                    x += tile * 2
                }
                y += tile
                row += 1
            }
        }
        .overlay(
            Image(systemName: "circle.slash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        )
    }
}
