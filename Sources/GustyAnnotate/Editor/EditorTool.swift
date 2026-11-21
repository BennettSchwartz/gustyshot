import Foundation

/// The editor's tools, in toolbar order.
enum EditorTool: String, CaseIterable {
    case select, arrow, line, rectangle, ellipse, pen, highlighter, text, step, redact, spotlight, crop

    var name: String {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .text: "Text"
        case .step: "Step"
        case .redact: "Redact"
        case .spotlight: "Spotlight"
        case .crop: "Crop"
        }
    }

    var symbolName: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .pen: "scribble.variable"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .step: "1.circle"
        case .redact: "checkerboard.rectangle"
        case .spotlight: "flashlight.on.fill"
        case .crop: "crop"
        }
    }

    /// Single-letter shortcut while the canvas has focus.
    var shortcut: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .line: "l"
        case .rectangle: "r"
        case .ellipse: "o"
        case .pen: "p"
        case .highlighter: "h"
        case .text: "t"
        case .step: "n"
        case .redact: "b"
        case .spotlight: "s"
        case .crop: "c"
        }
    }

    /// Tooltip, e.g. "Arrow (A) — drag to point at something".
    var help: String {
        let key = String(shortcut).uppercased()
        switch self {
        case .select: return "Select (\(key)) — click to select, drag to move; hold ⌘ to do this with any tool"
        case .arrow: return "Arrow (\(key)) — drag to draw; Shift snaps to 45°"
        case .line: return "Line (\(key)) — drag to draw; Shift snaps to 45°"
        case .rectangle: return "Rectangle (\(key)) — drag to draw; Shift makes a square"
        case .ellipse: return "Ellipse (\(key)) — drag to draw; Shift makes a circle"
        case .pen: return "Pen (\(key)) — draw freehand; Shift draws a straight line"
        case .highlighter: return "Highlighter (\(key)) — mark text; Shift draws a straight line"
        case .text: return "Text (\(key)) — click to type"
        case .step: return "Step (\(key)) — click to place the next number"
        case .redact: return "Redact (\(key)) — pixelate or blur an area"
        case .spotlight: return "Spotlight (\(key)) — dim everything except an area"
        case .crop: return "Crop (\(key)) — Return applies, Esc cancels"
        }
    }

    static func forShortcut(_ c: Character) -> EditorTool? {
        allCases.first { $0.shortcut == c }
    }

    static func forKind(_ kind: AnnotationKind) -> EditorTool {
        switch kind {
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .pen: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .step: .step
        case .pixelate, .blur: .redact
        case .spotlight: .spotlight
        }
    }

    /// The annotation kind this tool creates (`redactionKind` picks pixelate vs blur).
    func creationKind(redactionKind: AnnotationKind) -> AnnotationKind? {
        switch self {
        case .select, .crop: nil
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .pen: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .step: .step
        case .redact: redactionKind
        case .spotlight: .spotlight
        }
    }

    var defaultStyle: AnnotationStyle {
        let red = ColorSwatch.red.color
        switch self {
        case .highlighter: return AnnotationStyle(color: ColorSwatch.yellow.color, lineWidth: 18, filled: false, fontSize: 20)
        case .text: return AnnotationStyle(color: red, lineWidth: 4, filled: false, fontSize: 22)
        case .step: return AnnotationStyle(color: red, lineWidth: 4, filled: true, fontSize: 16)
        case .redact, .spotlight, .select, .crop: return AnnotationStyle(color: .black, lineWidth: 4, filled: true, fontSize: 20)
        default: return AnnotationStyle(color: red, lineWidth: 4, filled: false, fontSize: 20)
        }
    }

    /// Which style controls make sense for each annotation kind.
    static func controls(for kind: AnnotationKind) -> StyleControls {
        switch kind {
        case .arrow, .line, .pen: [.color, .lineWidth]
        case .rectangle, .ellipse: [.color, .lineWidth, .fill]
        case .highlighter: [.color, .lineWidth]
        case .text: [.color, .fontSize, .textBackground]
        case .step: [.color, .badgeSize]
        case .pixelate, .blur: [.redactionMode]
        case .spotlight: []
        }
    }

    static func lineWidthRange(for kind: AnnotationKind) -> ClosedRange<Double> {
        kind == .highlighter ? 6...48 : 1...20
    }

    static func fontSizeRange(for kind: AnnotationKind) -> ClosedRange<Double> {
        kind == .step ? 10...48 : 10...96
    }
}

struct StyleControls: OptionSet {
    let rawValue: Int
    static let color = StyleControls(rawValue: 1 << 0)
    static let lineWidth = StyleControls(rawValue: 1 << 1)
    static let fill = StyleControls(rawValue: 1 << 2)
    static let fontSize = StyleControls(rawValue: 1 << 3)
    static let textBackground = StyleControls(rawValue: 1 << 4)
    static let badgeSize = StyleControls(rawValue: 1 << 5)
    static let redactionMode = StyleControls(rawValue: 1 << 6)
}
