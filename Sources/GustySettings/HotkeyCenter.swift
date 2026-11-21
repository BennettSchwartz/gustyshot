import Carbon.HIToolbox
import Combine
import GustyCore

/// Global keyboard shortcuts via Carbon `RegisterEventHotKey`.
///
/// This is the one global-keyboard API on macOS that needs no Accessibility or Input Monitoring
/// permission: the system only tells us when one of *our* registered combos is pressed — GustyShot
/// never sees any other keystrokes.
@MainActor
public final class HotkeyCenter: ObservableObject {
    public static let shared = HotkeyCenter()

    /// Called on the main actor when a registered shortcut is pressed.
    public var handler: (HotkeyAction) -> Void = { _ in }

    /// Actions whose shortcut couldn't be registered, usually because another app already owns
    /// the same combo (`eventHotKeyExistsErr`).
    @Published public private(set) var failedActions: Set<HotkeyAction> = []

    /// True while a shortcut recorder is listening (all hotkeys are unregistered meanwhile).
    public private(set) var isSuspended = false

    private var isStarted = false
    private var eventHandler: EventHandlerRef?
    private var registered: [HotkeyAction: EventHotKeyRef] = [:]
    private var changeObserver: NSObjectProtocol?
    private let log = Log.make("hotkeys")

    private init() {}

    /// Installs the Carbon handler, registers every bound action from `Prefs`, and re-registers
    /// whenever `.gustyHotkeysDidChange` is posted. Safe to call more than once.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installEventHandler()
        changeObserver = NotificationCenter.default.addObserver(
            forName: .gustyHotkeysDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerAll() }
        }
        registerAll()
    }

    /// `true` unregisters everything (used while a shortcut recorder is active so the combo being
    /// typed doesn't trigger a capture); `false` registers the current bindings again.
    public func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        if suspended {
            unregisterAll()
        } else {
            registerAll()
        }
    }

    // MARK: Registration

    private func registerAll() {
        guard isStarted, !isSuspended else { return }
        unregisterAll()
        let bindings = ShortcutRules.bindings { Prefs.hotkey(for: $0) }
        var failed = Set<HotkeyAction>()
        for planned in ShortcutRules.registrationPlan(bindings) {
            let id = EventHotKeyID(signature: HotkeyIdentity.signature, id: HotkeyIdentity.id(for: planned.action))
            var ref: EventHotKeyRef?
            // Exclusive: fails with eventHotKeyExistsErr when another app already registered the
            // combo, instead of silently firing in both apps.
            let status = RegisterEventHotKey(
                planned.combo.keyCode, planned.combo.modifiers, id,
                GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref
            )
            if status == noErr, let ref {
                registered[planned.action] = ref
            } else {
                failed.insert(planned.action)
                log.notice("Shortcut for \(planned.action.rawValue, privacy: .public) unavailable (status \(status, privacy: .public))")
            }
        }
        if failed != failedActions { failedActions = failed }
    }

    private func unregisterAll() {
        for ref in registered.values { UnregisterEventHotKey(ref) }
        registered.removeAll()
    }

    private func installEventHandler() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), hotKeyEventHandler, 1, &spec, nil, &eventHandler)
        if status != noErr {
            log.error("Couldn't install the hotkey handler (status \(status, privacy: .public))")
        }
    }

    fileprivate func fire(_ action: HotkeyAction) {
        guard !isSuspended, registered[action] != nil else { return }
        handler(action)
    }
}

/// Carbon callback for `kEventHotKeyPressed`. Runs on the main thread (application event target);
/// hops to the main actor asynchronously so the Carbon event returns immediately.
private let hotKeyEventHandler: EventHandlerUPP = { _, event, _ in
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
    )
    guard status == noErr, hotKeyID.signature == HotkeyIdentity.signature,
          let action = HotkeyIdentity.action(for: hotKeyID.id) else {
        return OSStatus(eventNotHandledErr)
    }
    Task { @MainActor in HotkeyCenter.shared.fire(action) }
    return noErr
}
