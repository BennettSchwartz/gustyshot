import AppKit
import GustyCore
import SwiftUI

/// The self-timer: a large Liquid Glass countdown in the middle of a screen.
@MainActor
public enum Countdown {
    /// Glass countdown on `screen`; returns false if cancelled with Esc.
    ///
    /// The panel doesn't activate GustyShot, so the app being captured keeps its menus and hover
    /// states, but it does take keyboard focus so Esc works. When the count reaches zero the panel is
    /// removed and the call waits briefly so it can't appear in the capture that follows.
    public static func run(seconds: Int, on screen: NSScreen) async -> Bool {
        guard seconds > 0 else { return true }
        let controller = CountdownController(seconds: seconds, screen: screen)
        return await withTaskCancellationHandler {
            await controller.run()
        } onCancel: {
            Task { @MainActor in controller.cancel() }
        }
    }
}

// MARK: - Model & view

@MainActor
final class CountdownModel: ObservableObject {
    @Published var remaining: Int
    /// Fraction of the ring still showing (1 → 0).
    @Published var ring: Double = 1

    init(total: Int) {
        self.remaining = total
    }
}

/// Pure helpers for the countdown ring and its VoiceOver text.
enum CountdownMath {
    /// Ring fraction to animate towards while `remaining` is displayed: it drains to the next second.
    static func ringTarget(remaining: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(max(Double(remaining - 1) / Double(total), 0), 1)
    }

    /// Ring fraction to show without animation (Reduce Motion): steps once per second.
    static func ringStep(remaining: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(max(Double(remaining) / Double(total), 0), 1)
    }

    static func spoken(remaining: Int) -> String {
        remaining == 1 ? "Capturing in 1 second" : "Capturing in \(remaining) seconds"
    }
}

struct CountdownView: View {
    @ObservedObject var model: CountdownModel
    let onCancel: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(.secondary.opacity(0.22), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: model.ring)
                        .stroke(.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(model.remaining)")
                        .font(.system(size: 68, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                        .foregroundStyle(.primary)
                }
                .padding(16)
                .frame(width: 168, height: 168)
                .glassEffect(.regular, in: .circle)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Self-timer")
                .accessibilityValue(CountdownMath.spoken(remaining: model.remaining))
                .accessibilityAddTraits(.updatesFrequently)

                Button(action: onCancel) {
                    Label("Cancel", systemImage: "xmark")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .help("Cancel the timer (Esc)")
            }
        }
        .padding(24)
    }
}

// MARK: - Panel

/// Key-capable, non-activating floating panel that reports Esc.
private final class CountdownPanel: FloatingPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: .zero, canBecomeKey: true, excludeFromCapture: true)
        level = .statusBar
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCode.escape {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: - Controller

@MainActor
final class CountdownController {
    private let seconds: Int
    private let screen: NSScreen
    private let model: CountdownModel
    private var panel: CountdownPanel?
    private var cancelled = false
    private var finished = false
    private var wake: CheckedContinuation<Void, Never>?
    private var wakeToken = 0

    init(seconds: Int, screen: NSScreen) {
        self.seconds = seconds
        self.screen = screen
        self.model = CountdownModel(total: seconds)
    }

    func run() async -> Bool {
        guard !cancelled else { return false }
        show()
        announceForAccessibility("\(CountdownMath.spoken(remaining: seconds)). Press Escape to cancel.")

        for remaining in stride(from: seconds, through: 1, by: -1) {
            guard !cancelled else { break }
            display(remaining)
            await pause(1)
        }

        let completed = !cancelled
        close()
        if completed {
            // Give the window server time to remove the panel before anything is captured.
            try? await Task.sleep(for: .milliseconds(150))
        }
        return completed
    }

    func cancel() {
        guard !finished else { return }
        cancelled = true
        resumeWake()
    }

    // MARK: Private

    private func show() {
        let panel = CountdownPanel()
        panel.onCancel = { [weak self] in self?.cancel() }
        panel.setSwiftUIContent(CountdownView(model: model, onCancel: { [weak self] in self?.cancel() }))
        panel.setAccessibilityLabel("Self-timer")
        let size = panel.frame.size
        let frame = screen.frame
        panel.setFrameOrigin(CGPoint(x: (frame.midX - size.width / 2).rounded(), y: (frame.midY - size.height / 2).rounded()))
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.duration(0.18)
            panel.animator().alphaValue = 1
        }
        self.panel = panel
    }

    private func display(_ remaining: Int) {
        let reduced = Motion.reduced
        if reduced {
            model.remaining = remaining
            model.ring = CountdownMath.ringStep(remaining: remaining, total: seconds)
        } else {
            withAnimation(.snappy(duration: 0.3)) {
                model.remaining = remaining
            }
            withAnimation(.linear(duration: 1)) {
                model.ring = CountdownMath.ringTarget(remaining: remaining, total: seconds)
            }
        }
        if Prefs.playSounds, let tick = NSSound(named: NSSound.Name("Tink"))?.copy() as? NSSound {
            tick.volume = 0.25
            tick.play()
        }
    }

    /// Sleeps for `seconds`, returning early if cancelled.
    private func pause(_ seconds: Double) async {
        wakeToken += 1
        let token = wakeToken
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if cancelled {
                continuation.resume()
                return
            }
            wake = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.wakeToken == token else { return }
                    self.resumeWake()
                }
            }
        }
    }

    private func resumeWake() {
        let continuation = wake
        wake = nil
        continuation?.resume()
    }

    private func close() {
        finished = true
        guard let panel else { return }
        self.panel = nil
        panel.onCancel = nil
        panel.orderOut(nil)
        panel.close()
    }
}
