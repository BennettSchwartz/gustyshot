import AppKit
import GustyCore
import SwiftUI

/// An `NSMenuItem` that runs a closure, so menus can be built inline.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, keyEquivalent: String = "", enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
        isEnabled = enabled
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

/// Hosting view that accepts the first click, so glass buttons work even while another app is
/// active (Quick Access panels never activate GustyShot).
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Lets a copied recording follow its file when Quick Access saves it (the clipboard then points at
/// the saved copy instead of the temporary original). Works from change counts and types only: it
/// never reads the clipboard's contents, which could raise the system's paste-privacy alert.
@MainActor
enum FileClipboard {
    /// The clipboard's change count when it holds file URLs, else nil.
    static var fileChangeCount: Int? {
        let pasteboard = NSPasteboard.general
        guard pasteboard.types?.contains(.fileURL) == true else { return nil }
        return pasteboard.changeCount
    }

    /// Copies `url` as a file; returns the clipboard's new change count.
    @discardableResult
    static func copy(_ url: URL) -> Int {
        CaptureExporter.copyFile(url)
        return NSPasteboard.general.changeCount
    }

    /// Re-copies the file at its new location if nothing was copied since `changeCount` (when the
    /// clipboard still held its old location). Returns the new change count, or nil if unchanged.
    static func relocate(to newURL: URL, ifUnchangedSince changeCount: Int) -> Int? {
        guard NSPasteboard.general.changeCount == changeCount else { return nil }
        return copy(newURL)
    }
}
