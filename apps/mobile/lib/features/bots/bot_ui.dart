import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart' show Provider;
import '../../theme/app_theme.dart';
import '../../theme/provider_style.dart';
import '../../services/bridge_service.dart';
import '../../widgets/provider_selector.dart';
import '../chat_session/widgets/reconnect_banner.dart'
    show kReconnectIndicatorDelay;
import '../session_list/state/recent_session_filters.dart';
import '../session_list/state/session_list_cubit.dart';
import '../session_list/widgets/recent_session_filter_sheets.dart';
import '../session_list/widgets/session_reconnect_banner.dart';
import '../session_list/workspace_shell_screen.dart';
import '../settings/state/settings_cubit.dart';
import '../workspace/workspace_layout_metrics.dart';
import 'bot_client.dart';
import 'bot_models.dart';
import 'state/bot_cubit.dart';

bool wideBotLayout(BuildContext context) {
  final breakpoint =
      context.read<SettingsCubit?>()?.state.multiPaneBreakpoint ??
      kWorkspaceDefaultMultiPaneBreakpoint;
  return MediaQuery.sizeOf(context).width >= breakpoint;
}

Future<T?> showBotEditor<T>(
  BuildContext context,
  Widget page, {
  bool fullscreenDialog = true,
}) {
  if (!wideBotLayout(context)) {
    return Navigator.of(context).push<T>(
      MaterialPageRoute(
        fullscreenDialog: fullscreenDialog,
        builder: (_) => page,
      ),
    );
  }
  return showDialog<T>(
    context: context,
    barrierDismissible: false,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      constraints: const BoxConstraints(maxWidth: 580, maxHeight: 760),
      child: page,
    ),
  );
}

Color botSecondaryText(BuildContext context) {
  final theme = Theme.of(context);
  return theme.extension<AppColors>()?.subtleText ??
      theme.colorScheme.onSurfaceVariant;
}

String botTime(int at, {bool date = true}) =>
    DateFormat(date ? 'yyyy-MM-dd HH:mm' : 'HH:mm')
        .format(DateTime.fromMillisecondsSinceEpoch(at));

/// Activity belongs to the bot. Worker issues, reviews and reports can
/// coexist with any activity and never change its label or color.
extension BotStatusPresentation on BotProfile {
  bool get active => calling || busy;
  bool get hasReport => unread?.isNotEmpty ?? false;

  String activityLabel(AppLocalizations l) => calling
      ? l.botConnected
      : busy
      ? l.botBusy
      : l.botReady;

  Color activityColor(BuildContext context) => active
      ? Theme.of(context).colorScheme.primary
      : botSecondaryText(context);

  String workerProblem(AppLocalizations l) => switch (workerIssueStatus) {
    'unknown' => l.botRequestUnknown,
    'failure' => l.botRequestFailed,
    _ => l.botUnknown,
  };

  String statusDescription(AppLocalizations l) => [
    activityLabel(l),
    if (waiting) l.botWaiting,
    if (error?.isNotEmpty ?? false) botProblem(l, this, compact: true),
    if (workerIssueId != null) workerProblem(l),
    if (hasReport) l.botUnread,
  ].join(' · ');
}

String operationName(AppLocalizations l, String kind) => switch (kind) {
  'start' => l.botNewWorker,
  'resume' => l.botResumeWorker,
  'send' => l.botSend,
  'supplement' => l.botSupplement,
  'stop' => l.botStopWorker,
  'pauseWatch' || 'pauseSchedule' => l.botWatchPause,
  'resumeWatch' || 'resumeSchedule' => l.botWatchResume,
  'removeWatch' || 'removeSchedule' => l.botWatchRemove,
  'watch' || 'schedule' => l.botWatches,
  _ => l.botRequest,
};

String operationStatus(AppLocalizations l, BotOperation op) {
  if (op.issueDismissed) return l.botResolved;
  if (op.approval && op.waiting) return l.botApproval;
  return switch (op.status) {
    'proposed' => l.botWaiting,
    'starting' => l.botStarting,
    'queued' => l.botQueued,
    'sent' => l.botSent,
    'deferred' => l.botDeferred,
    'reply' => l.botReply,
    'failure' => l.botFailed,
    'expired' => l.botExpired,
    'cancelled' => l.botCancelled,
    'unknown' => l.botUnknown,
    'done' => op.kind == 'supplement' ? l.botDelivered : l.botDone,
    _ => l.botUnknown,
  };
}

