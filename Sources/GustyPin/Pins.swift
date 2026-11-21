import AppKit
import GustyCore

/// Always-on-top pinned images.
///
/// Each pin is a borderless floating panel on every Space showing the image at its real point
/// size (capped to 80% of the screen). Pins are deliberately *not* excluded from captures.
@MainActor
public enum Pins {
    private static var controllers: [PinController] = []

    /// Pins a capture over its source rect when that is on screen, otherwise centred on the
    /// screen under the pointer.
    public static func pin(_ capture: Capture) {
        let controller = PinController(capture: capture)
        controller.onClose = { closed in
            controllers.removeAll { $0 === closed }
        }
        controllers.append(controller)
        controller.show()
    }

    /// Closes every pin.
    public static func closeAll() {
        let all = controllers
        controllers.removeAll()
        for controller in all { controller.close() }
    }
}
