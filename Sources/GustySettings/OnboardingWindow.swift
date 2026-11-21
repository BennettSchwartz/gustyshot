import AppKit
import Combine
import GustyCore
import SwiftUI

/// First-run welcome: three short steps — hello, Screen Recording, shortcuts — in a translucent
/// Liquid Glass window. One idea and one primary button per step; everything else lives in Settings.
@MainActor
public enum OnboardingWindow {
    public static func show() {
        OnboardingWindowController.shared.show()
    }

    /// Starts setup over: welcome screen, permission prompt state and default shortcuts.
    public static func resetSetup() {
        Prefs.hasCompletedOnboarding = false
        Prefs.resetHotkeys()
        UserDefaults.standard.removeObject(forKey: OnboardingWindowController.progressKey)
        ScreenRecordingAccessModel.forgetRequest()
    }
}

/// The welcome window: a standard titled window (real close button, ⌘W) whose content is glass.
/// Esc always closes it.
final class OnboardingPanelWindow: StandardKeyWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let shared = OnboardingWindowController()
    static let contentSize = NSSize(width: 500, height: 460)

    /// Which step setup reached, so a relaunch (e.g. macOS's "Quit & Reopen" after granting
    /// Screen Recording) picks up where it left off instead of starting over.
    static let progressKey = "settings.onboardingStep"

    private let access = ScreenRecordingAccessModel()
    private let system = SystemScreenshotShortcuts()
    private let flow = OnboardingFlow()
    private var cancellables = Set<AnyCancellable>()
    /// Quitting mid-setup shouldn't count as having seen it.
    private var isTerminating = false

    private init() {
        let frame = NSRect(origin: .zero, size: Self.contentSize)
        let window = OnboardingPanelWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = "Welcome to GustyShot"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        // Transparent window, glass content: the desktop shows through.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // Always appear on the Space the person is looking at, even over a full-screen app.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.animationBehavior = .documentWindow
        super.init(window: window)
        window.delegate = self

        let glass = NSGlassEffectView(frame: frame)
        glass.style = .regular
        // No larger than the window's own corner radius, which clips it.
        glass.cornerRadius = 16
        glass.autoresizingMask = [.width, .height]

        let root = OnboardingView(
            access: access, system: system, flow: flow,
            onFinish: { [weak window] in window?.performClose(nil) }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = glass.bounds
        hosting.autoresizingMask = [.width, .height]
        glass.contentView = hosting
        window.contentView = glass
        window.setContentSize(Self.contentSize)

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isTerminating = true }
        }
        flow.$step
            .dropFirst()
            .sink { step in
                if !Prefs.hasCompletedOnboarding { UserDefaults.standard.set(step.rawValue, forKey: Self.progressKey) }
            }
            .store(in: &cancellables)
        // GustyShot has no Dock icon, so after a trip to System Settings bring the window back
        // as soon as the change it was waiting for happens.
        access.$isGranted.removeDuplicates().dropFirst().filter { $0 }
            .sink { [weak self] _ in self?.bringBack() }
            .store(in: &cancellables)
        system.$state.removeDuplicates().dropFirst().filter { $0 == .off }
            .sink { [weak self] _ in self?.bringBack() }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { nil }

    func show() {
        guard let window else { return }
        if !window.isVisible {
            access.refresh()
            flow.reset(to: startingStep())
            window.center()
        }
        access.setMonitoring(true)
        system.setMonitoring(true)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func startingStep() -> OnboardingFlow.Step {
        // Came back because a capture needed permission: go straight to it.
        if Prefs.hasCompletedOnboarding { return access.isGranted ? .welcome : .permission }
        // Resume an unfinished setup.
        let saved = UserDefaults.standard.integer(forKey: Self.progressKey)
        return OnboardingFlow.Step(rawValue: saved) ?? .welcome
    }

    private func bringBack() {
        guard let window, window.isVisible else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        access.setMonitoring(false)
        system.setMonitoring(false)
        guard !isTerminating else { return }
        // Closing it yourself counts as "seen" — don't greet again on every launch. Capturing
        // without permission still brings the window back, straight to the permission step.
        let firstTime = !Prefs.hasCompletedOnboarding
        Prefs.hasCompletedOnboarding = true
        UserDefaults.standard.removeObject(forKey: Self.progressKey)
        if firstTime {
            // However setup ends, show where the app lives.
            DispatchQueue.main.async { MenuBarHint.showWhereAppLives() }
        }
    }
}

