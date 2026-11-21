import AppKit
import GustyCore
import SwiftUI

/// The conventional macOS Settings window: toolbar tabs with SF Symbols, the window title follows
/// the selected tab, a fixed width, and a height that animates to fit each pane. Every control
/// writes its preference immediately — there is no Apply button.
@MainActor
public enum SettingsWindow {
    /// Shows the window (creating it on first use), optionally switching to `tab`.
    public static func show(tab: SettingsTab? = nil) {
        SettingsWindowController.shared.show(tab: tab)
    }
}

// MARK: - Window controller

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private static let autosaveName = "GustyShotSettingsWindow"
    private static let lastTabKey = "settings.lastTab"

    private let tabController = SettingsTabViewController()
    private let screenAccess = ScreenRecordingAccessModel()
    private let mediaAccess = MediaAccessModel()
    private weak var activePane: SettingsPaneController?
    private var hasBeenPositioned = false
    private var resizeScheduled = false
    private var pendingResizeAnimates = false

    private init() {
        let window = StandardKeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: SettingsLayout.contentWidth, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenNone)
        window.title = SettingsTab.general.title
        super.init(window: window)
        window.delegate = self

        tabController.tabStyle = .toolbar
        tabController.canPropagateSelectedChildViewControllerTitle = false
        for tab in SettingsTab.allCases {
            let pane = SettingsPaneController(tab: tab, content: content(for: tab))
            pane.onContentSizeChange = { [weak self, weak pane] in
                guard let self, let pane, pane === self.activePane else { return }
                self.scheduleResize(animated: true)
            }
            if tab == .privacy {
                pane.onActiveChange = { [weak self] active in
                    self?.screenAccess.setMonitoring(active)
                    if active { self?.mediaAccess.refresh() }
                }
            }

            let item = NSTabViewItem(viewController: pane)
            item.identifier = tab.rawValue
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
            tabController.addTabViewItem(item)
        }
        tabController.onDidSelect = { [weak self] item in self?.didSelect(item) }
        window.contentViewController = tabController
        window.setContentSize(NSSize(width: SettingsLayout.contentWidth, height: 400))
    }

    required init?(coder: NSCoder) { nil }

    private func content(for tab: SettingsTab) -> AnyView {
        switch tab {
        case .general: AnyView(GeneralSettingsView())
        case .capture: AnyView(CaptureSettingsView())
        case .shortcuts: AnyView(ShortcutsSettingsView(hotkeys: HotkeyCenter.shared))
        case .privacy: AnyView(PrivacySettingsView(history: HistoryStore.shared, screenAccess: screenAccess,
                                                   mediaAccess: mediaAccess))
        case .about: AnyView(AboutSettingsView())
        }
    }

    // MARK: Showing

    func show(tab requested: SettingsTab?) {
        guard let window else { return }
        tabController.transitionOptions = Motion.reduced ? [] : [.crossfade, .allowUserInteraction]
        let wasVisible = window.isVisible
        let tab = requested ?? (wasVisible ? activePane?.tab : nil) ?? Self.storedLastTab
        select(tab)

        if !wasVisible {
            if let pane = activePane { window.title = pane.tab.title }
            window.layoutIfNeeded()
            if !hasBeenPositioned {
                hasBeenPositioned = true
                let restored = window.setFrameUsingName(Self.autosaveName)
                resizeToFit(animated: false)
                if !restored { window.center() }
                window.setFrameAutosaveName(Self.autosaveName)
            } else {
                resizeToFit(animated: false)
            }
            activePane?.setActive(true)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func select(_ tab: SettingsTab) {
        guard let index = SettingsTab.allCases.firstIndex(of: tab) else { return }
        if tabController.selectedTabViewItemIndex != index {
            tabController.selectedTabViewItemIndex = index
        } else if activePane == nil, let item = tabController.tabViewItems[safe: index] {
            didSelect(item)
        }
    }

    private func didSelect(_ item: NSTabViewItem) {
        guard let pane = item.viewController as? SettingsPaneController else { return }
        window?.title = pane.tab.title
        let visible = window?.isVisible == true
        if activePane !== pane {
            activePane?.setActive(false)
            activePane = pane
            if visible { pane.setActive(true) }
        }
        // Only remember choices the user made in the visible window (the tab controller also
        // selects the first tab while it is being set up).
        if visible { rememberTab(pane.tab) }
        scheduleResize(animated: true)
    }

    private func rememberTab(_ tab: SettingsTab) {
        UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey)
    }

    /// The last tab shown, or General (also when it was a tab that no longer exists).
    private static var storedLastTab: SettingsTab {
        SettingsTab.restored(UserDefaults.standard.string(forKey: lastTabKey))
    }

    // MARK: Sizing

    /// Coalesces bursts of layout changes into one resize on the next run-loop turn, after the
    /// newly selected pane is in the window and laid out.
    private func scheduleResize(animated: Bool) {
        pendingResizeAnimates = pendingResizeAnimates || animated
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.resizeScheduled = false
                let animate = self.pendingResizeAnimates
                self.pendingResizeAnimates = false
                self.resizeToFit(animated: animate)
            }
        }
    }

    private func resizeToFit(animated: Bool) {
        guard let window, let pane = activePane else { return }
        let ideal = pane.idealContentHeight
        guard ideal > 0 else { return }
        let contentRect = window.contentRect(forFrameRect: window.frame)
        let chrome = window.frame.height - contentRect.height
        let frameWidth = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: SettingsLayout.contentWidth, height: 100)).width
        let target = SettingsLayout.windowFrame(
            current: window.frame,
            frameWidth: frameWidth,
            chromeHeight: chrome,
            idealContentHeight: ideal,
            visibleFrame: (window.screen ?? NSScreen.main)?.visibleFrame
        )
        guard !SettingsLayout.isNearlyEqual(target, window.frame) else { return }
        if animated, window.isVisible, !Motion.reduced {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(target, display: true)
            }
        } else {
            window.setFrame(target, display: true)
        }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if let tab = activePane?.tab { rememberTab(tab) }
        activePane?.setActive(false)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        scheduleResize(animated: false)
    }
}

