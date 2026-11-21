import CoreGraphics
import Foundation
import GustyCore

/// Live preview and help for the file-name template (Capture pane).
enum FileNamePreview {
    /// Example values used by the preview so every token shows something meaningful.
    static let sampleKind: CaptureKind = .window
    static let sampleAppName = "Finder"

    /// The full file name a capture taken at `date` would get, e.g. "GustyShot 2026-11-20 at 21.13.32.png".
    static func example(template: String, format: ImageFormat, date: Date) -> String {
        let base = FileNamer.baseName(template: template, date: date, kind: sampleKind, appName: sampleAppName)
        return base + "." + format.fileExtension
    }

    /// Short explanation for each supported token (falls back to the token itself).
    static func help(for token: String) -> String {
        switch token {
        case "{date}": "Date, e.g. 2026-11-20"
        case "{time}": "Time, e.g. 21.13.32"
        case "{kind}": "Type of capture, e.g. Area or Window"
        case "{app}": "App name for window captures (empty otherwise)"
        case "{timestamp}": "Seconds since 1970, e.g. 1795209212"
        default: token
        }
    }

    /// Brace-delimited words in `template` that aren't supported tokens, in order of appearance.
    static func unknownTokens(in template: String) -> [String] {
        var result: [String] = []
        var index = template.startIndex
        while let open = template[index...].firstIndex(of: "{") {
            guard let close = template[open...].firstIndex(of: "}") else { break }
            // A nested "{" means the first brace was literal text; restart from the inner one.
            if let nested = template[template.index(after: open)..<close].firstIndex(of: "{") {
                index = nested
                continue
            }
            let candidate = String(template[open...close])
            if !FileNamer.tokens.contains(candidate), !result.contains(candidate) { result.append(candidate) }
            index = template.index(after: close)
        }
        return result
    }

    /// Appends `token` to `template`, separated by a space unless the template is empty or already
    /// ends with whitespace or a separator.
    static func inserting(_ token: String, into template: String) -> String {
        guard let last = template.last else { return token }
        let separators: Set<Character> = [" ", "-", "_", ".", "(", "["]
        return separators.contains(last) ? template + token : template + " " + token
    }
}

/// Small, pure display helpers shared by the settings panes.
enum SettingsFormat {
    static let selfTimerChoices = [3, 5, 10]
    static let frameRateChoices = [24, 30, 60]
    /// 0 means "keep forever".
    static let retentionChoices = [7, 30, 90, 0]
    static let autoCloseRange: ClosedRange<Double> = 5...60
    static let qualityRange: ClosedRange<Double> = 0.3...1.0

    /// `choices`, plus `current` (sorted in) when it isn't one of them, so a picker always shows the
    /// stored value even if it was set elsewhere.
    static func options(_ choices: [Int], including current: Int) -> [Int] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }

    /// Like `options(_:including:)` but keeps 0 ("Forever") last.
    static func retentionOptions(including current: Int) -> [Int] {
        guard !retentionChoices.contains(current), current > 0 else { return retentionChoices }
        return retentionChoices.filter { $0 > 0 }.appending(current).sorted() + [0]
    }

    static func retentionLabel(_ days: Int) -> String {
        switch days {
        case ...0: "Forever"
        case 1: "1 day"
        default: "\(days) days"
        }
    }

    static func seconds(_ value: Double, spoken: Bool = false) -> String {
        let n = Int(value.rounded())
        if spoken { return n == 1 ? "1 second" : "\(n) seconds" }
        return "\(n) s"
    }

    static func framesPerSecond(_ fps: Int) -> String { "\(fps) fps" }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func formatDescription(_ format: ImageFormat) -> String {
        switch format {
        case .png: "Lossless, keeps transparency. Largest files."
        case .jpeg: "Smaller files, no transparency. Good for photos."
        case .heic: "Smallest files with high quality, keeps transparency."
        }
    }

    /// A footnote when the General pane's capture options and thumbnail leave the capture nowhere obvious.
    static func afterCaptureNote(showThumbnail: Bool, copy: Bool, save: Bool, openEditor: Bool, historyEnabled: Bool) -> String? {
        guard !showThumbnail, !copy, !save, !openEditor else { return nil }
        return historyEnabled
            ? "With these options and the thumbnail off, captures only appear in Capture History."
            : "With these options, the thumbnail and history all off, captures aren’t kept anywhere."
    }

    static func captureCount(_ n: Int) -> String {
        switch n {
        case 0: "No captures"
        case 1: "1 capture"
        default: "\(n) captures"
        }
    }

    /// The custom save folder couldn't be reached and saving fell back to the default.
    static func saveFolderFellBack(isCustom: Bool, current: URL, defaultFolder: URL) -> Bool {
        isCustom && current.standardizedFileURL.path == defaultFolder.standardizedFileURL.path
    }
}

