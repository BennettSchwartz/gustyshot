import AppKit
import GustyCore
import SwiftUI

// MARK: - Controller

/// The on-screen furniture of a recording: a click-through dashed outline around the region and a
/// draggable Liquid Glass control bar. Every window here is a `FloatingPanel`, so it's registered
/// with `CaptureExclusion` and kept out of the video.
@MainActor
final class RecordingUI {
    let model = RecordingBarModel()

    private let recordRect: CGRect
    private let screen: NSScreen
    private let fullScreen: Bool

    private var outlinePanel: FloatingPanel?
    private var barPanel: RecordingBarPanel?
    /// Horizontal centre the bar keeps when its width changes (moves with the user's drags).
    private var barCenterX: CGFloat?
    private var dragAnchor: (mouse: CGPoint, origin: CGPoint)?
    private var timerTextLength = RecordingLayout.elapsedText(0).count
    private(set) var isShown = false

    init(recordRect: CGRect, screen: NSScreen, fullScreen: Bool) {
        self.recordRect = recordRect
        self.screen = screen
        self.fullScreen = fullScreen
        model.onDrag = { [weak self] phase in self?.handleDrag(phase) }
        model.onLayoutChange = { [weak self] in self?.refit() }
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        if !fullScreen { showOutline() }
        showBar()
    }

    /// Switches the bar from "preparing" to live recording.
    func markRecording(microphone: Bool) {
        model.microphoneOn = microphone
        model.phase = .recording
        refit()
    }

    /// Shows Hide Camera while the recording's camera bubble is on screen.
    func setCameraShown(_ shown: Bool) {
        guard model.cameraShown != shown else { return }
        model.cameraShown = shown
        refit()
    }

    func update(elapsed: TimeInterval) {
        model.elapsed = elapsed
        let length = RecordingLayout.elapsedText(elapsed).count
        if length != timerTextLength {
            timerTextLength = length
            refit()
        }
    }

    func close() {
        guard isShown else { return }
        isShown = false
        model.reset()
        for panel in [outlinePanel as NSWindow?, barPanel] {
            panel?.orderOut(nil)
            panel?.close()
        }
        outlinePanel = nil
        barPanel = nil
        dragAnchor = nil
    }

    // MARK: Windows

    private func showOutline() {
        let frame = RecordingLayout.outlineFrame(for: recordRect)
        let panel = FloatingPanel(contentRect: frame)
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.title = "Recording Area"
        let outline = DashedOutlineView(frame: CGRect(origin: .zero, size: frame.size))
        outline.autoresizingMask = [.width, .height]
        panel.contentView = outline
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        outlinePanel = panel
    }

    private func showBar() {
        let panel = RecordingBarPanel()
        panel.setSwiftUIContent(RecordingBarView(model: model))
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        let placed = RecordingLayout.controlBarFrame(
            barSize: size,
            recordRect: recordRect,
            visibleFrame: screen.visibleFrame,
            fullScreen: fullScreen
        )
        panel.setFrame(placed.frame, display: true)
        barCenterX = placed.frame.midX
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.2)
            panel.animator().alphaValue = 1
        }
        barPanel = panel
    }

    /// Resizes the bar to fit its content (timer grows, discard asks for confirmation) while
    /// keeping it centred where it was. Deferred one turn so SwiftUI has laid out the change.
    private func refit() {
        DispatchQueue.main.async { [weak self] in
            self?.applyFit()
        }
    }

    private func applyFit() {
        guard let panel = barPanel, let hosting = panel.contentView else { return }
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let centerX = barCenterX ?? panel.frame.midX
        let bounds = (panel.screen ?? screen).visibleFrame
        let proposed = CGPoint(x: (centerX - size.width / 2).rounded(), y: panel.frame.minY)
        let origin = RecordingLayout.clampedBarOrigin(proposed, barSize: size, within: bounds)
        let frame = CGRect(origin: origin, size: size)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    /// Moves the bar with the pointer. Uses the pointer's screen position rather than the gesture's
    /// translation, which is measured in a coordinate space that moves along with the window.
    private func handleDrag(_ phase: RecordingBarModel.DragPhase) {
        guard let panel = barPanel else { return }
        let mouse = NSEvent.mouseLocation
        switch phase {
        case .changed:
            if dragAnchor == nil { dragAnchor = (mouse, panel.frame.origin) }
            guard let anchor = dragAnchor else { return }
            let proposed = CGPoint(x: anchor.origin.x + mouse.x - anchor.mouse.x, y: anchor.origin.y + mouse.y - anchor.mouse.y)
            let target = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? screen
            let origin = RecordingLayout.clampedBarOrigin(proposed, barSize: panel.frame.size, within: target.visibleFrame)
            panel.setFrameOrigin(origin)
            barCenterX = origin.x + panel.frame.width / 2
        case .ended:
            dragAnchor = nil
        }
    }
}

// MARK: - Panels and views (AppKit)

/// The control bar's panel. It never activates GustyShot, and it swallows Esc so a stray key
/// press can never stop or discard a recording.
final class RecordingBarPanel: FloatingPanel {
    private static let escapeKeyCode: UInt16 = 53

    init() {
        super.init(contentRect: .zero, canBecomeKey: true)
        level = .statusBar
        title = "Recording Controls"
        // Clicking a button or dragging the bar must not pull keyboard focus away from the app
        // being recorded; VoiceOver can still press the buttons.
        becomesKeyOnlyIfNeeded = true
    }

    override func cancelOperation(_ sender: Any?) {
        // Intentionally ignored: Esc must not end a recording by accident.
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKeyCode { return }
        super.keyDown(with: event)
    }
}