String botProblem(AppLocalizations l, BotProfile bot, {bool compact = false}) {
  if (bot.error != 'interrupted') return botError(l, bot.error!);
  return botInterruption(l, bot.interruptedReason, compact: compact);
}

String botInterruption(
  AppLocalizations l,
  String? code, {
  bool compact = false,
}) {
  final reason = switch (code) {
    'bridge_restart' => l.botInterruptedByRestart,
    'bot_disabled' => l.botInterruptedByDisable,
    _ => l.botInterrupted,
  };
  if (compact) return reason;
  return '$reason\n${l.botInterruptionHint}';
}

String botError(AppLocalizations l, String code) => switch (code) {
  'attachment_too_large' => l.fileUploadErrorTooLarge,
  'unsupported_media' => l.mediaAttachmentUnsupported,
  'unsupported' => l.botUpdate,
  'unsupported_effort' => l.botEffortUnavailable,
  'unsupported_model' => l.botWorkerModelUnavailable,
  'disabled' => l.botNotEnabled,
  'disconnected' => l.botDisconnected,
  'invalid_icon' => l.botInvalidIcon,
  'auto_unavailable' => l.botAutoUnavailable,
  'claude_unavailable' => l.botClaudeUnavailable,
  'provider_review_required' => l.botProviderReviewRequired,
  'agent_failed' || 'empty_reply' => l.botModelError,
  'interrupted' => l.botInterrupted,
  'timeout' => l.botTimeout,
  'bot_not_found' => l.botRemoved,
  'scope_changed' || 'proposal_unavailable' => l.botNotAllowed,
  'awaiting_reply' => l.botRequestNotSent,
  'busy' || 'workspace_busy' => l.botBusyError,
  'worktree_denied' => l.botWorktreeError,
  'version_conflict' ||
  'watch_changed' ||
  'schedule_changed' ||
  'operation_conflict' => l.botConflict,
  'invalid_arguments' => l.botInputError,
  'bot_worker_limit' ||
  'bridge_worker_limit' ||
  'auto_start_turn_limit' ||
  'auto_send_turn_limit' ||
  'auto_start_rate_limit' => l.botLimit,
  'already_completed' => l.botAlreadyCompleted,
  'resume_unavailable' ||
  'codex_thread_writer_conflict' ||
  'workspace_missing' ||
  'conversation_id_missing' => l.botResumeFailed,
  'worker_image_failed' => l.botWorkerImageFailed,
  'supplement_refused' => l.botRefused,
  'invalid_schedule' || 'invalid_condition' => l.botWatchInvalid,
  'schedule_limit' => l.botScheduleLimit,
  'script_tampered' => l.botScriptTampered,
  'check_failed' ||
  'script_failed' ||
  'output_limit' ||
  'auth_required' ||
  'command_missing' ||
  'invalid_output' => l.botWatchFailed,
  'microphone' => l.botMicError,
  'too_many_targets' => l.botTooMany,
  'call_failed' ||
  'call_timeout' ||
  'call_ended' ||
  'calls_unavailable' => l.botCallError,
  _ => l.botUnavailable,
};

void botFeedback(BuildContext context, Object error) {
  if (!context.mounted) return;
  final l = AppLocalizations.of(context);
  final message = botError(l, botErrorCode(error));
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message)));
}

String botSchedulePauseReason(
  AppLocalizations l,
  BotSchedulePauseDetail detail,
) {
  final project = detail.projectName?.trim();
  final hasProject = project != null && project.isNotEmpty;
  final paths = detail.paths.join(', ');
  return switch (detail.reason) {
    'path_missing' =>
      hasProject
          ? l.botSchedulePausedReasonPathMissingProject(project, paths)
          : l.botSchedulePausedReasonPathMissing(paths),
    'path_not_allowed' =>
      hasProject
          ? l.botSchedulePausedReasonPathNotAllowedProject(project, paths)
          : l.botSchedulePausedReasonPathNotAllowed(paths),
    'project_removed' => l.botSchedulePausedReasonProjectRemoved,
    'project_unassigned' =>
      hasProject
          ? l.botSchedulePausedReasonProjectUnassignedNamed(project)
          : l.botSchedulePausedReasonProjectUnassigned,
    'roots_changed' =>
      hasProject
          ? l.botSchedulePausedReasonRootsChangedNamed(project)
          : l.botSchedulePausedReasonRootsChanged,
    _ => l.botNotAllowed,
  };
}

