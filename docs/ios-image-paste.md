# iOS image paste

iOS 16+ prompts for permission when an app reads another app's clipboard
programmatically. An unclassified custom menu item that subsequently calls
`SystemClipboard.read()` still takes that path, even in a native context menu.

There are two native paste paths:

- The attachment menu embeds `UIPasteControl` directly across the clipboard row
  as a full-width capsule button, and styles the sibling gallery and sketch
  actions as matching centered capsule buttons using the same surface fill,
  height, and Cupertino icon styling. `UIPasteControl`'s standard label and icon
  are centered because UIKit ignores content alignment on this control, so
  aligning the surrounding sheet to the native control keeps the three choices
  visually unified while preserving direct taps across the full row with no
  synthetic action or enlarged invisible hit target. A tap attaches immediately
  without an intermediate sheet.
- Long-press **Paste Image** uses a native `UIEditMenuInteraction` action with
  `UIAction.Identifier.paste`. Tapping that item attaches immediately, with no
  intermediate sheet. UIKit's suggested text actions remain in the menu.

Flutter's custom system-menu items currently use an unclassified `UIAction`
(`identifier: nil`), which does not identify the callback as a secure paste.
The dedicated image menu therefore attaches its own edit-menu interaction to the
active `UITextInput` responder using public UIKit APIs. It captures item providers
synchronously inside the `.paste` action, before returning to Dart. Request IDs
cancel obsolete menus/reads; closing the toolbar or leaving the route rejects
late results. No Flutter engine patch, swizzling, or hidden-button activation is
used. Text-only clipboards continue to use Flutter's `SystemContextMenu`.

Apple DTS confirms secure paste for taps on a `.paste` menu action, but notes that
sliding a held finger to the action or selecting it with a keyboard can still
show permission prompts. This is not a promise to suppress prompts for every
input gesture or OS version.

The native button declares GIF, WebP, PNG and JPEG in its paste configuration.
Both paths share an item-provider reader that loads the first supported item
from the `NSItemProvider` objects delivered to
`paste(itemProviders:)` (button) or the `.paste` action (menu), preserving the
preferred original representation. The button must not re-read `UIPasteboard`;
the menu must capture providers inside its native paste action. The
platform-view-specific
method channel returns `{bytes, mimeType}` or an error event. Disposing the Dart
widget removes its handler, and native loading uses a weak reference. The widget
also rejects events as soon as its route is no longer current, including during
the dismiss animation, so closing the sheet cannot attach a late image or pop
the underlying chat route. Duplicate delivery is suppressed. The
composer additionally checks the captured session and the five-image limit, and
uses the existing draft persistence path.

`ccpocket/clipboard.supportsPasteControl` gates view creation. iOS 15 and old
native runners missing this method retain the previous explicit paste action.
Other capability/read errors do not fall back to a direct clipboard read. The
image-availability probe remains metadata-only. The OS control itself manages
enabled state when the clipboard changes. Android/desktop behavior is unchanged.

This requires a new iOS native build for the new behavior; a Dart-only OTA update
on an older runner retains the old behavior. Permission-dialog colors belong to
iOS. The new app-owned paste control uses the Flutter theme's primary colors.

