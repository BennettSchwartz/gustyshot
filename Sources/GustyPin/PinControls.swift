import AppKit
import GustyCore
import SwiftUI

/// Buttons in a pin's hover cluster (also exposed as VoiceOver custom actions).
enum PinAction: CaseIterable, Identifiable {
    case close
    case copy
    case annotate
    case toggleLock

    var id: Self { self }

    func title(locked: Bool) -> String {
        switch self {
        case .close: "Close"
        case .copy: "Copy"
        case .annotate: "Annotate"
        case .toggleLock: locked ? "Unlock Position" : "Lock Position"
        }
    }

    func symbol(locked: Bool) -> String {
        switch self {
        case .close: "xmark"
        case .copy: "doc.on.doc"
        case .annotate: "pencil.tip.crop.circle"
        case .toggleLock: locked ? "lock.fill" : "lock.open"
        }
    }

    func help(locked: Bool) -> String {
        switch self {
        case .close: "Close this pin (⌘W)"
        case .copy: "Copy the image (⌘C)"
        case .annotate: "Open in the annotation editor"
        case .toggleLock: locked ? "Allow this pin to be moved" : "Keep this pin from being moved"
        }
    }
}

@MainActor
final class PinModel: ObservableObject {
    @Published var isHovered = false
    @Published var isLocked = false
    @Published var zoom: CGFloat = 1
    /// Briefly true after a zoom change so the percentage shows even without hovering.
    @Published var isZoomFeedbackVisible = false
    /// Whether the pin is large enough to show the control cluster / the zoom badge.
    @Published var controlsFit = true
    @Published var badgeFits = true

    var showsControls: Bool { isHovered && controlsFit }
    var showsBadge: Bool { (isHovered || isZoomFeedbackVisible) && badgeFits }
}

/// Glass control cluster shown in the pin's top-leading corner on hover.
struct PinControlsView: View {
    @ObservedObject var model: PinModel
    let perform: (PinAction) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(PinAction.allCases) { action in
                    Button {
                        perform(action)
                    } label: {
                        Image(systemName: action.symbol(locked: model.isLocked))
                            .font(.system(size: 11, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help(action.help(locked: model.isLocked))
                    .accessibilityLabel(action.title(locked: model.isLocked))
                }
            }
        }
        .padding(2)
        .opacity(model.showsControls ? 1 : 0)
        .allowsHitTesting(model.showsControls)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.showsControls)
    }
}

/// The zoom percentage, shown in the bottom-trailing corner while hovering or zooming.
struct PinZoomBadge: View {
    @ObservedObject var model: PinModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(PinGeometry.percentString(model.zoom))
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .frame(minWidth: 34)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .glassEffect(.regular, in: .capsule)
            .padding(2)
            .opacity(model.showsBadge ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.showsBadge)
            .accessibilityHidden(true)
    }
}

/// Hosting view that takes the first click, so the cluster works before the pin is key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Hosting view that never receives the pointer (purely informational overlays).
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
