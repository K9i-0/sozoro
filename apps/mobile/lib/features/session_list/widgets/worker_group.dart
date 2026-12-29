import 'package:auto_route/auto_route.dart';
import 'package:collection/collection.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../providers/bridge_cubits.dart';
import '../../../router/app_router.dart';
import '../../../router/open_running_session.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/provider_style.dart';
import '../../../utils/session_mentions.dart';
import '../../../widgets/session_card/status_accent.dart';
import '../../../widgets/session_card/status_dot.dart';
import '../../../widgets/session_visual_status.dart';
import '../../bots/bot_avatar.dart';
import '../../bots/bot_icon.dart';
import '../../bots/bot_ui.dart';
import '../../bots/state/bot_cubit.dart';
import 'worker_visibility.dart';

/// Show the session that started a worker: its screen while it runs,
/// otherwise its conversation from the history.
void openWorkerParent(BuildContext context, WorkerOrigin origin) {
  final provider = origin.parentProvider!.value;
  final sessions = context.read<ActiveSessionsCubit?>()?.state ?? const [];
  final live = sessions
      .where(
        (s) =>
            s.id == origin.parentSessionId ||
            (origin.parentConversationId != null &&
                s.claudeSessionId == origin.parentConversationId &&
                providerFromRaw(s.provider) == origin.parentProvider),
      )
      .firstOrNull;
  if (live != null || origin.parentConversationId == null) {
    openRunningSession(
      context,
      sessionId: live?.id ?? origin.parentSessionId ?? '',
      provider: provider,
    );
    return;
  }
  AutoRouter.of(context).root.push(
    SessionLinkRoute(
      key: UniqueKey(),
      sessionId: origin.parentConversationId!,
      provider: provider,
    ),
  );
}

/// The workers one bot or session started, in one frame below whoever
/// started them. Only the top differs: the running parent, or a header for a
/// bot or an ended session.
class WorkerGroupCard extends StatelessWidget {
  const WorkerGroupCard({
    super.key,
    required this.group,
    required this.expanded,
    required this.showSummary,
    required this.unseenSessionIds,
    required this.selectedSessionId,
    required this.onToggle,
    required this.onOpenWorker,
    required this.cardBuilder,
  });

  final RunningGroup group;
  final bool expanded;

  /// False while workers are hidden: only the ones that need the user remain.
  final bool showSummary;
  final Set<String> unseenSessionIds;
  final String? selectedSessionId;
  final VoidCallback onToggle;
  final ValueChanged<SessionInfo> onOpenWorker;

  /// The full card of a member. The parent fills the top of the frame.
  final Widget Function(SessionInfo session, {bool isGroupParent}) cardBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cards = [
      for (final worker in group.workers)
        if (expanded || !showSummary || workerNeedsAttention(worker)) worker,
    ];
    final parent = group.parent;
    final borderRadius = BorderRadius.circular(sessionGroupBorderRadius);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      // Also keeps the parent inside the frame while it is swiped.
      child: ClipRRect(
        borderRadius: borderRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: borderRadius,
            border: Border.all(
              color: colors.outlineVariant.withValues(alpha: .6),
            ),
          ),
          // Ink of the header and the summary bar shows above the frame's
          // color.
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (parent != null)
                  cardBuilder(parent, isGroupParent: true)
                else
                  _OriginHeader(origin: group.origin!),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 1, 4, 3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showSummary)
                        _WorkerSummaryBar(
                          group: group,
                          expanded: expanded,
                          unseenSessionIds: unseenSessionIds,
                          selectedSessionId: selectedSessionId,
                          onToggle: onToggle,
                          onOpenWorker: onOpenWorker,
                        ),
                      for (final worker in cards) cardBuilder(worker),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Stands in for the parent's card: a bot, or a session that has ended.
class _OriginHeader extends StatelessWidget {
  const _OriginHeader({required this.origin});
  final WorkerOrigin origin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final subtle = theme.extension<AppColors>()!.subtleText;

    final Widget leading;
    final String title;
    String? suffix;
    VoidCallback? onTap;

