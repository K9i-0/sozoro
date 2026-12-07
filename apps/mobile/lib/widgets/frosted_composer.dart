import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../features/settings/state/settings_cubit.dart';
import '../features/settings/state/settings_state.dart'
    show defaultFrostedGlassEnabled;

/// Shared Gaussian blur sigma for grouped floating chat chrome surfaces
/// (composer, mode bar, scroll-to-bottom button).
///
/// Using an identical [ImageFilter] across every [BackdropFilter.grouped] in
/// the chat [BackdropGroup] allows Flutter's compositor (Impeller) to share
/// both the backdrop capture and blur pass across all floating chrome layers.
const double floatingChromeBlurSigma = 20;

/// Cached [ImageFilter] shared across grouped floating chat chrome widgets.
final ImageFilter floatingChromeBlurFilter = ImageFilter.blur(
  sigmaX: floatingChromeBlurSigma,
  sigmaY: floatingChromeBlurSigma,
);

/// Platform default for whether floating chat chrome (composer, mode bar,
/// scroll-to-bottom button) uses real-time `BackdropFilter(ImageFilter.blur)`
/// over live scrolling content.
///
/// Disabled by default on Android, where stacked live Gaussian blurs over
/// scrolling text under Impeller/Vulkan increase mobile GPU load and battery
/// usage; users can override this in Appearance settings. Widgets with a
/// [BuildContext] should call [shouldUseLiveBackdropBlur].
bool get useLiveBackdropBlur => defaultFrostedGlassEnabled;

/// Selects only [SettingsState.frostedGlassEnabled] from [SettingsCubit],
/// falling back to [useLiveBackdropBlur] when no [SettingsCubit] ancestor is
/// mounted (such as standalone widget tests).
bool shouldUseLiveBackdropBlur(BuildContext context) {
  try {
    return context.select<SettingsCubit, bool>(
      (cubit) => cubit.state.frostedGlassEnabled,
    );
  } on ProviderNotFoundException {
    return useLiveBackdropBlur;
  }
}

/// Solid elevated surface color for floating chat chrome when live backdrop
/// blur is disabled.
///
/// Without Gaussian blur, even subtle translucency (e.g. 0.94–0.96 alpha) lets
/// sharp high-contrast chat glyphs bleed through dark OLED surfaces and compete
/// with foreground icons. A fully opaque elevated surface with a subtle
/// hairline border eliminates ghost text while keeping floating depth and
/// avoiding alpha-blended overdraw.
Color nonBlurredChromeSurfaceColor(ColorScheme colorScheme) =>
    colorScheme.surfaceContainerHigh;

/// Subtle hairline border color for non-blurred floating chat chrome.
Color nonBlurredChromeBorderColor(
  ColorScheme colorScheme, {
  required bool isDark,
}) => colorScheme.outlineVariant.withValues(alpha: isDark ? 0.75 : 0.9);

/// Whether non-blurred floating chat chrome should drop blurred [BoxShadow]
/// layers in favor of crisp hairline borders.
///
/// On Android (Impeller/Vulkan), static `BoxShadow` blurs are re-executed on
/// every animated or scrolled frame. Dropping them when live backdrop blur is
/// disabled reduces per-frame GPU work while keeping iOS/macOS unchanged.
bool get flattenNonBlurredChromeShadows =>
    defaultTargetPlatform == TargetPlatform.android;

/// Look of the frosted chat composer: clearly see-through, with a strong
/// blur so text behind it stays unreadable.
@immutable
class ComposerGlassStyle {
  const ComposerGlassStyle({
    this.lightTopAlpha = 0.30,
    this.lightBottomAlpha = 0.40,
    this.darkTopAlpha = 0.05,
    this.darkBottomAlpha = 0.18,
    this.blurSigma = floatingChromeBlurSigma,
    this.fillOpacity = 0.72,
  });

  /// Gradient alphas of the glass (top-left white highlight, bottom-right
  /// surface tint) per brightness.
  final double lightTopAlpha;
  final double lightBottomAlpha;
  final double darkTopAlpha;
  final double darkBottomAlpha;

  final double blurSigma;

  /// Opacity of field and button fills on the glass: translucent enough to
  /// blend in, opaque enough to keep text and icons readable.
  final double fillOpacity;
}

/// Marks a composer subtree drawn on frosted glass (the chat shows through
/// behind it). Opaque fills inside should use [fill] to let it show slightly.
class FrostedComposer extends InheritedWidget {
  const FrostedComposer({
    super.key,
    required this.enabled,
    this.fillOpacity = 0.72,
    required super.child,
  });

  final bool enabled;
  final double fillOpacity;

  static FrostedComposer? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FrostedComposer>();

  static bool of(BuildContext context) => _of(context)?.enabled ?? false;

  /// [color] as-is, or slightly translucent inside a frosted composer.
  static Color fill(BuildContext context, Color color) {
    final scope = _of(context);
    if (scope == null || !scope.enabled) return color;
    return color.withValues(alpha: color.a * scope.fillOpacity);
  }

  @override
  bool updateShouldNotify(FrostedComposer oldWidget) =>
      oldWidget.enabled != enabled || oldWidget.fillOpacity != fillOpacity;
}