/// A thin dashed frame drawn inside a band just outside the recorded rect. Click-through and
/// hidden from VoiceOver (it's decoration; the control bar describes the recording).
final class DashedOutlineView: NSView {
    private let halo = CAShapeLayer()
    private let dashes = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for shape in [halo, dashes] {
            shape.fillColor = nil
            shape.lineJoin = .miter
            layer?.addSublayer(shape)
        }
        halo.lineWidth = RecordingLayout.outlineBand
        dashes.lineWidth = 1.5
        dashes.lineDashPattern = [6, 4]
        updateColors()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let inset = RecordingLayout.outlineBand / 2
        let path = CGPath(rect: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [halo, dashes] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            halo.strokeColor = NSColor.black.withAlphaComponent(highContrast ? 0.8 : 0.4).cgColor
            dashes.strokeColor = NSColor.systemRed.cgColor
        }
    }
}

// MARK: - Control bar (SwiftUI)

@MainActor
final class RecordingBarModel: ObservableObject {
    enum Phase: Equatable {
        case starting
        case recording
    }

    enum DragPhase {
        case changed
        case ended
    }

    /// How long the discard button waits for its confirming second press.
    static let discardConfirmWindow: Duration = .seconds(4)

    @Published var phase: Phase = .starting
    @Published var elapsed: TimeInterval = 0
    @Published var microphoneOn = false
    /// The recording's camera bubble is on screen, so the bar offers Hide Camera.
    @Published var cameraShown = false
    @Published private(set) var confirmingDiscard = false

    var onStop: () -> Void = {}
    var onDiscard: () -> Void = {}
    var onHideCamera: () -> Void = {}
    var onDrag: (DragPhase) -> Void = { _ in }
    var onLayoutChange: () -> Void = {}

    private var revertTask: Task<Void, Never>?

    /// First press arms the button; a second press within a few seconds discards.
    func discardTapped() {
        if confirmingDiscard {
            revertTask?.cancel()
            revertTask = nil
            onDiscard()
            return
        }
        setConfirming(true)
        announceForAccessibility("Press Discard again to delete this recording.")
        revertTask?.cancel()
        revertTask = Task { [weak self] in
            try? await Task.sleep(for: Self.discardConfirmWindow)
            guard !Task.isCancelled else { return }
            self?.setConfirming(false)
        }
    }

    func reset() {
        revertTask?.cancel()
        revertTask = nil
        confirmingDiscard = false
    }

    private func setConfirming(_ value: Bool) {
        guard confirmingDiscard != value else { return }
        withAnimation(Motion.reduced ? nil : .snappy(duration: 0.25)) {
            confirmingDiscard = value
        }
        onLayoutChange()
    }
}

struct RecordingBarView: View {
    @ObservedObject var model: RecordingBarModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSetting

    private var reduceMotion: Bool { reduceMotionSetting || Motion.reduced }
    private var isLive: Bool { model.phase == .recording }

    var body: some View {
        // Container spacing below the stack spacing: the capsules share one glass pass but stay
        // distinct, so the red Stop tint never bleeds into its neighbours.
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 10) {
                discardButton
                statusPill
                if model.cameraShown {
                    hideCameraButton
                }
                stopButton
            }
        }
        .controlSize(.large)
        .padding(12)
        .fixedSize()
    }

    /// Kept at the far end from Stop, and it asks for a second press, so it's hard to hit by mistake.
    private var discardButton: some View {
        Button(role: .destructive) {
            model.discardTapped()
        } label: {
            if model.confirmingDiscard {
                Label("Discard", systemImage: "trash.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Label("Discard", systemImage: "trash")
                    .labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.glass)
        .tint(model.confirmingDiscard ? Color.red : nil)
        .accessibilityLabel(model.confirmingDiscard ? "Confirm Discard" : "Discard Recording")
        .accessibilityHint(model.confirmingDiscard
            ? "Deletes this recording without saving it."
            : "Press twice to delete this recording without saving it.")
        .help("Discard")
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(isLive ? Color.red : Color.secondary)
                .symbolEffect(.pulse, options: .repeating, isActive: isLive && !reduceMotion)
            Text(RecordingLayout.elapsedText(model.elapsed))
                .font(.body.weight(.semibold).monospacedDigit())
                .foregroundStyle(isLive ? Color.primary : Color.secondary)
                .frame(minWidth: 36, alignment: .leading)
            if model.microphoneOn {
                Image(systemName: "mic.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 32)
        .glassEffect(.regular, in: .capsule)
        .contentShape(.capsule)
        .gesture(dragGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isLive ? "Recording" : "Preparing to record")
        .accessibilityValue(statusDescription)
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Hide Camera during a recording, when the bubble shows no menu (a menu would be a window the
    /// video includes). A plain button, since a SwiftUI menu or picker would open one too.
    private var hideCameraButton: some View {
        Button {
            model.onHideCamera()
        } label: {
            Label("Hide Camera", systemImage: "video.slash")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.glass)
        .help("Hide Camera")
        .accessibilityLabel("Hide Camera")
    }

    private var stopButton: some View {
        Button {
            model.onStop()
        } label: {
            Label("Stop", systemImage: "stop.fill")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.glassProminent)
        .tint(.red)
        .accessibilityLabel("Stop Recording")
        .accessibilityHint("Stops recording and saves the video.")
    }

    private var statusDescription: String {
        guard isLive else { return "" }
        let time = RecordingLayout.spokenElapsed(model.elapsed)
        return model.microphoneOn ? "\(time), microphone on" : time
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in model.onDrag(.changed) }
            .onEnded { _ in model.onDrag(.ended) }
    }
}
