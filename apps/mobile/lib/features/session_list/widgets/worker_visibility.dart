import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../bots/bot_models.dart';
import '../../bots/bot_ui.dart';
import '../state/session_list_cubit.dart';
import '../state/session_list_state.dart';

/// Applied only to presentation, never to the underlying session registry.
/// Keep the same order for pointer and keyboard navigation.
bool canHideWorker(SessionInfo session) =>
    session.botOrigin != null &&
    session.pendingPermission == null &&
    session.botOrigin!.issue == null &&
    !const {
      'waiting_approval',
      'error',
      'failed',
      'failure',
      'interrupted',
      'unknown',
    }.contains(session.status);

List<SessionInfo> visibleRunningSessions(
  List<SessionInfo> sessions,
  SessionListState state,
) => state.runningManualOnly && !state.workersExpanded
    ? sessions.where((s) => !canHideWorker(s)).toList()
    : sessions;

class WorkerVisibility extends StatelessWidget {
  const WorkerVisibility({
    super.key,
    required this.sessions,
    required this.cubit,
    required this.bots,
  });

  final List<SessionInfo> sessions;
  final SessionListCubit cubit;
  final List<BotProfile> bots;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final state = cubit.state;
    final manual = state.runningManualOnly;
    final workers = sessions.where((s) => s.botOrigin != null);
    final hidden = workers.where(canHideWorker).length;
    final expanded = state.workersExpanded;
    final issues = bots.where(
      (bot) => bot.workerIssueId != null || bot.error != null,
    );
    if (workers.isEmpty && !manual && issues.isEmpty) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (workers.isNotEmpty || manual)
            PopupMenuButton<bool>(
              key: const ValueKey('running_origin_filter'),
              initialValue: manual,
              tooltip: l.sessionOrigin,
              onSelected: cubit.setRunningManualOnly,
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  value: false,
                  checked: !manual,
                  child: Text(l.all),
                ),
                CheckedPopupMenuItem(
                  value: true,
                  checked: manual,
                  child: Text(l.sessionManualOnly),
                ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.filter_list, size: 16),
                    const SizedBox(width: 6),
                    Text(
                      manual ? l.sessionManualOnly : l.all,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const Icon(Icons.arrow_drop_down, size: 18),
                  ],
                ),
              ),
            ),
          if (manual && hidden > 0)
            TextButton.icon(
              key: const ValueKey('running_workers_toggle'),
              onPressed: cubit.toggleWorkersExpanded,
              icon: Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: 16,
              ),
              label: Text(
                expanded ? l.hideWorkersAgain : l.showHiddenWorkers(hidden),
              ),
            ),
          if (manual && !expanded && workers.length > hidden)
            Text(
              l.workerAttentionVisible,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          for (final bot in issues)
            TextButton.icon(
              key: ValueKey('worker_issue_${bot.id}'),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              icon: const Icon(Icons.error_outline, size: 16),
              label: Text(
                '${bot.name} · ${bot.workerIssueStatus == 'unknown' ? l.botInterrupted : l.botFailed}',
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: () =>
                  openBots(context, id: bot.id, operation: bot.workerIssueId),
            ),
        ],
      ),
    );
  }
}
