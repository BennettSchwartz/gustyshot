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
- **Standard windows use standard chrome.** Every standard window, such as Settings or the Editor,
  gets a real title bar and an `NSToolbar` or SwiftUI `.toolbar`. Forms use
  `Form { }.formStyle(.grouped)`. macOS 26 renders these in Liquid Glass automatically. Don't fake
  window chrome, such as title bars and toolbars.
- **Button styles follow the surface:**
  - Floating controls use `.glassProminent` for the single primary action in a group (such as
    **Record**) and `.glass` for the rest.
  - Buttons inside a glass panel use `.bordered` and `.borderedProminent`, because glass never goes
    on glass. The scrolling capture panel's Cancel and **Done** are an example. A row of choices on
    a glass capsule, such as the capture toolbar's modes or its input toggles, uses plain buttons
    instead, and the selected choice or a toggle that's on sits on a highlight.
- **Tint sparingly and with meaning.** Recording is `.red`. Don't tint everything with the accent
  colour.
- **Corner radii are concentric with their container:** inner radius = outer radius − padding.

### The capture toolbar

Capture & Record Options (⇧⌘5 with the standard keys) opens the capture toolbar over the live
screen. It behaves like the toolbar macOS shows for ⇧⌘5, and it follows the rules above:

- Close is a glass circle button (`.glass`, `.buttonBorderShape(.circle)`).
- The five modes share one glass capsule, in the macOS order: Capture Full Screen, Capture Window
  and Capture Area, a divider, then Record Full Screen and Record Area. The mode buttons on it are
  plain, because glass never goes on glass. The selected mode sits on a highlight and takes the
  accent colour.
- In the screen and window modes the pointer becomes a camera, and a click captures or records
  the screen or window under it.
- The record modes add a second glass capsule with the inputs a recording takes, separated by
  dividers:
  - The microphone and the camera each get a toggle followed by a `chevron.down` that opens their
    menu. Each menu lists None first, then the connected devices by name. The camera's menu adds
    the bubble's sizes under a Size header and, while the bubble shows, the four corners under a
    Position header. A corner moves the bubble, so it carries no checkmark.
  - System audio gets a toggle with no menu.
  - A toggle that's on shows its filled symbol in the accent colour and sits on a highlight. One
    that's off shows the slashed symbol.
  - Without a connected device the toggle dims and its tooltip says so. One that's off won't turn
    on, and one that's on stays clickable so you can turn it off. VoiceOver reads each one as a
    toggle with its state, and adds the missing device to an on state.
- Options is a glass button with a `chevron.down`. Like the device chevrons, it opens a standard
  `NSMenu` above its button (below it when the toolbar sits at the top of the screen). The
  toolbar builds each menu as it opens, so the device lists stay current. Sections have headers,
  and checkmarks mark the current choices. VoiceOver announces that each chevron opens a menu,
  and its show-menu action opens it too.
  - The Options sections follow macOS. Save to lists the save folder and Clipboard, and Other
    Location… picks another folder. Timer offers 5 Seconds and 10 Seconds, and None turns it off.
  - The Options section holds Show Floating Thumbnail and Remember Last Selection, then Show
    Mouse Pointer. The Resolution ▸ submenu ends it. The record modes add Show Mouse Clicks and
    the Frame Rate ▸ submenu before Resolution.
  - Frame Rate lists the rates the recorded screen can show, and always every rate up to 60 fps.
    Custom… follows a separator and opens an alert with a number field. Text that isn't a number
    beeps and the alert asks again. Once you set a custom rate the screen can record, the item
    reads Custom (48 fps)… and carries the checkmark.
  - Resolution offers Full and 1x for screenshots, the same setting as Settings › Capture. For
    recordings it offers Full, 2160p, 1440p, 1080p and 720p.
- The primary button is `.glassProminent` and reads Capture or Record.
- The controls use the extra-large control size, and the mode buttons and input toggles measure
  44 × 34 pt, so the bar reads at a glance.
