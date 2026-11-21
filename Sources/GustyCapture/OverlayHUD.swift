import AppKit
import GustyCore
import SwiftUI

// MARK: - Glass capsule label (AppKit, cheap to update on every mouse move)

/// A small Liquid Glass capsule with an optional icon and a single line of text, e.g. the live
/// "640 × 480" size badge or a window's app name. Purely visual; VoiceOver gets the same information
/// from the overlay view's value.
final class GlassCapsuleLabel: NSView {
    private let glass = NSGlassEffectView()
    private let content = NSView()
    private let label = NSTextField(labelWithString: "")
    private let iconView = NSImageView()
    private let height: CGFloat
    private let horizontalPadding: CGFloat = 10
    private let iconSize: CGFloat = 16

    init(font: NSFont = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), height: CGFloat = 24) {
        self.height = height
        super.init(frame: CGRect(x: 0, y: 0, width: 60, height: height))
        glass.style = .regular
        glass.cornerRadius = height / 2
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        glass.contentView = content
        addSubview(glass)

        label.font = font
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isSelectable = false
        content.addSubview(label)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.isHidden = true
        content.addSubview(iconView)

        setAccessibilityElement(false)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Purely visual: clicks fall through to the overlay underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var currentText = ""
    private var currentIcon: NSImage?

    /// Updates the text/icon and resizes to fit (no-op when nothing changed).
    func set(text: String, icon: NSImage? = nil, maxWidth: CGFloat = 320) {
        guard text != currentText || icon !== currentIcon else { return }
        currentText = text
        currentIcon = icon
        label.stringValue = text
        iconView.image = icon
        iconView.isHidden = icon == nil

        let textSize = label.intrinsicContentSize
        let iconWidth = icon == nil ? 0 : iconSize + 6
        let width = min(ceil(textSize.width) + iconWidth + horizontalPadding * 2, maxWidth)
        setFrameSize(CGSize(width: width, height: height))
        iconView.frame = CGRect(x: horizontalPadding, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        let textX = horizontalPadding + iconWidth
        label.frame = CGRect(
            x: textX,
            y: (height - ceil(textSize.height)) / 2,
            width: max(width - textX - horizontalPadding, 0),
            height: ceil(textSize.height)
        )
    }
}

// MARK: - Hint bar (SwiftUI)

/// One instruction in the hint bar: a key cap or symbol followed by what it does.
struct OverlayHint: Hashable {
    enum Glyph: Hashable {
        case key(String)
        case symbol(String)
    }

    var glyph: Glyph
    var text: String
    /// What VoiceOver reads for this hint, e.g. "Escape: Cancel".
    var spoken: String
}

extension OverlayHint {
    static func drag(_ text: String) -> OverlayHint {
        OverlayHint(glyph: .symbol("cursorarrow.motionlines"), text: text, spoken: text)
    }

    static func click(_ text: String) -> OverlayHint {
        OverlayHint(glyph: .symbol("cursorarrow.click"), text: text, spoken: text)
    }

    static func key(_ key: String, _ text: String, spokenKey: String? = nil) -> OverlayHint {
        OverlayHint(glyph: .key(key), text: text, spoken: "\(spokenKey ?? key): \(text)")
    }

    static let escape = OverlayHint.key("Esc", "Cancel", spokenKey: "Escape")

    /// Window mode: Tab moves to the next window (Shift-Tab to the previous one).
    static let nextWindow = OverlayHint.key("Tab", "Next window")
}

struct HintBarView: View {
    let hints: [OverlayHint]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(hints, id: \.self) { hint in
                HStack(spacing: 7) {
                    glyph(hint.glyph)
                    Text(hint.text)
                        .font(.callout)
                        .foregroundStyle(.primary)
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: .capsule)
        .padding(12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hints.map(\.spoken).joined(separator: ". "))
    }

    @ViewBuilder
    private func glyph(_ glyph: OverlayHint.Glyph) -> some View {
        switch glyph {
        case .key(let key):
            Text(key)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
                )
        case .symbol(let name):
            Image(systemName: name)
                .font(.callout)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
        }
    }
}

/// A hosting view that never takes the mouse (for informational HUDs over the selection overlay).
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Shows a hint bar at the bottom centre of an overlay view and fades it out after a few seconds.
@MainActor
final class HintPresenter {
    private var host: PassthroughHostingView<HintBarView>?
    private weak var container: NSView?
    private var hideWork: DispatchWorkItem?

    func show(_ hints: [OverlayHint], in view: NSView, bottomInset: CGFloat, duration: TimeInterval = 4) {
        hideWork?.cancel()
        if container !== view {
            host?.removeFromSuperview()
            host = nil
        }
        let host = self.host ?? PassthroughHostingView(rootView: HintBarView(hints: hints))
        host.rootView = HintBarView(hints: hints)
        host.sizingOptions = [.intrinsicContentSize]
        if host.superview !== view { view.addSubview(host) }
        self.host = host
        container = view

        let size = host.fittingSize
        host.frame = CGRect(
            x: ((view.bounds.width - size.width) / 2).rounded(),
            y: max(bottomInset, 0).rounded(),
            width: size.width,
            height: size.height
        )
        host.alphaValue = 1
        host.isHidden = false

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hide(animated: true) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func hide(animated: Bool) {
        hideWork?.cancel()
        hideWork = nil
        guard let host, !host.isHidden else { return }
        let duration = animated ? Motion.duration(0.35) : 0
        if duration == 0 {
            host.isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            host.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if host.alphaValue == 0 { host.isHidden = true }
            }
        })
    }

    func tearDown() {
        hideWork?.cancel()
        hideWork = nil
        host?.removeFromSuperview()
        host = nil
    }
}

