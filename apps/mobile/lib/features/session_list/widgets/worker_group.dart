import 'package:auto_route/auto_route.dart';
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
/// started them.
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

  /// The full card of a member.
  final Widget Function(SessionInfo session) cardBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cards = [
      for (final worker in group.workers)
        if (expanded || !showSummary || workerNeedsAttention(worker)) worker,
    ];
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.fromLTRB(4, 1, 4, 3),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(sessionCardBorderRadius + 4),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .6)),
      ),
      // Ink of the header and the summary bar shows above the frame's color.
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (group.parent case final parent?)
              cardBuilder(parent)
            else
              _OriginHeader(origin: group.origin!),
            if (showSummary)
              _WorkerSummaryBar(
                group: group,
                expanded: expanded,
                unseenSessionIds: unseenSessionIds,
                selectedSessionId: selectedSessionId,
                onToggle: onToggle,
                onOpenWorker: onOpenWorker,
              ),
            if (cards.isNotEmpty)
              Container(
                margin: const EdgeInsetsDirectional.only(start: 9),
                padding: const EdgeInsetsDirectional.only(start: 8),
                decoration: BoxDecoration(
                  border: BorderDirectional(
                    start: BorderSide(color: colors.outlineVariant, width: 1.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final worker in cards) cardBuilder(worker)],
                ),
              ),
          ],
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
    String? tag;
    (String, Color)? status;
    String? action;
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
        tag = 'Bot';
        if (bot != null) {
          status = (bot.activityLabel(l), bot.activityColor(context));
        }
        if (visible) {
          action = l.workerOpenBotChat;
          onTap = () => openBots(context, id: origin.botId);
        }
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
      borderRadius: BorderRadius.circular(sessionCardBorderRadius),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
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
                          color: tag == null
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
                    if (tag != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          tag,
                          style: TextStyle(fontSize: 10, color: subtle),
                        ),
                      ),
                    ],
                    if (status case (final label, final color)) ...[
                      const SizedBox(width: 6),
                      Text(label, style: TextStyle(fontSize: 11, color: color)),
                    ],
                  ],
                ),
              ),
              if (action != null)
                Text(
                  action,
                  style: TextStyle(fontSize: 12, color: colors.primary),
                ),
              if (onTap != null)
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: action == null ? subtle : colors.primary,
                ),
            ],
          ),
        ),
      ),
    );
  }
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

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final subtle = Theme.of(context).extension<AppColors>()!.subtleText;
    final count = l.workerGroupCount(group.workers.length);
    return Semantics(
      container: true,
      button: true,
      expanded: expanded,
      label: count,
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
                Icon(Icons.lan_outlined, size: 15, color: subtle),
                const SizedBox(width: 5),
                ExcludeSemantics(
                  child: Text(
                    count,
                    style: TextStyle(fontSize: 12, color: subtle),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final worker in group.workers)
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
    final colors = Theme.of(context).colorScheme;
    final appColors = Theme.of(context).extension<AppColors>()!;
    final style = providerStyleFor(context, providerFromRaw(session.provider));
    final status = session.visualStatus;
    final statusColor = switch (status.primary) {
      SessionPrimaryStatus.working => appColors.statusRunning,
      SessionPrimaryStatus.needsYou => appColors.statusApproval,
      SessionPrimaryStatus.ready when unseen => colors.onSurface,
      _ => appColors.statusIdle,
    };
    final name = sessionMentionLabel(session);
    final label = '$name · ${status.detail ?? status.label}';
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
              color: selected ? statusColor : style.border,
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// On a worker in the history: the agent of the session that started it.
class SessionOriginBadge extends StatelessWidget {
  const SessionOriginBadge({super.key, required this.origin});
  final WorkerOrigin origin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final provider = origin.parentProvider!;
    final style = providerStyleFor(context, provider);
    return Tooltip(
      message:
          '${origin.parentName ?? l.workerParentUnnamed} · ${l.workerOpenParent}',
      child: InkWell(
        key: const ValueKey('session_origin_badge'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => openWorkerParent(context, origin),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: Container(
            width: BotAvatar.inlineSize,
            height: BotAvatar.inlineSize,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: style.background,
              border: Border.all(color: style.border),
            ),
            child: ProviderIcon(provider, size: 10, color: style.foreground),
          ),
        ),
      ),
    );
  }
}
