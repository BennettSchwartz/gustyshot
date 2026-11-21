import AppKit

/// The pointer over a window or a screen that a click captures or records: a white camera with a
/// dark outline, so it reads on any background.
@MainActor
enum CameraCursor {
    static let shared: NSCursor = make()

    nonisolated static let symbolName = "camera.fill"

    private static func make() -> NSCursor {
        let base = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        guard let white = symbol(base.applying(NSImage.SymbolConfiguration(paletteColors: [.white]))),
              let black = symbol(base.applying(NSImage.SymbolConfiguration(paletteColors: [.black]))) else {
            return .crosshair
        }
        let padding: CGFloat = 3
        let size = NSSize(width: ceil(white.size.width + padding * 2), height: ceil(white.size.height + padding * 2))
        let image = NSImage(size: size, flipped: false) { _ in
            let rect = NSRect(x: (size.width - white.size.width) / 2, y: (size.height - white.size.height) / 2,
                              width: white.size.width, height: white.size.height)
            for dx in [-1.0, 0, 1] {
                for dy in [-1.0, 0, 1] where dx != 0 || dy != 0 {
                    black.draw(in: rect.offsetBy(dx: dx, dy: dy), from: .zero, operation: .sourceOver, fraction: 0.85)
                }
            }
            white.draw(in: rect)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }

    private static func symbol(_ configuration: NSImage.SymbolConfiguration) -> NSImage? {
        NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }
}
