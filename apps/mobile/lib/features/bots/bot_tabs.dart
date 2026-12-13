import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoIcons, CupertinoTabBar;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../widgets/frosted_composer.dart';
import 'bot_icon.dart';
import 'state/bot_cubit.dart';

class BotTabs extends StatelessWidget {
  const BotTabs({
    required this.botsFirst,
    required this.selected,
    this.onNewSession,
    super.key,
  });

  final bool botsFirst, selected;
  final VoidCallback? onNewSession;

  static const _height = 60.0;
  static const _gap = 10.0;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final attention = context.select<BotCubit, bool>(
      (c) => c.state.bots.any((b) => b.needsAttention),
    );
    final sessions = BottomNavigationBarItem(
      icon: _TabContent(
        key: const ValueKey('bot_tab_sessions'),
        icon: Icon(
          selected
              ? CupertinoIcons.chat_bubble_2
              : CupertinoIcons.chat_bubble_2_fill,
        ),
        label: l.botSessions,
      ),
    );
    final bots = BottomNavigationBarItem(
      icon: _TabContent(
        key: const ValueKey('bot_tab_bots'),
        icon: Badge(
          isLabelVisible: attention,
          child: BotIcon(selected ? BotGlyph.selected : BotGlyph.bot),
        ),
        label: 'Bots',
      ),
    );
    final colors = Theme.of(context).colorScheme;
    final useBlur = shouldUseLiveBackdropBlur(context);
    final index = selected == botsFirst ? 0 : 1;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Center(
        heightFactor: 1,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Keep both tabs centered even when the session action disappears.
            const SizedBox(width: _height + _gap),
            Flexible(
              child: _FloatingBar(
                flat: !useBlur && flattenNonBlurredChromeShadows,
                bar: CupertinoTabBar(
                  height: _height,
                  iconSize: 26,
                  border: null,
                  // A translucent CupertinoTabBar adds its own live backdrop
                  // blur, so follow the frosted glass setting like other
                  // floating chrome and stay opaque when it is off.
                  backgroundColor: useBlur
                      ? colors.surfaceContainerHigh.withValues(alpha: .86)
                      : nonBlurredChromeSurfaceColor(colors),
                  activeColor: colors.primary,
                  inactiveColor: colors.onSurface,
                  currentIndex: index,
                  items: botsFirst ? [bots, sessions] : [sessions, bots],
                  onTap: (i) =>
                      context.read<BotCubit>().selectTab((i == 0) == botsFirst),
                ),
              ),
            ),
            const SizedBox(width: _gap),
            SizedBox.square(
              dimension: _height,
              child: selected || onNewSession == null
                  ? null
                  : FloatingActionButton(
                      key: const ValueKey('new_session_fab'),
                      tooltip: l.newSession,
                      heroTag: null,
                      shape: const CircleBorder(),
                      onPressed: onNewSession,
                      child: const Icon(CupertinoIcons.plus, size: 28),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabContent extends StatelessWidget {
  const _TabContent({required this.icon, required this.label, super.key});
  final Widget icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // Balance CupertinoTabBar's 4pt bottom inset.
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(height: 1),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textScaler: MediaQuery.textScalerOf(context)
                .clamp(maxScaleFactor: 1.4),
            style: const TextStyle(
              fontSize: 11,
              height: 1.25,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _FloatingBar extends StatelessWidget {
  const _FloatingBar({required this.bar, required this.flat});

  final CupertinoTabBar bar;

  /// Drops the blurred shadow for a hairline border (see
  /// [flattenNonBlurredChromeShadows]).
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 236),
      clipBehavior: Clip.antiAlias,
      foregroundDecoration: ShapeDecoration(
        shape: StadiumBorder(
          side: flat
              ? BorderSide(
                  color: nonBlurredChromeBorderColor(
                    colors,
                    isDark: Theme.of(context).brightness == Brightness.dark,
                  ),
                )
              : BorderSide(
                  color: colors.onSurface.withValues(alpha: .09),
                  width: .5,
                ),
        ),
      ),
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        shadows: flat
            ? null
            : [
                BoxShadow(
                  color: colors.shadow.withValues(alpha: .15),
                  blurRadius: 18,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Stack(
        children: [
          bar,
          // Draw over the bar to keep the selection out of its backdrop blur.
          Positioned.fill(
            child: IgnorePointer(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: AnimatedFractionallySizedBox(
                  widthFactor: .5,
                  heightFactor: 1,
                  alignment: bar.currentIndex == 0
                      ? AlignmentDirectional.centerStart
                      : AlignmentDirectional.centerEnd,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: colors.onSurface.withValues(alpha: .08),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
