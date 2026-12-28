import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../models/messages.dart';

/// Claude badge accent in light mode (deep Ember tuned for WCAG AA contrast on
/// tinted light badges while staying cohesive with `colorScheme.primary`).
const claudeAccentLight = Color(0xFFB83B08);

/// Codex accent (Emerald 700 / Emerald 400) — refined pine-emerald dedicated to
/// Codex, distinct from Claude's ember orange, Antigravity's blue, and neutral
/// tool/status tokens.
const codexAccentLight = Color(0xFF047857);
const codexAccentDark = Color(0xFF34D399);

/// Antigravity accent (Blue 600 / Blue 400), next to Claude's ember and
/// Codex's emerald.
const antigravityAccentLight = Color(0xFF2563EB);
const antigravityAccentDark = Color(0xFF60A5FA);

/// Copilot accent (Violet 600 / Violet 400).
const copilotAccentLight = Color(0xFF7C3AED);
const copilotAccentDark = Color(0xFFA78BFA);

/// Asset path of the monochrome SVG mark for [provider].
String providerIconAsset(Provider provider) =>
    'assets/icons/provider_${provider.value}.svg';

Color _providerAccent(ColorScheme scheme, Provider provider) {
  final dark = scheme.brightness == Brightness.dark;
  if (provider == Provider.claude) {
    return dark ? scheme.primary : claudeAccentLight;
  }
  if (provider == Provider.codex) {
    return dark ? codexAccentDark : codexAccentLight;
  }
  if (provider == Provider.antigravity) {
    return dark ? antigravityAccentDark : antigravityAccentLight;
  }
  if (provider == Provider.copilot) {
    return dark ? copilotAccentDark : copilotAccentLight;
  }
  // Space unbranded CLIs around the colour wheel. Keep their badges dark
  // on light surfaces and light on dark surfaces regardless of the hue.
  final hue = (provider.index * 137) % 360.0;
  return HSLColor.fromAHSL(1, hue, 0.65, dark ? 0.76 : 0.23).toColor();
}

/// Visual tokens for rendering provider-specific labels and badges.
class ProviderStyle {
  final Color foreground;
  final Color background;
  final Color border;
  final String iconAsset;

  const ProviderStyle({
    required this.foreground,
    required this.background,
    required this.border,
    required this.iconAsset,
  });
}

ProviderStyle providerStyleFor(BuildContext context, Provider provider) =>
    providerStyleOf(Theme.of(context).colorScheme, provider);

/// [providerStyleFor] for code that has a theme but no context.
ProviderStyle providerStyleOf(ColorScheme colorScheme, Provider provider) {
  final isDark = colorScheme.brightness == Brightness.dark;
  final accent = _providerAccent(colorScheme, provider);

  // Tune badge tint and border per brightness (and hue where needed) so all
  // providers share balanced perceived weight and WCAG AA text contrast
  // (>= 4.5:1) on both light and dark surfaces.
  final (bgAlpha, borderAlpha) = switch ((isDark, provider)) {
    (true, Provider.codex) => (0.14, 0.28),
    (true, _) => (0.15, 0.30),
    (false, Provider.antigravity) => (0.08, 0.24),
    (false, _) => (0.09, 0.24),
  };

  return ProviderStyle(
    foreground: accent,
    background: accent.withValues(alpha: bgAlpha),
    border: accent.withValues(alpha: borderAlpha),
    iconAsset: providerIconAsset(provider),
  );
}

/// Monochrome provider mark, tinted like an [Icon] by the surrounding
/// [IconTheme].
class ProviderIcon extends StatelessWidget {
  final Provider provider;
  final double? size;
  final Color? color;

  const ProviderIcon(this.provider, {super.key, this.size, this.color});

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final size = this.size ?? iconTheme.size ?? 24;
    final color =
        this.color ??
        iconTheme.color ??
        Theme.of(context).colorScheme.onSurface;
    return SvgPicture.asset(
      providerIconAsset(provider),
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => Icon(Icons.terminal, size: size, color: color),
    );
  }
}

/// Provider of a wire-format value. Missing or unknown values are Claude,
/// which is what Bridges sent before the `provider` field existed.
Provider providerFromRaw(String? provider) =>
    Provider.fromValue(provider) ?? Provider.claude;
