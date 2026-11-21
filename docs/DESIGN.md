# Design rules: Liquid Glass and the Human Interface Guidelines

GustyShot targets macOS 26 and later, so it calls the Liquid Glass APIs directly, with no
availability checks:

- SwiftUI: `.glassEffect(_:in:)`, `GlassEffectContainer`, `.glassEffectID`, `.buttonStyle(.glass)`,
  `.buttonStyle(.glassProminent)`.
- AppKit: `NSGlassEffectView`, `NSGlassEffectContainerView`.

## Where glass goes

- **Glass goes on things that float above content:**
  - capture HUDs (size badge, magnifier rim)
  - the region picker's confirm bar
  - the capture toolbar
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

### The capture toolbar

Record Screen opens the capture toolbar over the live screen. It follows the rules above:

- Close is a glass circle button (`.glass`, `.buttonBorderShape(.circle)`). The Microphone and
  Camera toggles use the same style. The toolbar disables a toggle while no such device is
  connected, and its tooltip then reads "No microphone" or "No camera".
- The five modes share one glass capsule, with a divider between the screenshot modes and the
  record modes. The mode buttons on it are plain, because glass never goes on glass. The selected
  mode sits on a highlight and takes the accent colour.
- Options is a glass button with a `chevron.down` that opens a standard `NSMenu` above it. The
  toolbar builds the menu each time it opens, so the device lists stay current. Its sections have
  headers, and checkmarks mark the current choices.
  - The Timer section appears in every mode. The record modes add Frame Rate and Recording.
  - Frame Rate lists the rates the recorded screen can show, and always every rate up to 60 fps.
  - Recording starts with the Microphone ▸ and Camera ▸ submenus. Each lists Default first, then
    the connected devices by name. The Camera submenu ends with the bubble sizes under a Size
    header.
  - System Audio and the two pointer toggles (Show Pointer and Highlight Clicks) close the
    Recording section.
- The primary button is `.glassProminent`. It reads Capture in the screenshot modes and Record,
  tinted red, in the record modes.
- The toolbar sits centred on its screen, with its glass 24 pt above the Dock (the bottom of the
  visible frame).

Nothing on the overlay explains how to use it. The modes carry `.help` tooltips and VoiceOver
labels, and VoiceOver help on the overlay carries the keys.

### The camera bubble

The camera bubble is content in the video. It gets no glass and stays out of capture exclusion.

- A circle shows the live camera, aspect-filled and mirrored like a selfie view. A two-tone
  hairline edge (dark outside, light inside) keeps it readable on any background, and Increase
  Contrast strengthens both halves.
- Until macOS has asked for camera access, an opaque neutral fill with the `video.fill` symbol
  stands in for the feed. It needs no Reduce Transparency fallback.
- When macOS denies or restricts camera access, the same fill shows `video.slash`, so a camera
  that's turned on always shows on screen. VoiceOver reads its value as "Access off". A recording
  leaves it out.
- It starts at the bottom-left of the area, 24 pt in, and stays clear of the menu bar and the Dock.
- Right-click or Control-click opens its menu, which lists the sizes and then Hide Camera.
- VoiceOver opens the same menu with the show-menu action. Four "Move to" corner actions replace
  dragging.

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
  - Buttons, menu items, window titles and tab names use Title Case. Checkbox labels, toggle
    labels, descriptions and help text use sentence case.
  - Speak plainly and avoid jargon.
  - Name the action on a button, such as "Save" or "Don't Save". Avoid generic answers like "OK"
    or "Yes".
- **Copy.** Keep visible copy minimal.
  - Controls get labels and short `.help` tooltips. Other text appears only where the user must
    see a state or make a real decision, such as a permission that's off, a shortcut conflict, an
    error or a destructive confirmation.
  - Capture overlays show no instructional hints or hint bars. VoiceOver help and announcements
    carry the key instructions.
  - Settings rows get no footer or subtitle that restates a control or teaches a standard Mac
    interaction.
  - A tooltip names its control and adds the shortcut if there is one, such as "Arrow (A)" or
    "Copy (⌘C)". A button that shows its title needs no tooltip. Icon-only buttons still get an
    `.accessibilityLabel` and a `.help` tooltip.
  - Don't reassure about privacy in passing. The Privacy pane and the welcome screen's permission
    step each keep one plain statement.
  - UI strings use no em dashes.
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
