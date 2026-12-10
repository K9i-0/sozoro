import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The orientations Android maps to `SCREEN_ORIENTATION_USER`: follow the
/// user's rotation setting, lock nothing.
const _androidUserOrientations = [
  DeviceOrientation.portraitUp,
  DeviceOrientation.landscapeLeft,
  DeviceOrientation.landscapeRight,
];

/// Applies [orientations], or releases the lock when the list is empty.
Future<void> applyPreferredOrientations(
  List<DeviceOrientation> orientations, {
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) {
  if (orientations.isEmpty) {
    return clearPreferredOrientations(platform: platform, isWeb: isWeb);
  }
  return SystemChrome.setPreferredOrientations(orientations);
}

/// Releases an orientation lock set with [SystemChrome.setPreferredOrientations].
///
/// On Android the release goes through `SCREEN_ORIENTATION_USER` first. On a
/// display wider than 600dp (the inner display of a foldable) Android ignores
/// orientation requests, and it also drops a change from a fixed orientation
/// straight to unspecified while still recording the fixed one. The stale
/// request then locks the cover display once the device is folded, and a
/// second release does nothing because `Activity.setRequestedOrientation`
/// skips a value equal to the last one it was given. A change to
/// `SCREEN_ORIENTATION_USER` and from there to unspecified is recorded on
/// both displays (Android 16 emulator, Pixel 9 Pro Fold, 2026-12-10).
Future<void> clearPreferredOrientations({
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) async {
  final target = platform ?? defaultTargetPlatform;
  if (!isWeb && target == TargetPlatform.android) {
    await SystemChrome.setPreferredOrientations(_androidUserOrientations);
  }
  await SystemChrome.setPreferredOrientations(const []);
}
