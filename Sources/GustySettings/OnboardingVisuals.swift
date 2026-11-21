import AppKit
import GustyCore
import SwiftUI

// Supporting views for the welcome flow. Motion here only ever reports a change (the step
// changed, a permission was granted, a setting flipped) — nothing loops or decorates — and it
// collapses to instant changes when Reduce Motion is on.

/// Lets snapshot tests render without animation.
enum OnboardingMotion {
    nonisolated(unsafe) static var forceStatic = false

    @MainActor static var isReduced: Bool { forceStatic || Motion.reduced }
}

// MARK: - Page dots

/// ● ○ ○ — shows how far through setup you are.
struct PageDots: View {
    let count: Int
    let index: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    // Hierarchical styles follow Increase Contrast.
                    .fill(i == index ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(width: i == index ? 18 : 6, height: 6)
            }
        }
        .animation(OnboardingMotion.isReduced ? nil : .smooth(duration: 0.3), value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(index + 1) of \(count)")
    }
}

// MARK: - "Lives in the menu bar" hint

/// After setup: a popover from the menu bar icon, so people learn where the app lives.
@MainActor
enum MenuBarHint {
    private static var popover: NSPopover?
    private static var generation = 0

    static func showWhereAppLives() {
        let area = Prefs.hotkey(for: .captureArea)
        show(
            message: "GustyShot is in the menu bar",
            detail: area.map { "Press \($0.displayString) to capture an area." },
            spoken: "GustyShot is in the menu bar." + (area.map { " Press \($0.spokenDescription) to capture an area." } ?? "")
        )
    }

    static func show(message: String, detail: String?, spoken: String) {
        popover?.close()
        guard let button = AppRouter.shared.statusItemButton() else {
            // The icon is hidden (e.g. behind the notch): say where to look instead.
            Toast.show(message, symbol: "menubar.arrow.up.rectangle", duration: 4)
            return
        }
        let host = NSHostingController(rootView: MenuBarHintView(message: message, detail: detail))
        host.sizingOptions = .preferredContentSize
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !Motion.reduced
        pop.contentViewController = host
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = pop
        announceForAccessibility(spoken)

        generation += 1
        let mine = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            guard generation == mine else { return }
            popover?.close()
            popover = nil
        }
    }
}

private struct MenuBarHintView: View {
    let message: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message).font(.headline)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