// MARK: - Tab view controller

/// Reports tab changes so the window controller can retitle and resize.
final class SettingsTabViewController: NSTabViewController {
    var onDidSelect: ((NSTabViewItem) -> Void)?

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let tabViewItem { onDidSelect?(tabViewItem) }
    }
}

// MARK: - Pane

/// Hosts one SwiftUI pane. The hosting view keeps its intrinsic size for *measuring* but with
/// minimal layout priority, so Auto Layout never resizes the window by itself — the window
/// controller does that, animated (or not, with Reduce Motion).
final class SettingsPaneController: NSViewController {
    let tab: SettingsTab
    var onContentSizeChange: (() -> Void)?
    var onActiveChange: ((Bool) -> Void)?
    private(set) var isActive = false
    private let hostingView: PaneHostingView

    init(tab: SettingsTab, content: AnyView) {
        self.tab = tab
        hostingView = PaneHostingView(rootView: AnyView(EmptyView()))
        super.init(nibName: nil, bundle: nil)
        title = tab.title

        hostingView.rootView = AnyView(
            content
                .frame(width: SettingsLayout.contentWidth)
                // Fires when the form's content height changes (rows appear/disappear).
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { [weak self] _, _ in
                    self?.onContentSizeChange?()
                }
        )
        hostingView.sizingOptions = [.intrinsicContentSize]
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            hostingView.setContentHuggingPriority(.init(1), for: orientation)
            hostingView.setContentCompressionResistancePriority(.init(1), for: orientation)
        }
        hostingView.onInvalidate = { [weak self] in self?.onContentSizeChange?() }
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: SettingsLayout.contentWidth, height: 400))
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)
        view = container
    }

    /// The height the pane's content would like (its form without scrolling).
    var idealContentHeight: CGFloat {
        let height = hostingView.intrinsicContentSize.height
        return height == NSView.noIntrinsicMetric ? 0 : height
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        onActiveChange?(active)
    }
}

/// `NSHostingView` that reports when SwiftUI invalidates its ideal size.
final class PaneHostingView: NSHostingView<AnyView> {
    var onInvalidate: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onInvalidate?()
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