References:
- [Apple UIPasteControl](https://developer.apple.com/documentation/uikit/uipastecontrol)
- [Apple DTS: secure paste menu actions and gesture limitations](https://developer.apple.com/forums/thread/823447)
- [Flutter iOS platform views](https://docs.flutter.dev/platform-integration/ios/platform-views)

Verification should cover a clipboard image copied in another app with paste
permission still set to Ask, text-only/empty clipboard, cancellation during
loading, repeated taps, five-image limit, session changes, and old-runner fallback.
Mocked channel/widget tests cannot prove that iOS suppresses its permission alert.

## Device check

Install a new native build, with **Paste from Other Apps** left at **Ask** in
iOS Settings. Copy a screenshot in another app, then open the chat attachment
menu and tap the embedded system **Paste** button once.
Expect one image attachment, a closed sheet, and no permission alert. Repeat
through long-press **Paste Image**: lift the finger after opening the menu, then
tap the item. Expect immediate attachment with no extra sheet. With only text
on the clipboard, the image paste
control should be disabled while normal text paste still works.

The Flutter tests cover method-channel delivery, duplicates, errors/retry,
old-runner/iOS fallback, cancellation during the sheet's reverse animation, and
direct context-menu delivery/cancellation without an intermediate sheet.
RunnerTests exercise native item-provider loading and format preservation without
reading the real clipboard. Simulator UI inspection covers native-control layout;
the cross-app permission behavior still needs the device check above.

On the iOS 27 simulator, the direct menu appeared without an intermediate sheet,
but displayed **Paste** rather than the requested **Paste Image** title. Native
tests confirm the action retains its supplied title and `.paste` identifier;
presentation-time title handling has not been established. Actual native item
selection, image delivery, and alert suppression still require the device check.

### Device result (2026-12-10)

Checked on an iPad mini (A20 Pro) running iPadOS 27.2.1, with a profile build of
`60aef889`. The image was copied in Safari (long-press an image, **Copy**). Taps
were synthesized by XCUITest, not made by a finger. Alerts were checked by
querying the app and SpringBoard 1.5 seconds after each tap.

- **Attachment menu**: one tap on the embedded **Paste** control closed the
  sheet and attached one image. No permission alert appeared.
- **Long-press menu**: the `.paste` action attached one image with no
  intermediate sheet. No permission alert appeared.
- The long-press item is titled **Paste** on a device too, not **Paste Image**.
  UIKit's own text paste action is in the same menu, so the menu shows two
  identical **Paste** items side by side. The image one was on the left.
- The app's page in iOS Settings had no **Paste from Other Apps** row.

Not checked:

- A control: the same clipboard read through the old direct path, to confirm
  that it does raise the alert on this device. Without it, the result shows
  only that these two paths raise no alert.
- A finger tap, sliding to the item, or selecting it with a hardware keyboard.
- A clipboard that holds only an image. Safari's image copy also carries the
  URL as a string.
- An iPhone.

## iOS 27 keyboard paste suggestions (2026-09-22, updated 2026-12-10)

The keyboard's image paste suggestion is a separate entry point from our custom
long-press menu. It is still unsupported: text pastes from the suggestion, an
image does not. Tracked in
[#255](https://github.com/K9i-0/sozoro/issues/255).

The Flutter iOS embedder only enables `paste:` when the clipboard has strings,
and its `paste:` implementation inserts strings only. This was found on Flutter
3.47.4 and is unchanged in 3.50.2, the SDK this repository uses
([`canPerformAction:withSender:`](https://github.com/flutter/flutter/blob/7ba05ddf9b7af365a5d690bd7c42718d74a17a75/engine/src/flutter/shell/platform/darwin/ios/framework/Source/FlutterTextInputPlugin.mm#L1418-L1422),
[`paste:`](https://github.com/flutter/flutter/blob/7ba05ddf9b7af365a5d690bd7c42718d74a17a75/engine/src/flutter/shell/platform/darwin/ios/framework/Source/FlutterTextInputPlugin.mm#L1447-L1452)).
Adding a Dart `contentInsertionConfiguration` callback alone does not supply the
missing iOS engine implementation.

### Upstream status

[Flutter PR #192896](https://github.com/flutter/flutter/pull/192896) (created
2026-09-16) set out to enable accepted non-text clipboard types and forward
image data through the existing `contentInsertionConfiguration` API. We deferred
an app-specific fix while it was under review.

**It was closed without merging on 2026-12-04.** The reviewers could not match
the code to the claims in its description: the long-press menu claim was not in
the diff, and in their manual test the change worked on an iPad but not on an
iPhone. They did not reject the feature, and invited a resubmission with
verified claims and before/after recordings. As checked on 2026-12-10:

- No successor PR was found.
- The tracking issue
  [#132577](https://github.com/flutter/flutter/issues/132577) is open and has
  not been updated since 2026-09-16.
- Why the patch failed on an iPhone is not explained in the PR.

So no upstream fix is on the way, and a Flutter SDK upgrade will not change this
behavior.

### Options

No direction has been chosen. No application behavior was changed for this
finding.

- **Wait for a new upstream PR.** Once one reaches the selected Flutter SDK, add
  `ContentInsertionConfiguration` to the composer, restrict accepted MIME types,
  and route `onContentInserted` bytes through the existing attachment/session/
  five-image-limit checks. An SDK upgrade alone will not wire that callback.
  #192896 transported bytes as JSON numbers; upstream #188977 / #189335 track
  that performance concern.
- **Intercept in the app.** This means overriding `paste:` and
  `canPerformAction:withSender:` on Flutter's native text input responder. The
  long-press path deliberately avoids engine patches and swizzling (see above),
  so this would be a change of policy.

Either way, verify the actual keyboard suggestion on iOS 27 on both an iPhone
and an iPad, alongside ordinary text paste, long-press image paste, permission
behavior, and large-image performance.