// MARK: - Selection chrome (CALayers)

/// The dimming mask, selection outline, resize handles and window highlight, drawn with lightweight
/// shape layers so moving the mouse never redraws the full-resolution screen image.
@MainActor
final class SelectionChrome {
    private let dim = CAShapeLayer()
    private let outerLine = CAShapeLayer()
    private let innerLine = CAShapeLayer()
    private let handles = CAShapeLayer()
    private let highlight = CAShapeLayer()
    private var bounds: CGRect = .zero
    private var scale: CGFloat = 2

    private var lastSelection: CGRect?? = .none
    private var lastDimAll = false
    private var lastHighlight: CGRect?? = .none
    private var lastHandles = false

    init() {
        for layer in [dim, highlight, outerLine, innerLine, handles] {
            layer.actions = OverlayView.noActions
            layer.fillColor = nil
            layer.strokeColor = nil
        }
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(OverlayStyle.dimAlpha).cgColor

        outerLine.strokeColor = NSColor.black.withAlphaComponent(0.6).cgColor
        innerLine.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor

        handles.fillColor = NSColor.white.cgColor
        handles.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
        handles.lineWidth = 1
        handles.shadowColor = NSColor.black.cgColor
        handles.shadowOpacity = 0.25
        handles.shadowRadius = 1.5
        handles.shadowOffset = CGSize(width: 0, height: -0.5)

        let accent = NSColor.controlAccentColor
        highlight.fillColor = accent.withAlphaComponent(0.22).cgColor
        highlight.strokeColor = accent.withAlphaComponent(0.95).cgColor
        highlight.lineWidth = 2
    }

    func install(in root: CALayer, bounds: CGRect, scale: CGFloat) {
        self.bounds = bounds
        self.scale = max(scale, 1)
        for layer in [dim, highlight, outerLine, innerLine, handles] {
            layer.frame = bounds
            layer.contentsScale = self.scale
            root.addSublayer(layer)
        }
        // 1-pixel lines, whatever the display's scale.
        innerLine.lineWidth = 1 / self.scale
        outerLine.lineWidth = 1 / self.scale
    }

    /// Shows `selection` (view-local) with everything outside it dimmed; nil hides it. `dimAll` dims the
    /// whole view (used on other screens while a selection is being drawn elsewhere). `showHandles` adds
    /// the resize handles of an adjustable selection.
    func setSelection(_ selection: CGRect?, dimAll: Bool = false, showHandles: Bool = false) {
        guard lastSelection != .some(selection) || lastDimAll != dimAll || lastHandles != showHandles else { return }
        lastSelection = .some(selection)
        lastDimAll = dimAll
        lastHandles = showHandles

        if let r = selection {
            let mask = CGMutablePath()
            mask.addRect(bounds)
            mask.addRect(r)
            dim.path = mask
            dim.isHidden = false
            let px = 1 / scale
            innerLine.path = CGPath(rect: r.insetBy(dx: -px / 2, dy: -px / 2), transform: nil)
            outerLine.path = CGPath(rect: r.insetBy(dx: -px * 1.5, dy: -px * 1.5), transform: nil)
            innerLine.isHidden = false
            outerLine.isHidden = false
        } else {
            dim.path = CGPath(rect: bounds, transform: nil)
            dim.isHidden = !dimAll
            innerLine.isHidden = true
            outerLine.isHidden = true
        }

        if showHandles, let r = selection {
            let path = CGMutablePath()
            let d: CGFloat = 9
            for handle in SelectionMath.Handle.allCases {
                let c = handle.point(in: r)
                path.addEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
            }
            handles.path = path
            handles.isHidden = false
        } else {
            handles.isHidden = true
        }
    }

    /// Accent-tinted highlight over a hovered window (view-local), or nil.
    func setHighlight(_ rect: CGRect?) {
        guard lastHighlight != .some(rect) else { return }
        lastHighlight = .some(rect)
        guard let rect else {
            highlight.isHidden = true
            return
        }
        let r = rect.insetBy(dx: 1, dy: 1)
        let radius = min(12, r.width / 4, r.height / 4)
        highlight.path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        highlight.isHidden = false
    }

    /// Re-resolves colours (accent / contrast settings can change while the overlay is up).
    func refreshColors() {
        dim.fillColor = NSColor.black.withAlphaComponent(OverlayStyle.dimAlpha).cgColor
        let accent = NSColor.controlAccentColor
        highlight.fillColor = accent.withAlphaComponent(0.22).cgColor
        highlight.strokeColor = accent.withAlphaComponent(0.95).cgColor
    }
}
