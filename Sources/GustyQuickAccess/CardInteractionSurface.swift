import AppKit
import GustyCore
import SwiftUI

/// Receives the pointer interactions of one Quick Access card.
@MainActor
protocol CardInteractionDelegate: AnyObject {
    var interactionSide: QuickAccessSide { get }
    func interactionHoverChanged(_ isHovered: Bool)
    /// A click that didn't turn into a drag or flick, anywhere outside the buttons.
    func interactionClicked()
    func interactionMenu() -> NSMenu?

    /// The file to drag out when it's already on disk; nil while it's still being written.
    func interactionReadyFileURL() -> URL?
    /// The file to drag out, waiting for a background write if needed; nil when none is available.
    func interactionFileURL() async -> URL?
    /// The drag image and its frame in the surface's (flipped) coordinates.
    func interactionDragImage() -> (image: NSImage, frame: CGRect)?
    func interactionFileDragBegan()
    func interactionFileDragEnded(dropped: Bool)

    func interactionFlickBegan()
    func interactionFlickMoved(dx: CGFloat)
    func interactionFlickEnded(dx: CGFloat, velocityX: CGFloat)
}

/// A transparent AppKit view that covers a card's plate, underneath the SwiftUI hover controls.
///
/// SwiftUI gestures can't start a file drag with a known drop result or move the panel itself, so
/// pointer handling lives here: hover (works while GustyShot is inactive), clicking, dragging
/// the file into other apps, flicking toward the screen edge, and the context menu.
final class CardInteractionSurface: NSView, NSDraggingSource {
    weak var delegate: CardInteractionDelegate?

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var mouseDownPoint: CGPoint?
    private var intent: CardDragIntent = .undecided
    private var velocity = VelocityTracker()
    /// A file drag waiting for its file to finish writing, and the events it will start from.
    private var pendingDrag: Task<Void, Never>?
    private var pendingDragStart: NSEvent?
    private var pendingDragLatest: NSEvent?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        syncHoverWithPointer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncHoverWithPointer()
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    /// Re-checks the pointer, e.g. after the panel moved underneath it.
    func syncHoverWithPointer() {
        guard let window else { return }
        let local = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        setHovered(bounds.contains(local) && window.isVisible)
    }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        delegate?.interactionHoverChanged(hovered)
    }

    // MARK: Clicks and drags

    override func mouseDown(with event: NSEvent) {
        intent = .undecided
        velocity.reset()
        if event.modifierFlags.contains(.control), let menu = delegate?.interactionMenu() {
            mouseDownPoint = nil
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        if event.clickCount >= 2 {
            // The first click already opened it.
            mouseDownPoint = nil
            return
        }
        let point = NSEvent.mouseLocation
        mouseDownPoint = point
        velocity.add(point, at: event.timestamp)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let delegate else { return }
        let point = NSEvent.mouseLocation
        let translation = CGVector(dx: point.x - start.x, dy: point.y - start.y)
        switch intent {
        case .undecided:
            switch QuickAccessGesture.classify(translation, side: delegate.interactionSide) {
            case .undecided:
                break
            case .flick:
                intent = .flick
                velocity.add(point, at: event.timestamp)
                delegate.interactionFlickBegan()
                delegate.interactionFlickMoved(dx: translation.dx)
            case .export:
                intent = .export
                beginFileDrag(with: event)
            }
        case .flick:
            velocity.add(point, at: event.timestamp)
            delegate.interactionFlickMoved(dx: translation.dx)
        case .export:
            if pendingDrag != nil { pendingDragLatest = event }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if pendingDrag != nil {
            // Released before the drag file was ready: there's nothing to drop.
            cancelPendingDrag()
            return
        }
        defer {
            mouseDownPoint = nil
            if intent == .flick { intent = .undecided }
        }
        if intent == .undecided, mouseDownPoint != nil {
            delegate?.interactionClicked()
            return
        }
        guard intent == .flick, let start = mouseDownPoint else { return }
        let point = NSEvent.mouseLocation
        velocity.add(point, at: event.timestamp)
        delegate?.interactionFlickEnded(dx: point.x - start.x, velocityX: velocity.velocity.dx)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        delegate?.interactionMenu()
    }

    private func beginFileDrag(with event: NSEvent) {
        guard let delegate else { return resetDrag() }
        if let url = delegate.interactionReadyFileURL() {
            delegate.interactionFileDragBegan()
            startDraggingSession(url, event: event, offset: .zero)
            return
        }
        // The file is still being written in the background (an unsaved capture dragged right
        // away). Encoding it here would freeze the pointer, so start the drag once it's ready,
        // provided the button is still down.
        delegate.interactionFileDragBegan()
        pendingDragStart = event
        pendingDragLatest = event
        pendingDrag = Task { [weak self, weak delegate] in
            let url = await delegate?.interactionFileURL()
            guard let self, !Task.isCancelled else { return }
            let start = self.pendingDragStart, latest = self.pendingDragLatest
            self.pendingDrag = nil
            self.pendingDragStart = nil
            self.pendingDragLatest = nil
            guard let url, let start, let latest, NSEvent.pressedMouseButtons & 1 != 0, self.window?.isVisible == true else {
                self.resetDrag()
                delegate?.interactionFileDragEnded(dropped: false)
                return
            }
            // Keep the image under the pointer where it was grabbed.
            let from = self.convert(start.locationInWindow, from: nil)
            let to = self.convert(latest.locationInWindow, from: nil)
            self.startDraggingSession(url, event: latest, offset: CGSize(width: to.x - from.x, height: to.y - from.y))
        }
    }

    private func startDraggingSession(_ url: URL, event: NSEvent, offset: CGSize) {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        if let drag = delegate?.interactionDragImage() {
            item.setDraggingFrame(drag.frame.offsetBy(dx: offset.width, dy: offset.height), contents: drag.image)
        } else {
            item.setDraggingFrame(bounds.offsetBy(dx: offset.width, dy: offset.height), contents: nil)
        }
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    private func cancelPendingDrag() {
        pendingDrag?.cancel()
        pendingDrag = nil
        pendingDragStart = nil
        pendingDragLatest = nil
        resetDrag()
        delegate?.interactionFileDragEnded(dropped: false)
    }

    private func resetDrag() {
        intent = .undecided
        mouseDownPoint = nil
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Copy only: a drop must never move or delete the user's saved file.
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        intent = .undecided
        mouseDownPoint = nil
        delegate?.interactionFileDragEnded(dropped: operation != [])
    }
}

/// Embeds an existing `CardInteractionSurface` in the SwiftUI card.
struct CardInteractionSurfaceHost: NSViewRepresentable {
    let surface: CardInteractionSurface

    func makeNSView(context: Context) -> CardInteractionSurface { surface }
    func updateNSView(_ nsView: CardInteractionSurface, context: Context) {}
}