- The toolbar sits centred on its screen, with its glass 24 pt above the Dock (the bottom of the
  visible frame). Dragging its background moves it, and it keeps that spot for next time. When a
  mode switch adds or removes the input toggles, Close and the modes stay put and the toolbar
  grows or shrinks on its trailing side.

Nothing on the overlay explains how to use it. The modes and the input toggles carry `.help`
tooltips and VoiceOver labels, and VoiceOver help on the overlay carries the keys.

### The camera bubble

The camera bubble is content in the video. It gets no glass and stays out of capture exclusion.

- A circle shows the live camera, aspect-filled and mirrored like a selfie view. A two-tone
  hairline edge (dark outside, light inside) keeps it readable on any background, and Increase
  Contrast strengthens both halves.
- Until a recording starts, an opaque neutral fill with the `video.fill` symbol stands in for the
  feed, so choosing what to record never turns the camera on. The fill needs no Reduce
  Transparency fallback.
- When macOS denies or restricts camera access, the same fill shows `video.slash`, so a camera
  that's turned on always shows on screen. VoiceOver reads its value as "Access off". A recording
  leaves it out.
- It starts at the bottom-left of the area, 24 pt in, and stays clear of the menu bar and the Dock.
- While the capture toolbar is up, the bubble moves clear of it, so the toolbar keeps its clicks.
  A recording keeps the bubble where the user last saw it.
- While you choose what to record, right-click or Control-click opens its menu, which lists the
  sizes and then Hide Camera. The video would include a menu, so during a recording the bubble
  opens none. Hide Camera then sits in the recording control bar and in the VoiceOver actions.
- VoiceOver opens the same menu with the show-menu action. Four "Move to" corner actions replace
  dragging, and the toolbar's Position items move the bubble from the keyboard. VoiceOver also
  gets an action for each size, and these actions work during a recording too.

### The welcome window

The welcome window is a deliberate exception. Its content is a single `NSGlassEffectView`, so the
desktop shows through. It is still a standard titled window: it has a real close button, and both
⌘W and Esc close it. Its buttons use the standard bordered style. Its motion only reports a change,
such as a step sliding in or an SF Symbol swapping once the user grants permission. Nothing loops
or animates just for decoration.

## HIG checklist for every UI change

- **Icons.** Use SF Symbols with hierarchical or monochrome rendering. Give every icon-only button
  an `.accessibilityLabel` and a `.help("…")` tooltip. No custom bitmap icons.
- **Type and colour.**
  - Use the system font with semantic text styles (`.title`, `.headline`, `.body`, `.caption`).
  - Use `monospacedDigit()` for numbers that change, such as timers and sizes.
  - Use semantic colours: `.primary`, `.secondary`, `Color(nsColor: .labelColor)` and the accent
    colour.
  - Everything must work in Light and Dark, with and without Increase Contrast.
- **Accessibility.**
  - Every control must be reachable and usable from the keyboard.
  - Give VoiceOver meaningful labels, values, hints and traits.
  - Announce transient results with `announceForAccessibility`.
  - Honour Reduce Motion (`Motion.reduced` and `Motion.duration`, or SwiftUI's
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
  - Buttons, menu items, window titles and tab names use Title Case.
  - Checkbox labels, toggle labels, descriptions and help text use sentence case.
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
  - Don't reassure about privacy in passing. The Privacy pane shows status rows and no prose. The
    welcome screen's permission step keeps one plain statement.
  - UI strings use no em dashes.
- **Alerts.**
  - Use alerts only for consequential decisions, such as unsaved changes or clearing history, or
    to ask for one value a menu can't list, such as a custom frame rate.
    Never alert for success. Use a `Toast` instead.
  - Use `NSAlert` with a specific title and informative text. Each button names its action with a
    verb, and a destructive button sets `hasDestructiveAction`.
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
  - Ask only when a feature needs the permission, and explain why first. Give a button that opens
    the right System Settings pane.
  - The app must keep working without the permission, with its menus and windows still available.
