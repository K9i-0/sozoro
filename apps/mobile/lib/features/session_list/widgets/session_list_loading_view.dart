import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../bots/bot_list.dart';
import 'section_header.dart';

/// Loading state shared by Bridge connection and initial session list fetches.
class SessionListLoadingView extends StatelessWidget {
  const SessionListLoadingView({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    final l = AppLocalizations.of(context);

    return ListView(
      key: const ValueKey('session_list_loading'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      children: [
        BotStories(embedded: embedded),
        SectionHeader(
          icon: Icons.history,
          label: l.recentSessions,
          color: color,
        ),
        const SizedBox(height: 8),
        const SessionListLoadingStatus(),
        const SizedBox(height: 12),
        const SessionListSkeleton(),
      ],
    );
  }
}

/// Visible and screen-reader friendly description of the loading state.
class SessionListLoadingStatus extends StatelessWidget {
  const SessionListLoadingStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context);

    return Semantics(
      liveRegion: true,
      label: l.loadingSessions,
      excludeSemantics: true,
      child: Row(
        key: const ValueKey('session_list_loading_status'),
        children: [
          Icon(Icons.sync, size: 16, color: colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l.loadingSessions,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shimmer placeholder list that mimics `RecentSessionCard` widgets.
class SessionListSkeleton extends StatefulWidget {
  const SessionListSkeleton({super.key, this.itemCount = 5});

  final int itemCount;

  /// Resolves shimmer base and highlight colors from [theme] rather than
  /// platform brightness so a manual light/dark choice is always respected.
  static ({Color base, Color highlight}) shimmerColorsFor(ThemeData theme) {
    final cs = theme.colorScheme;
    if (theme.brightness == Brightness.dark) {
      return (
        base: Color.lerp(
          cs.surfaceContainerHigh,
          cs.surfaceContainerHighest,
          0.45,
        )!,
        highlight: Color.lerp(
          cs.surfaceContainerHigh,
          cs.surfaceContainerHighest,
          0.85,
        )!,
      );
    }
    return (base: cs.surfaceContainer, highlight: cs.surfaceContainerLow);
  }

  @override
  State<SessionListSkeleton> createState() => _SessionListSkeletonState();
}

class _SessionListSkeletonState extends State<SessionListSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  static const _cardSpecs = [
    _SkeletonCardSpec(
      titleFactor: 0.58,
      bodyFactor: 0.90,
      badgeWidth: 82,
      dateWidth: 36,
    ),
    _SkeletonCardSpec(
      titleFactor: 0.74,
      bodyFactor: 0.78,
      badgeWidth: 98,
      dateWidth: 40,
    ),
    _SkeletonCardSpec(
      titleFactor: 0.46,
      bodyFactor: 0.94,
      badgeWidth: 72,
      dateWidth: 34,
    ),
    _SkeletonCardSpec(
      titleFactor: 0.66,
      bodyFactor: 0.82,
      badgeWidth: 90,
      dateWidth: 42,
    ),
    _SkeletonCardSpec(
      titleFactor: 0.52,
      bodyFactor: 0.72,
      badgeWidth: 78,
      dateWidth: 36,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final colors = SessionListSkeleton.shimmerColorsFor(theme);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final borderColor = colorScheme.outlineVariant.withValues(alpha: 0.45);

    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final LinearGradient? gradient;
            if (disableAnimations) {
              gradient = null;
            } else {
              final dx = -2.0 + 4.0 * _controller.value;
              gradient = LinearGradient(
                begin: AlignmentDirectional(dx - 1.0, -0.2),
                end: AlignmentDirectional(dx + 1.0, 0.2),
                colors: [colors.base, colors.highlight, colors.base],
                stops: const [0.1, 0.5, 0.9],
              );
            }
            return Column(
              children: [
                for (var i = 0; i < widget.itemCount; i++)
                  _SkeletonSessionCard(
                    spec: _cardSpecs[i % _cardSpecs.length],
                    cardColor: colorScheme.surfaceContainerHigh,
                    borderColor: borderColor,
                    boneColor: colors.base,
                    gradient: gradient,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SkeletonCardSpec {
  const _SkeletonCardSpec({
    required this.titleFactor,
    required this.bodyFactor,
    required this.badgeWidth,
    required this.dateWidth,
  });

  final double titleFactor;
  final double bodyFactor;
  final double badgeWidth;
  final double dateWidth;
}

class _SkeletonSessionCard extends StatelessWidget {
  const _SkeletonSessionCard({
    required this.spec,
    required this.cardColor,
    required this.borderColor,
    required this.boneColor,
    required this.gradient,
  });

  final _SkeletonCardSpec spec;
  final Color cardColor;
  final Color borderColor;
  final Color boneColor;
  final LinearGradient? gradient;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 0),
      elevation: 0,
      color: cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: borderColor, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title row: session name + pin button slot
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FractionallySizedBox(
                      widthFactor: spec.titleFactor,
                      child: _SkeletonBone(
                        height: 14,
                        borderRadius: 4,
                        color: boneColor,
                        gradient: gradient,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 28,
                  height: 18,
                  child: Center(
                    child: _SkeletonBone(
                      width: 15,
                      height: 15,
                      borderRadius: 4,
                      color: boneColor,
                      gradient: gradient,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            // Single-line secondary body preview
            FractionallySizedBox(
              widthFactor: spec.bodyFactor,
              child: _SkeletonBone(
                height: 12.5,
                borderRadius: 4,
                color: boneColor,
                gradient: gradient,
              ),
            ),
            const SizedBox(height: 7),
            // Compact footer: project badge + timestamp
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _SkeletonBone(
                  width: spec.badgeWidth,
                  height: 18,
                  borderRadius: 5,
                  color: boneColor,
                  gradient: gradient,
                ),
                const Spacer(),
                _SkeletonBone(
                  width: spec.dateWidth,
                  height: 11,
                  borderRadius: 4,
                  color: boneColor,
                  gradient: gradient,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonBone extends StatelessWidget {
  const _SkeletonBone({
    this.width = double.infinity,
    required this.height,
    required this.borderRadius,
    required this.color,
    this.gradient,
  });

  final double width;
  final double height;
  final double borderRadius;
  final Color color;
  final LinearGradient? gradient;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: gradient == null ? color : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(borderRadius),
        ),
      ),
    );
  }
}
