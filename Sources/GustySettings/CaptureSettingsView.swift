import AppKit
import GustyCore
import SwiftUI

/// The save folder shown in the Capture pane.
@MainActor
final class SaveFolderModel: ObservableObject {
    @Published private(set) var displayPath = ""
    @Published private(set) var fullPath = ""
    @Published private(set) var isCustom = false
    /// A custom folder is set but unreachable, so captures go to the default folder.
    @Published private(set) var fellBack = false

    func refresh() {
        let folder = SaveLocation.currentFolder()
        displayPath = SaveLocation.displayPath(folder)
        fullPath = folder.path
        isCustom = SaveLocation.isCustom
        fellBack = SettingsFormat.saveFolderFellBack(isCustom: isCustom, current: folder, defaultFolder: SaveLocation.defaultFolder)
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose where GustyShot saves screenshots and recordings."
        panel.directoryURL = SaveLocation.currentFolder()

        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel?.url else { return }
                self?.apply(url)
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func apply(_ url: URL) {
        do {
            try SaveLocation.setCustomFolder(url)
            refresh()
            announceForAccessibility("Captures will be saved to \(url.lastPathComponent)")
        } catch {
            Toast.showError(GustyError.failed("Couldn’t use that folder. \(error.localizedDescription)"))
        }
    }

    func showInFinder() {
        let folder = SaveLocation.currentFolder()
        if !NSWorkspace.shared.open(folder) {
            Toast.showError(GustyError.failed("Couldn’t open \(SaveLocation.displayPath(folder)) in Finder."))
        }
    }

    func useDefault() {
        SaveLocation.resetToDefault()
        refresh()
        announceForAccessibility("Captures will be saved to the default folder")
    }
}

/// Capture: saving (folder, format, file names) and screenshot options.
struct CaptureSettingsView: View {
    @StateObject private var folder = SaveFolderModel()

    @AppStorage(Prefs.Key.imageFormat) private var format: ImageFormat = .png
    @AppStorage(Prefs.Key.jpegQuality) private var quality = 0.9
    @AppStorage(Prefs.Key.fileNameTemplate) private var template = FileNamer.defaultTemplate

    @AppStorage(Prefs.Key.includeWindowShadow) private var includeWindowShadow = true
    @AppStorage(Prefs.Key.showCursorInScreenshots) private var showCursor = false
    @AppStorage(Prefs.Key.hideDesktopIcons) private var hideDesktopIcons = false
    @AppStorage(Prefs.Key.showMagnifier) private var showMagnifier = false
    @AppStorage(Prefs.Key.downscaleRetina) private var downscaleRetina = false
    @AppStorage(Prefs.Key.selfTimerSeconds) private var selfTimerSeconds = 5

    var body: some View {
        Form {
            savingSection
            fileNameSection
            screenshotsSection
        }
        .formStyle(.grouped)
        .onAppear { folder.refresh() }
    }

    // MARK: Saving

    private var savingSection: some View {
        Section {
            LabeledContent("Location") {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(folder.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .help(folder.fullPath)
            }
            .accessibilityElement(children: .combine)

            if folder.fellBack {
                Label("The folder you chose isn’t available, so captures are saved here for now.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
            }

            HStack(spacing: 8) {
                Spacer()
                if folder.isCustom {
                    Button("Use Default") { folder.useDefault() }
                        .help("Save to \(SaveLocation.displayPath(SaveLocation.defaultFolder)) again")
                }
                Button("Show in Finder") { folder.showInFinder() }
                    .help("Open the save folder in Finder")
                Button("Choose…") { folder.choose() }
                    .help("Pick a different folder for captures")
            }

            Picker("Format", selection: $format) {
                ForEach(ImageFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .help(SettingsFormat.formatDescription(format))

            if format != .png {
                LabeledContent("Quality") {
                    HStack(spacing: 10) {
                        Slider(value: $quality, in: SettingsFormat.qualityRange, step: 0.05)
                            .labelsHidden()
                            .frame(maxWidth: 220)
                            .accessibilityLabel("Quality")
                            .accessibilityValue(SettingsFormat.percent(quality))
                        Text(SettingsFormat.percent(quality))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 40, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }
                .help("Higher quality means larger files")
            }
        } header: {
            Text("Saving")
        } footer: {
            Text(SettingsFormat.formatDescription(format))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: File names

    private var fileNameSection: some View {
        Section {
            HStack(spacing: 6) {
                TextField("File name", text: $template, prompt: Text(FileNamer.defaultTemplate))
                    .help("Template for new file names. Use the tokens below.")
                if template != FileNamer.defaultTemplate {
                    Button {
                        template = FileNamer.defaultTemplate
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Use Default Name")
                    .help("Use the default file name")
                }
            }

            LabeledContent("Insert") {
                HStack(spacing: 4) {
                    ForEach(FileNamer.tokens, id: \.self) { token in
                        Button(token) {
                            template = FileNamePreview.inserting(token, into: template)
                        }
                        .controlSize(.small)
                        .help(FileNamePreview.help(for: token))
                        .accessibilityLabel("Insert \(token)")
                        .accessibilityHint(FileNamePreview.help(for: token))
                    }
                }
            }

            LabeledContent("Example") {
                Text(FileNamePreview.example(template: template, format: format, date: Date()))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("File Name")
        } footer: {
            let unknown = FileNamePreview.unknownTokens(in: template)
            if !unknown.isEmpty {
                Label("\(unknown.joined(separator: ", ")) isn’t a token and will appear as typed.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
            } else {
                Text("{app} is filled in for window captures. Characters like / and : are replaced with -.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Screenshots

    private var screenshotsSection: some View {
        Section {
            Toggle("Include window shadow", isOn: $includeWindowShadow)
                .help("Keep the soft shadow around captured windows")
            Toggle("Show cursor", isOn: $showCursor)
                .help("Include the pointer in screenshots")
            Toggle("Hide desktop icons", isOn: $hideDesktopIcons)
                .help("Leave Finder’s desktop icons out of screenshots and recordings")
            Toggle("Show magnifier while selecting", isOn: $showMagnifier)
                .help("A zoomed view under the pointer for pixel-precise selections")
            Toggle(isOn: $downscaleRetina) {
                Text("Save Retina captures at 1x")
                Text("Halves the pixel size of captures from Retina displays.")
            }
            Picker("Self-timer", selection: $selfTimerSeconds) {
                ForEach(SettingsFormat.options(SettingsFormat.selfTimerChoices, including: selfTimerSeconds), id: \.self) { seconds in
                    Text(SettingsFormat.seconds(Double(seconds))).tag(seconds)
                }
            }
            .help("Countdown before Capture Full Screen with Timer")
        } header: {
            Text("Screenshots")
        }
    }
}
