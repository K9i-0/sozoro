import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../../widgets/frosted_composer.dart';

class ScrollToBottomButton extends StatelessWidget {
  final VoidCallback onPressed;

  const ScrollToBottomButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final useBlur = useLiveBackdropBlur;

    final buttonSurface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: useBlur
            ? null
            : (isDark ? cs.surfaceContainerHigh : cs.surface).withValues(
                alpha: isDark ? 0.95 : 0.97,
              ),
        gradient: useBlur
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
          color: useBlur
              ? Colors.white.withValues(alpha: isDark ? 0.14 : 0.55)
              : cs.outlineVariant.withValues(alpha: isDark ? 0.65 : 0.85),
        ),
        boxShadow: [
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
          key: const ValueKey('scroll_to_bottom_button'),
          onTap: onPressed,
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 24,
                color: isDark
                    ? Colors.white.withValues(alpha: 0.92)
                    : cs.onSurface.withValues(alpha: 0.78),
              ),
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: Semantics(
        button: true,
        label: 'Scroll to bottom',
        child: useBlur
            ? ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: buttonSurface,
                ),
              )
            : buttonSurface,
      ),
    );
  }
}