/// Which step is showing, and which way we're moving (an ObservableObject because the SwiftUI
/// `@State` macro isn't available with the Command Line Tools toolchain).
@MainActor
final class OnboardingFlow: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, permission, shortcuts }
    @Published private(set) var step: Step = .welcome
    @Published private(set) var forward = true

    func go(to next: Step) {
        guard next != step else { return }
        forward = next.rawValue > step.rawValue
        // A short cross-fade with Reduce Motion; otherwise a quick slide.
        withAnimation(OnboardingMotion.isReduced ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35)) {
            step = next
        }
    }

    func back() {
        if let previous = Step(rawValue: step.rawValue - 1) { go(to: previous) }
    }

    func reset(to step: Step) {
        forward = true
        self.step = step
    }
}

struct OnboardingView: View {
    @ObservedObject var access: ScreenRecordingAccessModel
    @ObservedObject var system: SystemScreenshotShortcuts
    @ObservedObject var flow: OnboardingFlow
    var onFinish: () -> Void
    @StateObject private var shortcuts = ShortcutsModel()
    @AccessibilityFocusState private var headingFocused: Bool

    private var standardApplied: Bool { StandardShortcuts.isApplied(shortcuts.bindings) }
    private var size: CGSize { OnboardingWindowController.contentSize }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch flow.step {
                case .welcome: welcome.transition(stepTransition)
                case .permission: permission.transition(stepTransition)
                case .shortcuts: shortcutsStep.transition(stepTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 40)
            .padding(.top, 28)

            PageDots(count: OnboardingFlow.Step.allCases.count, index: flow.step.rawValue)
                .padding(.bottom, 16)

            footer
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
        }
        .frame(width: size.width, height: size.height)
        .onReceive(NotificationCenter.default.publisher(for: .gustyHotkeysDidChange)) { _ in shortcuts.reload() }
        .onChange(of: flow.step) { _, _ in
            // Move VoiceOver to the new step's heading once it has slid in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { headingFocused = true }
        }
    }

    /// Steps slide in the direction you're moving; a plain cross-fade with Reduce Motion.
    private var stepTransition: AnyTransition {
        if OnboardingMotion.isReduced { return .opacity }
        let edge: Edge = flow.forward ? .trailing : .leading
        return .asymmetric(
            insertion: .push(from: edge).combined(with: .opacity),
            removal: .push(from: edge).combined(with: .opacity)
        )
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.largeTitle.weight(.bold))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($headingFocused)
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            heading("Welcome to GustyShot")
            Text("Screenshots and recordings that never leave your Mac.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var permission: some View {
        VStack(spacing: 12) {
            // The symbol changes only when the permission does.
            StepSymbol(name: access.isGranted ? "checkmark.circle.fill" : "rectangle.dashed.badge.record",
                       color: access.isGranted ? .green : .accentColor)
            heading(access.isGranted ? "Screen Recording Is On" : "Allow Screen Recording")
            Text(access.isGranted
                 ? "You’re all set."
                 : "GustyShot needs Screen Recording to take screenshots and recordings. Nothing leaves your Mac.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !access.isGranted && access.hasRequested {
                HStack(spacing: 8) {
                    Text("Turned it on? macOS needs GustyShot to reopen.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Quit & Reopen") { AppRelauncher.relaunch() }
                        .help("Quit GustyShot and open it again so macOS applies the permission")
                }
                .padding(.top, 4)
            }
        }
    }

    private var shortcutsStep: some View {
        VStack(spacing: 12) {
            StepSymbol(name: "command", color: .accentColor)
            heading("Use the Shortcuts You Know")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(StandardShortcuts.assignments, id: \.action) { item in
                    GridRow {
                        KeyCapText(combo: item.combo)
                            .gridColumnAlignment(.trailing)
                        Text(item.action.title)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.combo.spokenDescription): \(item.action.title)")
                }
            }
            .padding(.vertical, 4)
            systemStatus
        }
    }

    /// macOS's own state comes first: if it still answers ⇧⌘3/4/5, nothing else matters yet.
    @ViewBuilder
    private var systemStatus: some View {
        switch system.state {
        case .on:
            StatusLine(symbol: "exclamationmark.triangle.fill",
                       text: "First, turn these off in Keyboard Shortcuts › Screenshots.", color: .orange)
        case .unknown:
            VStack(spacing: 2) {
                StatusLine(symbol: "info.circle",
                           text: "Make sure these are off in Keyboard Shortcuts › Screenshots.", color: .secondary)
                Button("Open Keyboard Settings") { system.openKeyboardSettings() }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help("Open System Settings › Keyboard")
            }
        case .off:
            StatusLine(symbol: "checkmark.circle.fill",
                       text: standardApplied ? "GustyShot is using these shortcuts." : "The macOS Screenshot shortcuts are off.",
                       color: .green)
        }
    }

    // MARK: Footer

    // Standard bordered buttons: they sit on the glass, and glass never goes on glass. Esc
    // always closes the window (no button claims the cancel action).
    private var footer: some View {
        HStack(spacing: 10) {
            if flow.step != .welcome {
                Button("Back") { flow.back() }
                    .controlSize(.large)
                    .keyboardShortcut("[", modifiers: .command)
            }
            Spacer()
            switch flow.step {
            case .welcome:
                primary("Continue") { flow.go(to: .permission) }
            case .permission:
                if access.isGranted {
                    primary("Continue") { flow.go(to: .shortcuts) }
                } else {
                    secondary("Not Now") { flow.go(to: .shortcuts) }
                    // First press shows macOS's own prompt; after that, the prompt won't appear
                    // again, so go straight to the right pane of System Settings.
                    primary(access.hasRequested ? "Open System Settings" : "Continue") { access.request() }
                        .help(access.hasRequested ? "Open Privacy & Security › Screen & System Audio Recording"
                                                  : "Ask macOS for Screen Recording access")
                }
            case .shortcuts:
                switch system.state {
                case .on:
                    secondary(standardApplied ? "Done" : "Keep Current Shortcuts", action: onFinish)
                    primary("Open Keyboard Settings") { system.openKeyboardSettings() }
                        .help("Open System Settings › Keyboard")
                case .off, .unknown:
                    if standardApplied {
                        primary("Done", action: onFinish)
                    } else {
                        secondary("Keep Current Shortcuts", action: onFinish)
                        primary("Use These Shortcuts") {
                            StandardShortcuts.apply(announce: false)
                            onFinish()
                        }
                        .help("Use \(StandardShortcuts.displayList) for GustyShot")
                    }
                }
            }
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.large)
    }
}

/// A large SF Symbol heading a step. Swapping `name` plays the system's symbol replace effect,
/// which honours Reduce Motion on its own.
private struct StepSymbol: View {
    let name: String
    let color: Color

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 60))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .contentTransition(.symbolEffect(.replace))
            .frame(height: 76)
            .padding(.bottom, 8)
            .accessibilityHidden(true)
    }
}

/// A coloured symbol and one short status line (only the symbol is coloured, for contrast).
private struct StatusLine: View {
    let symbol: String
    let text: String
    let color: Color

    var body: some View {
        Label {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
        }
        .font(.callout)
        .multilineTextAlignment(.center)
    }
}

/// A shortcut drawn as a subtle key cap, e.g. ⇧⌘4.
struct KeyCapText: View {
    let combo: KeyCombo

    var body: some View {
        Text(combo.displayString)
            .font(.body.monospacedDigit())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
    }
}