private extension Array {
    func appending(_ element: Element) -> [Element] { self + [element] }
}

/// What the running build's entitlements say about network access.
enum NetworkStatus: Equatable, Sendable {
    /// Sandboxed with no network entitlement — macOS blocks every connection.
    case blockedBySandbox
    /// A development build running outside the sandbox.
    case notSandboxed
    /// Sandboxed but holding a network entitlement (should never ship).
    case allowed

    static func evaluate(sandboxed: Bool, networkClient: Bool, networkServer: Bool) -> NetworkStatus {
        guard sandboxed else { return .notSandboxed }
        return networkClient || networkServer ? .allowed : .blockedBySandbox
    }
}

/// An inline note under a shortcut row.
struct ShortcutRowMessage: Identifiable, Equatable, Sendable {
    enum Style: Equatable, Sendable { case info, warning }
    enum Kind: Equatable, Sendable { case rejected, moved, failed, systemScreenshot, systemOther, recording }

    var kind: Kind
    var style: Style
    var text: String
    var id: Kind { kind }

    var symbolName: String {
        style == .warning ? "exclamationmark.triangle.fill" : "info.circle"
    }
}

/// Transient feedback attached to one shortcut row after an edit.
enum ShortcutNote: Equatable, Sendable {
    case rejected(ShortcutRejection)
    /// This action took the combo from these actions.
    case tookFrom([HotkeyAction])
    /// This action's combo was given to another action.
    case movedTo(HotkeyAction)
}

extension ShortcutRules {
    /// Everything to say under a shortcut row, most important first.
    static func messages(
        combo: KeyCombo?, note: ShortcutNote?, isRecording: Bool, registrationFailed: Bool,
        systemConflict: SystemShortcutConflict?
    ) -> [ShortcutRowMessage] {
        var out: [ShortcutRowMessage] = []
        if isRecording {
            out.append(.init(kind: .recording, style: .info, text: "Type the new shortcut. Esc cancels, Delete removes it."))
        }
        switch note {
        case .rejected(let reason):
            out.append(.init(kind: .rejected, style: .warning, text: reason.message))
        case .tookFrom(let others) where !others.isEmpty:
            let names = others.map { "“\($0.title)”" }.joined(separator: ", ")
            out.append(.init(kind: .moved, style: .info, text: "Removed from \(names)."))
        case .movedTo(let other):
            out.append(.init(kind: .moved, style: .info, text: "Shortcut moved to “\(other.title)”."))
        default:
            break
        }
        if let combo, registrationFailed, !isRecording {
            out.append(.init(kind: .failed, style: .warning, text: "Another app is using \(combo.displayString). Choose a different shortcut."))
        }
        if let combo, let conflict = systemConflict, !isRecording {
            switch conflict {
            case .screenshot:
                out.append(.init(
                    kind: .systemScreenshot, style: .warning,
                    text: "macOS Screenshot also uses \(combo.displayString). To use it here, turn it off in System Settings › Keyboard › Keyboard Shortcuts › Screenshots."
                ))
            case .other:
                out.append(.init(
                    kind: .systemOther, style: .warning,
                    text: "macOS also uses \(combo.displayString). You can change it in System Settings › Keyboard › Keyboard Shortcuts."
                ))
            }
        }
        return out
    }
}

/// Window geometry for the Settings window: fixed width, height fitted to the selected pane.
enum SettingsLayout {
    static let contentWidth: CGFloat = 560
    static let minContentHeight: CGFloat = 160

    /// New window frame for a pane whose content ideally needs `idealContentHeight` points.
    /// Keeps the top edge (title bar) where it is, never grows taller than `visibleFrame`, and
    /// nudges the window back on screen if needed.
    static func windowFrame(
        current: CGRect, frameWidth: CGFloat, chromeHeight: CGFloat, idealContentHeight: CGFloat, visibleFrame: CGRect?
    ) -> CGRect {
        var height = max(idealContentHeight.rounded(.up), minContentHeight) + chromeHeight
        if let visible = visibleFrame { height = min(height, visible.height) }
        var frame = CGRect(x: current.minX, y: current.maxY - height, width: frameWidth, height: height)
        if let visible = visibleFrame {
            if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
        }
        return frame.integral
    }

    static func isNearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
}
