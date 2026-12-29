import 'package:material_ui/material_ui.dart';

import 'frosted_composer.dart';

class FrostedActionButton extends StatelessWidget {
  const FrostedActionButton({
    super.key,
    this.tapKey,
    this.label,
    required this.onPressed,
    required this.child,
    this.enabled = true,
    this.onLongPress,
    this.active = false,
  });

  static const dimension = 44.0;

  final Key? tapKey;
  final String? label;
  final VoidCallback? onPressed;
  final Widget child;
  final bool enabled;
  final VoidCallback? onLongPress;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final useBlur = shouldUseLiveBackdropBlur(context);

    final buttonSurface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: !enabled
            ? cs.surfaceContainerHigh.withValues(alpha: useBlur ? 0.36 : 0.76)
            : useBlur
            ? null
            : nonBlurredChromeSurfaceColor(cs),
        gradient: enabled && useBlur
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: isDark ? 0.14 : 0.65),
                  (isDark ? cs.surfaceContainerHigh : cs.surface).withValues(
                    alpha: isDark ? 0.48 : 0.72,
                  ),
                ],
              )
            : null,
        border: Border.all(
          color: !enabled
              ? cs.onSurface.withValues(alpha: 0.07)
              : useBlur
              ? Colors.white.withValues(alpha: isDark ? 0.14 : 0.55)
              : nonBlurredChromeBorderColor(cs, isDark: isDark),
        ),
        boxShadow: !enabled || (!useBlur && flattenNonBlurredChromeShadows)
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.10),
                  blurRadius: useBlur ? 18 : 10,
                  offset: Offset(0, useBlur ? 8 : 4),
                ),
              ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: tapKey,
          mouseCursor: enabled ? null : SystemMouseCursors.basic,
          onTap: enabled ? onPressed : null,
          onLongPress: enabled ? onLongPress : null,
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            width: dimension,
            height: dimension,
            child: Center(
              child: IconTheme.merge(
                data: IconThemeData(
                  size: 24,
                  color: !enabled
                      ? cs.onSurface.withValues(alpha: 0.24)
                      : active
                      ? cs.primary
                      : isDark
                      ? Colors.white.withValues(alpha: 0.92)
                      : cs.onSurface.withValues(alpha: 0.78),
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        // Cover the full tap area, including the clipped corners.
        child: Listener(
          behavior: enabled
              ? HitTestBehavior.deferToChild
              : HitTestBehavior.opaque,
          child: useBlur
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: BackdropFilter.grouped(
                    filter: floatingChromeBlurFilter,
                    child: buttonSurface,
                  ),
                )
              : buttonSurface,
        ),
      ),
    );
  }
}