    if (origin.bot case final origin?) {
      final state = context.watch<BotCubit?>()?.state;
      final visible = state?.visible ?? false;
      final bot = state?.bot(origin.botId);
      final deleted =
          origin.deleted || (visible && state!.loaded && bot == null);
      final name = bot?.name ?? origin.name ?? 'Bot';
      if (deleted) {
        leading = BotIcon(BotGlyph.bot, color: theme.disabledColor, size: 22);
        title = name;
        suffix = l.workerParentDeleted('');
      } else {
        leading = BotAvatar(bot: bot, size: 26, showStatus: false);
        title = name;
        if (visible) onTap = () => openBots(context, id: origin.botId);
      }
    } else {
      final provider = origin.parentProvider!;
      leading = ProviderIcon(
        provider,
        size: 18,
        color: providerStyleFor(context, provider).foreground,
      );
      title = origin.parentName ?? l.workerParentUnnamed;
      suffix = l.workerParentEnded('');
      if (origin.parentConversationId != null) {
        onTap = () => openWorkerParent(context, origin);
      }
    }

    return InkWell(
      key: const ValueKey('worker_group_header'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          // Lines up with a session card and with the summary bar.
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              SizedBox.square(dimension: 26, child: Center(child: leading)),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: suffix != null
                              ? colors.onSurfaceVariant
                              : colors.onSurface,
                        ),
                      ),
                    ),
                    // Apart from the name, so that a long one does not cut it off.
                    if (suffix != null)
                      Text(
                        suffix,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (onTap != null)
                // Opens a chat, unlike the chevron of the bar below.
                Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 18,
                  color: subtle,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Color _workerStatusColor(
  BuildContext context,
  SessionInfo session, {
  required bool unseen,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final appColors = theme.extension<AppColors>()!;
  return switch (session.visualStatus.primary) {
    _ when workerNeedsAttention(session) => appColors.statusApproval,
    SessionPrimaryStatus.needsYou => appColors.statusApproval,
    SessionPrimaryStatus.working => appColors.statusRunning,
    SessionPrimaryStatus.ready when unseen => colors.onSurface,
    SessionPrimaryStatus.ready ||
    SessionPrimaryStatus.waiting => appColors.statusIdle,
  };
}

/// One line with every worker as a pill. A pill opens its worker; the rest
/// of the bar shows or hides the full cards.
class _WorkerSummaryBar extends StatelessWidget {
  const _WorkerSummaryBar({
    required this.group,
    required this.expanded,
    required this.unseenSessionIds,
    required this.selectedSessionId,
    required this.onToggle,
    required this.onOpenWorker,
  });

  final RunningGroup group;
  final bool expanded;
  final Set<String> unseenSessionIds;
  final String? selectedSessionId;
  final VoidCallback onToggle;
  final ValueChanged<SessionInfo> onOpenWorker;

  /// The bar shows only the first pills without scrolling.
  int _pillRank(SessionInfo worker) => switch (worker.visualStatus.primary) {
    _ when workerNeedsAttention(worker) => 0,
    SessionPrimaryStatus.needsYou => 0,
    SessionPrimaryStatus.working => 1,
    _ when worker.backgroundTaskCount > 0 => 2,
    SessionPrimaryStatus.ready when unseenSessionIds.contains(worker.id) => 3,
    SessionPrimaryStatus.ready || SessionPrimaryStatus.waiting => 4,
  };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final appColors = Theme.of(context).extension<AppColors>()!;
    final subtle = appColors.subtleText;
    // Stable, so that workers of equal rank keep their order.
    final pills = [...group.workers];
    mergeSort(pills, compare: (a, b) => _pillRank(a) - _pillRank(b));
    final topWorker = pills.firstOrNull;
    final summaryColor = switch (topWorker) {
      null => appColors.statusIdle,
      _
          when topWorker.backgroundTaskCount > 0 &&
              !workerNeedsAttention(topWorker) &&
              topWorker.visualStatus.primary != SessionPrimaryStatus.needsYou =>
        appColors.statusRunning,
      _ => _workerStatusColor(
        context,
        topWorker,
        unseen: unseenSessionIds.contains(topWorker.id),
      ),
    };
    return Semantics(
      container: true,
      button: true,
      expanded: expanded,
      label: l.workerGroupCount(group.workers.length),
      hint: expanded ? l.workerGroupCollapse : l.workerGroupExpand,
      child: InkWell(
        key: ValueKey('worker_group_toggle_${group.key}'),
        onTap: onToggle,
        borderRadius: BorderRadius.circular(sessionCardBorderRadius),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                BotIcon(BotGlyph.workers, size: 16, color: summaryColor),
                const SizedBox(width: 5),
                ExcludeSemantics(
                  child: Text(
                    '${group.workers.length}',
                    style: TextStyle(fontSize: 12, color: summaryColor),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final worker in pills)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            child: _WorkerPill(
                              session: worker,
                              unseen: unseenSessionIds.contains(worker.id),
                              selected: worker.id == selectedSessionId,
                              onTap: () => onOpenWorker(worker),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  expanded ? Icons.expand_more : Icons.chevron_right,
                  size: 20,
                  color: subtle,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WorkerPill extends StatelessWidget {
  const _WorkerPill({
    required this.session,
    required this.unseen,
    required this.selected,
    required this.onTap,
  });

  final SessionInfo session;
  final bool unseen;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final style = providerStyleFor(context, providerFromRaw(session.provider));
    final status = session.visualStatus;
    final statusColor = _workerStatusColor(context, session, unseen: unseen);
    final name = sessionMentionLabel(session);
    final l = AppLocalizations.of(context);
    final appColors = theme.extension<AppColors>()!;
    final agents = session.backgroundAgentCount;
    final tasks = session.backgroundTaskCount - agents;
    final hasBackgroundWork = agents > 0 || tasks > 0;
    final borderColor = hasBackgroundWork && statusColor == appColors.statusIdle
        ? appColors.statusRunning
        : statusColor;
    final label = [
      name,
      status.detail ?? status.label,
      if (agents > 0) l.sessionCardBackgroundAgents(agents),
      if (tasks > 0) l.sessionCardBackgroundTasks(tasks),
    ].join(' · ');
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        onTap: onTap,
        child: Material(
          color: colors.surfaceContainerHigh,
          shape: StadiumBorder(
            side: BorderSide(
              color: selected
                  ? borderColor
                  : borderColor.withValues(alpha: isDark ? 0.42 : 0.32),
              width: selected ? 1.6 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('worker_pill_${session.id}'),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SessionStatusDot(
                    color: statusColor,
                    animate: status.animate,
                    glow: unseen,
                  ),
                  const SizedBox(width: 3),
                  ProviderIcon(
                    providerFromRaw(session.provider),
                    size: 12,
                    color: style.foreground,
                  ),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 110),
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: colors.onSurface),
                    ),
                  ),
                  if (hasBackgroundWork) ...[
                    const SizedBox(width: 3),
                    _BackgroundWorkIcon(
                      key: ValueKey('worker_pill_background_${session.id}'),
                      hasAgents: agents > 0,
                      hasTasks: tasks > 0,
                      color: appColors.statusRunning,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BackgroundWorkIcon extends StatelessWidget {
  const _BackgroundWorkIcon({
    super.key,
    required this.hasAgents,
    required this.hasTasks,
    required this.color,
  });

  final bool hasAgents;
  final bool hasTasks;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (!hasAgents || !hasTasks) {
      return Icon(
        hasAgents ? Icons.hub_outlined : Icons.layers_outlined,
        size: 12,
        color: color,
      );
    }
    return SizedBox.square(
      dimension: 16,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: Icon(Icons.hub_outlined, size: 9, color: color),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Icon(Icons.layers_outlined, size: 9, color: color),
          ),
        ],
      ),
    );
  }
}

/// On a worker in the history: marks it as a worker and opens the session
/// that started it.
class SessionOriginBadge extends StatelessWidget {
  const SessionOriginBadge({super.key, required this.origin});
  final WorkerOrigin origin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final subtle = Theme.of(context).extension<AppColors>()!.subtleText;
    return Tooltip(
      message:
          '${origin.parentName ?? l.workerParentUnnamed} · ${l.workerOpenParent}',
      child: InkWell(
        key: const ValueKey('session_origin_badge'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => openWorkerParent(context, origin),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: SizedBox.square(
            dimension: BotAvatar.inlineSize,
            child: BotIcon(BotGlyph.workers, size: 16, color: subtle),
          ),
        ),
      ),
    );
  }
}
