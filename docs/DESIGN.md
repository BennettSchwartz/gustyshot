# Design rules: Liquid Glass and the Human Interface Guidelines

GustyShot targets macOS 26 and later, so it calls the Liquid Glass APIs directly, with no
availability checks:

- SwiftUI: `.glassEffect(_:in:)`, `GlassEffectContainer`, `.glassEffectID`, `.buttonStyle(.glass)`,
  `.buttonStyle(.glassProminent)`.
- AppKit: `NSGlassEffectView`, `NSGlassEffectContainerView`.

## Where glass goes

- **Glass goes on things that float above content:**
  - capture HUDs (size badge, hint bar, magnifier rim)
  - the region picker's confirm bar
  - post-capture thumbnail controls
  - the recording control bar
  - the countdown
  - the scrolling capture panel
  - the editor's floating style bar
  - pinned-image hover controls
  - toasts
- **Glass never goes on the content itself.** Never tint or frost a screenshot. It also never goes
  on standard window backgrounds, or on other glass.
- **Group glass shapes that sit next to each other** in one `GlassEffectContainer` (SwiftUI) or
  `NSGlassEffectContainerView` (AppKit), so they blend and morph correctly.
- **Standard windows use standard chrome.** Settings, History and the Editor get a real title bar,
  `NSToolbar` or SwiftUI `.toolbar`, and `Form { }.formStyle(.grouped)`. macOS 26 renders these in
  Liquid Glass automatically. Don't fake title bars, traffic lights or toolbars.
- **Button styles follow the surface:**
  - Floating controls use `.glassProminent` for the single primary action in a group (such as
    **Record**) and `.glass` for the rest.
  - Buttons inside a glass panel use `.bordered` and `.borderedProminent`, because glass never goes
    on glass. The scrolling capture panel's Cancel and **Done** are an example.
- **Tint sparingly and with meaning.** Recording is `.red`. Don't tint everything with the accent
  colour.
- **Corner radii are concentric with their container:** inner radius = outer radius − padding.

### The welcome window

The welcome window is a deliberate exception. Its content is a single `NSGlassEffectView`, so the
desktop shows through. It is still a standard titled window: it has a real close button, and both
⌘W and Esc close it. Its buttons are standard bordered ones, never glass. Its motion only reports a
change, such as a step sliding in or an SF Symbol swapping when permission is granted. Nothing
loops or animates just for decoration.

## HIG checklist for every UI change

- **Icons.** Use SF Symbols with hierarchical or monochrome rendering. Give every icon-only button
  an `.accessibilityLabel` and a `.help("…")` tooltip. No custom bitmap icons.
- **Type and colour.**
  - Use the system font with semantic text styles (`.body`, `.headline`, `.caption`).
  - Use `monospacedDigit()` for numbers that change, such as timers and sizes.
  - Use semantic colours: `.primary`, `.secondary`, `Color(nsColor: .labelColor)` and the accent
    colour.
  - Everything must work in Light, Dark and Increase Contrast.
- **Accessibility.**
  - Every control must be reachable and usable from the keyboard.
  - Give VoiceOver meaningful labels, values and traits.
  - Announce transient results with `announceForAccessibility`.
  - Honour Reduce Motion (`Motion.reduced`, `Motion.duration`, or SwiftUI's
    `accessibilityReduceMotion`).
  - Honour Reduce Transparency. Glass adapts on its own. Custom translucent fills must fall back to
    opaque (`accessibilityReduceTransparency`, or
    `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency`).
- **Keyboard.**
  - Esc cancels any overlay or mode, and Return confirms.
  - Standard shortcuts (⌘C, ⌘S, ⇧⌘S, ⌘Z, ⇧⌘Z, ⌘W, ⌘,, Delete) mean what they mean everywhere else
    on the Mac. Never use a standard shortcut for something else.
- **Menus.**
  - Menu items use Title Case.
  - Add an ellipsis (…) only when the item opens a window or needs more input before it acts
    ("Settings…", "Save As…").
  - Show shortcuts as key equivalents.
  - Put destructive items last in their group.
- **Text.**
  - Buttons, menu items, window titles and tab names use Title Case. Checkbox and toggle labels,
    descriptions and help text use sentence case.
  - Speak plainly and avoid jargon.
  - Name the action: "Save", "Don't Save", "Cancel", not "OK", "Yes" or "No".
- **Alerts.**
  - Use alerts only for consequential decisions, such as unsaved changes or clearing history.
  - Use `NSAlert` with a specific title, informative text and verb buttons. A destructive button
    sets `hasDestructiveAction`.
  - Never alert for success. Use a `Toast` instead.
- **Windows.** Set sensible minimum sizes and remember size and position where it makes sense. ⌘W
  closes the window. Don't open windows unprompted, except onboarding on first launch.
- **Settings.** Use the conventional macOS Settings window:
  - toolbar tabs with SF Symbol icons
  - the window title is the selected tab
  - grouped forms
  - controls take effect immediately, with no Apply or OK button
- **Menu bar extra.** Use a template SF Symbol icon and a standard `NSMenu`. There's no Dock icon
  (`LSUIElement`).
- **Feedback.** Use subtle sounds (respecting the "Play sounds" setting) and toasts. No modal
  success dialogs. Never flash the screen when Reduce Motion is on.
- **Permissions.**
  - Ask only when the permission is needed, and explain why first.
  - Give a button that opens the right System Settings pane.
  - The app must keep working without the permission: menus, Settings and History all stay
    available.