String botSchedulePauseMessage(
  AppLocalizations l,
  BotSchedulePauseNotice notice,
) {
  final reason = botSchedulePauseReason(l, notice);
  final schedules = notice.schedules;
  if (schedules.length == 1) {
    return '${l.botScheduleAutoPausedSingle(schedules.first.name)}\n$reason';
  }
  if (schedules.length > 1) {
    final names = schedules.map((s) => '• ${s.name}').join('\n');
    return '${l.botScheduleAutoPausedMany(schedules.length)}\n$names\n$reason';
  }
  return reason;
}

Future<void> botAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  final cubit = context.read<BotCubit?>();
  if (cubit?.state.restoring == true) return;
  final bridgeId = cubit?.bridgeId;
  try {
    await action();
  } catch (e) {
    if (cubit != null && cubit.state.restoring) {
      final next = await cubit.stream.firstWhere(
        (state) => !state.restoring || state.error != null,
        orElse: () => cubit.state,
      );
      if (!next.ready || cubit.isClosed || bridgeId != cubit.bridgeId) return;
    }
    if (context.mounted) botFeedback(context, e);
  }
}

Future<bool> confirmBot(
  BuildContext context, {
  required String title,
  required String body,
  String? action,
  bool destructive = false,
}) async {
  final l = AppLocalizations.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(body)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.cancel),
            ),
            FilledButton(
              key: const ValueKey('bot_confirm'),
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    )
                  : null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action ?? title),
            ),
          ],
        ),
      ) ??
      false;
}

void openWorkerHistory(BuildContext context, String botId) {
  if (!context.read<BridgeService>().supportsRecentSessionOrigin) {
    showRecentBridgeUpdateHint(context);
    return;
  }
  context.read<SessionListCubit>().selectRecentOrigin(RecentOrigin.bot(botId));
  final shell =
      WorkspaceShellScreen.maybeOf(context) ?? WorkspaceShellScreen.activeShell;
  shell?.revealHistory();
}

void openBots(BuildContext context, {String? id, String? operation}) {
  final shell =
      WorkspaceShellScreen.maybeOf(context) ?? WorkspaceShellScreen.activeShell;
  shell?.openBots(id, operation: operation);
}

/// Resolve the durable provider id when possible. Merely opening a source
/// must never resume a stopped session or switch to a same-named session.
void openBotSource(BuildContext context, BotSource source, BotThread thread) {
  final allowed = thread.targets
      .where(
        (t) =>
            t.provider == source.provider &&
            (source.conversationId == null
                ? t.id == source.id
                : t.conversationId == source.conversationId),
      )
      .firstOrNull;
  final session = context
      .read<BridgeService>()
      .sessions
      .where(
        (s) =>
            s.id == allowed?.id &&
            s.provider == source.provider &&
            (source.conversationId == null ||
                s.claudeSessionId == source.conversationId),
      )
      .firstOrNull;
  if (session == null) {
    final l = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${l.botStopped} ${l.botLastChecked} ${botTime(source.checkedAt)}',
        ),
      ),
    );
    return;
  }
  final shell =
      WorkspaceShellScreen.maybeOf(context) ?? WorkspaceShellScreen.activeShell;
  shell?.selectSession(
    WorkspaceSessionSelection(
      sessionId: session.id,
      provider: providerFromRaw(session.provider),
      projectPath: session.projectPath,
      gitBranch: session.gitBranch,
      workspace: session.workspace,
      worktreePath: session.worktreePath,
      permissionMode: session.permissionMode,
      sandboxMode: session.codexSandboxMode,
      approvalPolicy: session.codexApprovalPolicy,
      approvalsReviewer: session.codexApprovalsReviewer,
    ),
    fromBot: true,
  );
}

class ResolveWorkerIssue extends StatelessWidget {
  const ResolveWorkerIssue({
    super.key,
    required this.bot,
    this.operation,
    this.compact = false,
  });

  final BotProfile bot;
  final BotOperation? operation;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final op = operation;
    final id = op?.id ?? bot.workerIssueId;
    if (id == null || op?.issueDismissed == true) {
      return const SizedBox.shrink();
    }
    final current = id == bot.workerIssueId;
    final scoped =
        op?.workerIssueToken ?? (current ? bot.workerIssueToken : null);
    // A legacy summary token would also dismiss a simultaneous Bot error.
    final token =
        scoped ??
        (current && bot.error == null && bot.errorId == null
            ? bot.issueToken
            : null);
    if (token == null) return const SizedBox.shrink();
    final label = AppLocalizations.of(context).botMarkResolved;
    final cubit = context.read<BotCubit>();
    final ready = context.select((BotCubit c) => c.state.ready);
    void resolve() => botAction(
      context,
      () => cubit.dismissIssue(
        bot.id,
        token,
        operationId: scoped == null ? null : id,
      ),
    );
    if (compact) {
      return IconButton(
        tooltip: label,
        icon: const Icon(Icons.check_circle_outline_rounded),
        onPressed: ready ? resolve : null,
      );
    }
    return TextButton(onPressed: ready ? resolve : null, child: Text(label));
  }
}

