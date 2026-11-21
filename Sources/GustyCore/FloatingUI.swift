import AppKit
import SwiftUI

/// A borderless, non-activating, transparent panel that floats above normal windows on every
/// Space (including full-screen apps). Base class for HUDs, Quick Access, recording controls, etc.
///
/// Draw Liquid Glass *inside* it (SwiftUI `.glassEffect(...)` or `NSGlassEffectView`); the panel
/// itself is clear and shadowless so the glass material provides depth.
open class FloatingPanel: NSPanel {
    private let allowsKey: Bool

    public init(contentRect: NSRect, canBecomeKey: Bool = false, excludeFromCapture: Bool = true) {
        self.allowsKey = canBecomeKey
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        if excludeFromCapture {
            MainActor.assumeIsolated { CaptureExclusion.exclude(self) }
        }
    }

    open override var canBecomeKey: Bool { allowsKey }
    open override var canBecomeMain: Bool { false }

    /// Hosts a SwiftUI view, sizing the panel to fit it. Buttons in it respond to the first
    /// click, even though the non-activating panel never becomes key first.
    public func setSwiftUIContent<Content: View>(_ view: Content) {
        let hosting = FloatingHostingView(rootView: view)
        hosting.sizingOptions = [.intrinsicContentSize]
        contentView = hosting
        setContentSize(hosting.fittingSize)
    }
}

/// `NSHostingView` that accepts the first mouse click, so glass buttons in a non-activating
/// panel act on the first click instead of only activating the window.
final class FloatingHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A brief, non-interactive confirmation bubble ("Copied", "Saved to Pictures") drawn in Liquid
/// Glass near the bottom of the active screen. Also announced to VoiceOver.
@MainActor
public enum Toast {
    private static var panel: FloatingPanel?
    private static var hideWork: DispatchWorkItem?
    /// Incremented by every `show`, so a fade-out that began for an earlier toast never hides a
    /// newer one shown while it was fading.
    private static var generation = 0
    /// The message of the toast on screen (nil once it starts fading out).
    private static var currentMessage: String?

    public static func show(_ message: String, symbol: String? = nil, duration: TimeInterval = 1.8, on screen: NSScreen? = nil) {
        hideWork?.cancel()
        generation += 1
        let shown = generation
        currentMessage = message
        let panel = self.panel ?? FloatingPanel(contentRect: .zero)
        self.panel = panel
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.setSwiftUIContent(ToastView(message: message, symbol: symbol))

        let target = (screen ?? NSScreen.underMouse).visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: target.midX - size.width / 2, y: target.minY + target.height * 0.12))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.duration(0.18)
            panel.animator().alphaValue = 1
        }
        announceForAccessibility(message)

        let work = DispatchWorkItem {
            MainActor.assumeIsolated { fadeOut(generation: shown) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Hides the toast early if it is still showing `message` — e.g. a progress message once the
    /// work has finished without a result toast. A newer toast is left alone.
    public static func dismiss(_ message: String) {
        guard currentMessage == message else { return }
        hideWork?.cancel()
        hideWork = nil
        fadeOut(generation: generation)
    }

    private static func fadeOut(generation faded: Int) {
        guard let panel, faded == generation else { return }
        currentMessage = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.duration(0.25)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                // Another toast may have been shown during the fade; it reuses this panel.
                guard faded == generation else { return }
                panel.orderOut(nil)
            }
        })
    }

    /// Shows an error with a warning symbol and the system alert sound.
    public static func showError(_ error: Error) {
        Sounds.playError()
        show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3.5)
    }
}

private struct ToastView: View {
    let message: String
    let symbol: String?

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
            }
            Text(message)
                .font(.headline)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
        .padding(16)
    }
}
