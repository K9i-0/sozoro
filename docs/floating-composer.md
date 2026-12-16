# Floating keyboard composer and frosted input

The chat composer follows iPad floating (undocked / split) keyboards, and it is
drawn as frosted glass over the chat in every mode.

## Why a native channel

Flutter reports `viewInsets.bottom == 0` for iPad floating keyboards. The engine
(`FlutterKeyboardInsetManager`) only insets docked keyboards, and it ignores
the frame notifications sent while the keyboard is dragged. This is by design,
not a bug: the class comment says floating keyboards are ignored so that they
hover over the Flutter content without resizing the layout. Dart cannot find a
floating keyboard on its own.

The class lived in `FlutterKeyboardInsetManager.mm` on Flutter 3.47.9, the SDK
in use when this was built (2026-11-06). Since 3.50 it is in
[`KeyboardInsetManager.swift`](https://github.com/flutter/flutter/blob/7ba05ddf9b7af365a5d690bd7c42718d74a17a75/engine/src/flutter/shell/platform/darwin/ios/framework/Source/KeyboardInsetManager.swift#L45-L49),
with the same behavior.

`AppDelegate.swift` registers `FloatingKeyboardTracker` on the event channel
`ccpocket/floating_keyboard`. On the first listen, it adds an invisible view to
the Flutter view and pins it to `keyboardLayoutGuide` with
`followsUndockedKeyboard = true` (iOS 15+, the app's minimum). UIKit updates the
guide on every frame while the keyboard is dragged (about 16 ms apart on an
iPad mini). Each event is `{x, y, w, h, viewW, viewH}` in the Flutter view's
logical points.

`FloatingKeyboardService` (Dart) publishes a frame only while it is floating:
it is taller than 40 pt, and it either stops short of the bottom edge of the
view or is narrower than the view
(`height > 40 && (bottom < viewH - 1 || width < viewW - 1)`). If the keyboard is
hidden, only the bottom safe-area strip is left, and a docked keyboard spans the
full width at the bottom. Neither counts as floating.

### Compatibility

- Android, desktop and web never subscribe. They always use the docked layout.
- If the native tracker is missing, the listen fails, the error is swallowed,
  and the layout stays docked.

## Layout (`FloatingComposerLayout`)

Bot chat and the Claude and Codex session screens share a
`CustomMultiChildLayout` with three slots.

- The content holds the chat history.
- The bottom bars show session activity, background tasks, Codex recovery and goals.
- The composer holds the Bot input or the session's queued input panel and
  `ChatInputWithOverlays`.

The composer always stays in the same tree position, so the draft, the
attachments and the overlay state survive mode changes. Two things to keep in
mind when changing it:

- **Visual changes must not change the widget structure.** Any change of
  widget type or tree shape rebuilds the text field, which drops focus and
  closes the keyboard.
- **Changes to `initState` or fields need a hot restart.** A hot reload keeps
  stale closures.

| Mode | Content | Bars | Composer |
|---|---|---|---|
| Docked (default) | Full height, behind the bars and the composer | Above the composer | Bottom |
| Floating keyboard and composer focused | Down to the bars | Bottom | Just above the keyboard (vertical only, full pane width) |
| No composer (approval / AskUserQuestion) | Down to the bars | Bottom | — |

- The content receives `FloatingComposerStatus.obscuredBottom`. The message
  list adds it to its bottom padding, so the newest message stays reachable
  while older ones scroll behind the glass. The scroll-to-bottom button is
  offset by the same amount.
- While a slash, `$` or `@` completion is open, the floating composer stays at
  least 228 pt below the top, so the options (which grow upward) stay visible.
- On mobile, scrolling through history by touch or mouse wheel dismisses
  the docked or floating keyboard and keeps the draft. Programmatic scrolling
  and incoming messages leave the keyboard and text composition alone.
- Scrolling can hide the header and its top overlays, even with a draft.
  The composer and bottom bars stay visible. When the floating keyboard
  closes, the composer docks at the bottom.
- Tapping the chat area or swiping the composer down also closes a floating
  keyboard. Taps on inner buttons and links still win.

### Short windows

A phone in landscape with the keyboard up leaves the layout about 50 pt (a
folded Pixel 9 Pro Fold: 994.5 x 443.1 dp, 260.9 for the keyboard, the rest for
the status bar and the app bar). The composer is about 112 pt tall, so its
column used to overflow there. `_FloatingComposerFrame` now always wraps the
composer in a `SingleChildScrollView`: the text field stays in view and nothing
overflows. With room to spare the scroll view has no extent and takes no drags.
It is always in the tree, so a keyboard that opens does not rebuild the field.

The tool row with the send button is out of view in that pose until the
keyboard closes. Making room for it (hiding the app bar on short windows) is
not done.

## Frosted glass

`_FloatingComposerFrame` draws a `BackdropFilter` blur and a gradient tint. The
values live in `ComposerGlassStyle` (the "Clear" preset chosen on device:
light 0.30 / 0.40, dark 0.05 / 0.18, blur 20). Fields and buttons inside use
`FrostedComposer.fill`, which applies 72% opacity.

The blur is always clipped to the composer: an unclipped `BackdropFilter`
blurs the whole screen. The docked glass draws only a top edge.