class BotErrorBanner extends StatelessWidget {
  const BotErrorBanner(this.code, {super.key, this.retry, this.description});
  final String? description;
  final String code;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(
              Icons.info_outline_rounded,
              size: 18,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                description ?? botError(l, code),
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
            if (retry != null)
              TextButton(onPressed: retry, child: Text(l.retry)),
          ],
        ),
      ),
    );
  }
}

/// Start the delay on return to the foreground, even if the socket was
/// suspended for much longer. Bot commands are never queued offline.
class BotReconnectNotice extends HookWidget {
  const BotReconnectNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final lifecycle = useAppLifecycleState();
    final active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    final show = useState(false);
    useEffect(() {
      if (!active) {
        show.value = false;
        return null;
      }
      final timer = Timer(kReconnectIndicatorDelay, () => show.value = true);
      return timer.cancel;
    }, [active]);
    return show.value
        ? const SessionReconnectBanner()
        : const SizedBox.shrink();
  }
}

class BotScreenUnavailable extends StatelessWidget {
  const BotScreenUnavailable({super.key, this.code});
  final String? code;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final state = cubit.state;
    final error = code == 'disconnected' && state.checkingSupport
        ? null
        : code == 'disconnected' && cubit.bridge.isConnected
        ? 'disabled'
        : code ?? state.error;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: error == null
            ? const CircularProgressIndicator.adaptive()
            : BotErrorBanner(
                error,
                retry: state.canRefresh ? cubit.refresh : null,
              ),
      ),
    );
  }
}

/// Leaves out an opt-in agent that is turned off in settings, unless [inUse].
List<Provider> offeredBotProviders(
  BuildContext context,
  Iterable<Provider> providers, {
  required bool Function(Provider) inUse,
}) {
  final settings = context.watch<SettingsCubit?>()?.state;
  return [
    for (final provider in providers)
      if (!provider.optIn ||
          (settings?.isProviderEnabled(provider) ?? false) ||
          inUse(provider))
        provider,
  ];
}

class BotProviderSelector extends StatelessWidget {
  const BotProviderSelector({
    super.key,
    required this.value,
    required this.providers,
    required this.onChanged,
  });

  final String value;

  /// Those of [BotState.botProviders] for a bot, which cannot run on Claude,
  /// and of [BotState.workerProviders] for a worker.
  final List<Provider> providers;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ProviderSelector(
    keyPrefix: 'bot_provider',
    allowStacking: true,
    options: offeredBotProviders(
      context,
      // The one in use stays, also when this Bridge does not list it.
      {...providers, providerFromRaw(value)},
      inUse: (provider) => provider.value == value,
    ),
    selected: providerFromRaw(value),
    onChanged: (provider) {
      if (provider.value != value) onChanged(provider.value);
    },
  );
}

/// The same action on request cards, worker cards and reports. Tapping it
/// selects a destination for the draft and never sends the draft itself.
class BotWorkerInstructionLink extends StatelessWidget {
  const BotWorkerInstructionLink({
    super.key,
    required this.worker,
    required this.onInstruct,
    this.followUp = false,
  });

  final BotSource worker;
  final ValueChanged<BotSource> onInstruct;
  final bool followUp;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final running = worker.status == 'running';
    return BotLink(
      icon: running
          ? Icons.bolt_outlined
          : followUp
          ? Icons.reply_rounded
          : Icons.add_rounded,
      emphasized: true,
      onPressed: () => onInstruct(worker),
      label: running
          ? l.botSupplement
          : followUp
          ? l.botFollowUp
          : l.botRequest,
    );
  }
}

/// Secondary links in the transcript. Execution and approval keep their own
/// prominent buttons.
class BotLink extends StatelessWidget {
  const BotLink({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.emphasized = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: emphasized
            ? theme.colorScheme.primary
            : botSecondaryText(context),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        minimumSize: const Size(44, 44),
        textStyle: theme.textTheme.labelMedium,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon, size: 16),
      label: Text(label),
    );
  }
}

class BotSection extends StatelessWidget {
  const BotSection(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
        ?trailing,
      ],
    ),
  );
}
