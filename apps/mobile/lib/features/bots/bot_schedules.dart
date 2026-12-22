import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'bot_client.dart' as bot_client;
import 'bot_models.dart';
import 'bot_project_picker.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

/// Immutable schedule destination selected for the Bot chat composer's
/// Schedule Mode.
@immutable
sealed class BotScheduleTarget {
  const BotScheduleTarget();

  /// Build the `scheduleContext` payload for the `chat` command.
  BotJson toScheduleContext();
}

/// Ask the Bot to create a new schedule through conversation.
@immutable
final class BotNewScheduleTarget extends BotScheduleTarget {
  const BotNewScheduleTarget();

  @override
  BotJson toScheduleContext() => const {'mode': 'create'};

  @override
  bool operator ==(Object other) => other is BotNewScheduleTarget;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Ask the Bot to revise an existing schedule through conversation.
@immutable
final class BotEditScheduleTarget extends BotScheduleTarget {
  const BotEditScheduleTarget({required this.scheduleId, required this.name});

  final String scheduleId;
  final String name;

  @override
  BotJson toScheduleContext() => {'mode': 'edit', 'scheduleId': scheduleId};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotEditScheduleTarget &&
          other.scheduleId == scheduleId &&
          other.name == name;

  @override
  int get hashCode => Object.hash(scheduleId, name);
}

/// Result returned when closing [BotSchedulesScreen].
@immutable
sealed class BotScheduleManageResult {
  const BotScheduleManageResult();
}

/// Hand off back to chat in Schedule Mode (create or edit).
@immutable
final class BotScheduleStartChat extends BotScheduleManageResult {
  const BotScheduleStartChat(this.target);
  final BotScheduleTarget target;
}

/// Jump to a specific operation id in the chat timeline.
@immutable
final class BotScheduleJumpOperation extends BotScheduleManageResult {
  const BotScheduleJumpOperation(this.operationId);
  final String operationId;
}

String scheduleWeekdayLabel(AppLocalizations l, int day) => switch (day) {
  0 => l.botWeekdaySun,
  1 => l.botWeekdayMon,
  2 => l.botWeekdayTue,
  3 => l.botWeekdayWed,
  4 => l.botWeekdayThu,
  5 => l.botWeekdayFri,
  6 => l.botWeekdaySat,
  _ => '$day',
};

String scheduleTriggerLabel(AppLocalizations l, String trigger) =>
    switch (trigger) {
      'always' => l.botScheduleTriggerAlways,
      'on_change' => l.botScheduleTriggerOnChange,
      'on_output' => l.botScheduleTriggerOnOutput,
      'on_alert' => l.botScheduleTriggerOnAlert,
      _ => trigger,
    };

String formatScheduleTiming(
  AppLocalizations l,
  ScheduleTiming timing, {
  String? timeZone,
}) {
  final tzSuffix = timeZone != null && timeZone.isNotEmpty
      ? ' ($timeZone)'
      : '';
  return switch (timing) {
    OnceScheduleTiming(:final at) =>
      '${l.botScheduleOnce} ${botTime(at)}$tzSuffix',
    IntervalScheduleTiming(:final everyMinutes) =>
      everyMinutes >= 60 && everyMinutes % 60 == 0
          ? l.botScheduleEveryHours(everyMinutes ~/ 60)
          : l.botScheduleEveryMinutes(everyMinutes),
    WeeklyScheduleTiming(:final days, :final times) => _formatWeekly(
      l,
      days,
      times,
      tzSuffix,
    ),
    MonthlyScheduleTiming(:final dayOfMonth, :final times) =>
      '${l.botScheduleMonthly} '
          '${dayOfMonth == -1 ? l.botScheduleMonthEnd : l.botScheduleDayOfMonth(dayOfMonth)} '
          '${times.join(', ')}$tzSuffix',
  };
}

String _formatWeekly(
  AppLocalizations l,
  List<int> days,
  List<String> times,
  String tzSuffix,
) {
  final sorted = days.toSet().toList()..sort();
  final timeText = times.join(', ');
  if (listEquals(sorted, const [0, 1, 2, 3, 4, 5, 6])) {
    return '${l.botScheduleEveryDay} $timeText$tzSuffix'.trim();
  }
  final String dayText;
  if (listEquals(sorted, const [1, 2, 3, 4, 5])) {
    dayText = l.botScheduleWeekdays;
  } else if (listEquals(sorted, const [0, 6])) {
    dayText = l.botScheduleWeekends;
  } else {
    dayText = sorted.map((d) => scheduleWeekdayLabel(l, d)).join('・');
  }
  return '${l.botScheduleWeekly} $dayText $timeText$tzSuffix'.trim();
}

String formatScheduleDryRunErrorPrompt(
  AppLocalizations l,
  ScheduleSpec spec,
  ScheduleDryRunResult result,
) {
  final lines = <String>[
    '${spec.name}: ${l.botScheduleTestRun} ${l.botScheduleTestFailed}',
    if (result.exitCode != null) l.botScheduleExitCode(result.exitCode!),
    if (result.error != null && result.error!.isNotEmpty)
      botError(l, result.error!),
    if (result.stderr.trim().isNotEmpty) result.stderr.trim(),
    if (result.stdout.trim().isNotEmpty) result.stdout.trim(),
  ];
  return lines.join('\n');
}

/// Opens the picker sheet to enter or switch Chat Composer Schedule Mode.
Future<BotScheduleTarget?> selectScheduleTarget(
  BuildContext context,
  BotThread thread, {
  BotScheduleTarget? current,
}) => showModalBottomSheet<BotScheduleTarget>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (context) =>
      BotScheduleTargetPickerSheet(thread: thread, current: current),
);

/// Bottom sheet allowing the user to start creating a new schedule or pick
/// an existing schedule to revise via chat conversation.
class BotScheduleTargetPickerSheet extends StatelessWidget {
  const BotScheduleTargetPickerSheet({
    super.key,
    required this.thread,
    this.current,
  });

  final BotThread thread;
  final BotScheduleTarget? current;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    final state = context.watch<BotCubit>().state;
    final liveThread = state.threads[thread.bot.id] ?? thread;
    final schedules = liveThread.schedules;
    final isCreateSelected = current is BotNewScheduleTarget;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(l.botWatches, style: theme.textTheme.titleLarge),
            ),
            Material(
              color: isCreateSelected
                  ? colors.primary.withValues(alpha: 0.12)
                  : colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: const ValueKey('bot_schedule_pick_new'),
                leading: Icon(Icons.add_rounded, color: colors.primary),
                title: Text(
                  l.botScheduleCreateAction,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                trailing: isCreateSelected
                    ? Icon(Icons.check_rounded, color: colors.primary, size: 20)
                    : null,
                onTap: () =>
                    Navigator.pop(context, const BotNewScheduleTarget()),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              l.botSchedulePickerExisting,
              style: theme.textTheme.labelLarge?.copyWith(color: secondary),
            ),
            const SizedBox(height: 8),
            if (schedules.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  l.botSchedulePickerEmpty,
                  style: theme.textTheme.bodyMedium?.copyWith(color: secondary),
                ),
              )
            else
              Material(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final (index, s) in schedules.indexed) ...[
                      if (index > 0)
                        const Divider(height: 1, thickness: .5, indent: 16),
                      _SchedulePickerRow(
                        schedule: s,
                        selected:
                            current is BotEditScheduleTarget &&
                            (current as BotEditScheduleTarget).scheduleId ==
                                s.id,
                        onTap: () => Navigator.pop(
                          context,
                          BotEditScheduleTarget(
                            scheduleId: s.id,
                            name: s.spec.name,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SchedulePickerRow extends StatelessWidget {
  const _SchedulePickerRow({
    required this.schedule,
    required this.selected,
    required this.onTap,
  });

  final BotSchedule schedule;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    final timingText = formatScheduleTiming(
      l,
      schedule.spec.timing,
      timeZone: schedule.spec.timeZone,
    );
    return ListTile(
      key: ValueKey('bot_schedule_pick_${schedule.id}'),
      selected: selected,
      leading: Icon(
        schedule.state == 'paused'
            ? Icons.pause_circle_outline_rounded
            : Icons.event_repeat_rounded,
        color: selected ? colors.primary : secondary,
        size: 20,
      ),
      title: Text(
        schedule.spec.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall,
      ),
      subtitle: Text(
        timingText,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(color: secondary),
      ),
      trailing: selected
          ? Icon(Icons.check_rounded, color: colors.primary, size: 20)
          : null,
      onTap: onTap,
    );
  }
}

/// Renders a schedule proposal (`kind == 'schedule'`) inside [BotRequestCard],
/// including human-readable timing, badges, script viewer, and inline Dry Run.
class ScheduleProposalDetails extends StatefulWidget {
  const ScheduleProposalDetails({
    super.key,
    required this.botId,
    required this.operationId,
    required this.spec,
    required this.roots,
    required this.proposed,
    this.projectName,
    this.scheduleId,
    this.onSendErrorToComposer,
  });

  final String botId;
  final String operationId;
  final ScheduleSpec spec;
  final List<String> roots;
  final bool proposed;
  final String? projectName;
  final String? scheduleId;
  final void Function(String errorPrompt, BotScheduleTarget target)?
  onSendErrorToComposer;

  @override
  State<ScheduleProposalDetails> createState() =>
      _ScheduleProposalDetailsState();
}

class _ScheduleProposalDetailsState extends State<ScheduleProposalDetails> {
  late bool _scriptExpanded = widget.proposed;
  bool _testing = false;
  ScheduleDryRunResult? _result;
  String? _error;

  Future<void> _dryRun() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _error = null;
    });
    final cubit = context.read<BotCubit>();
    try {
      final raw = await cubit.send(
        'dryRunSchedule',
        id: widget.botId,
        args: widget.proposed
            ? {'operationId': widget.operationId}
            : {'spec': widget.spec.toJson()},
      );
      if (!mounted) return;
      setState(() {
        _result = ScheduleDryRunResult(raw);
        _testing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = bot_client.botErrorCode(e);
        _testing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    final state = context.watch<BotCubit>().state;
    final spec = widget.spec;
    final run = spec.run;
    final resolvedProject =
        widget.projectName ??
        (spec.projectId == null
            ? null
            : state.projects
                  .where((p) => p.id == spec.projectId)
                  .firstOrNull
                  ?.name);
    final canTest = state.canSchedule && run is ScriptScheduleRun;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            spec.name,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.schedule_rounded,
                  size: 15,
                  color: colors.primary,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  formatScheduleTiming(l, spec.timing, timeZone: spec.timeZone),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (run is ScriptScheduleRun) ...[
                _ScheduleBadge(
                  icon: Icons.terminal_rounded,
                  label: run.runtime,
                ),
                _ScheduleBadge(
                  icon: Icons.notifications_outlined,
                  label: scheduleTriggerLabel(l, run.trigger),
                ),
              ] else
                _ScheduleBadge(
                  icon: Icons.chat_bubble_outline_rounded,
                  label: l.botSchedulePromptOnly,
                ),
              if (resolvedProject != null && resolvedProject.isNotEmpty)
                _ScheduleBadge(
                  icon: Icons.folder_outlined,
                  label: resolvedProject,
                ),
            ],
          ),
          if (run is ScriptScheduleRun) ...[
            const SizedBox(height: 8),
            _CollapsibleScriptViewer(
              operationId: widget.operationId,
              runtime: run.runtime,
              script: run.script,
              root: widget.roots.firstOrNull,
              expanded: _scriptExpanded,
              onToggle: () =>
                  setState(() => _scriptExpanded = !_scriptExpanded),
            ),
            if (run.prompt != null && run.prompt!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                l.botSchedulePromptLabel,
                style: theme.textTheme.labelSmall?.copyWith(color: secondary),
              ),
              const SizedBox(height: 2),
              SelectableText(run.prompt!, style: theme.textTheme.bodyMedium),
            ],
          ] else if (run is PromptScheduleRun && run.prompt.isNotEmpty) ...[
            const SizedBox(height: 8),
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: SelectableText(
                  run.prompt,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ),
          ],
          if (canTest && widget.proposed) ...[
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: ValueKey('bot_schedule_dry_run_${widget.operationId}'),
                onPressed: _testing ? null : _dryRun,
                icon: _testing
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow_rounded, size: 18),
                label: Text(
                  _testing ? l.botScheduleTesting : l.botScheduleTestRun,
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            BotErrorBanner(_error!),
          ],
          if (_result != null) ...[
            const SizedBox(height: 8),
            ScheduleDryRunResultBox(
              key: ValueKey(
                'bot_schedule_dry_run_result_${widget.operationId}',
              ),
              result: _result!,
              sendErrorKey: ValueKey(
                'bot_schedule_send_error_${widget.operationId}',
              ),
              onSendError: widget.onSendErrorToComposer == null
                  ? null
                  : () {
                      final target = widget.scheduleId != null
                          ? BotEditScheduleTarget(
                              scheduleId: widget.scheduleId!,
                              name: spec.name,
                            )
                          : const BotNewScheduleTarget();
                      widget.onSendErrorToComposer!(
                        formatScheduleDryRunErrorPrompt(l, spec, _result!),
                        target,
                      );
                    },
            ),
          ],
        ],
      ),
    );
  }
}

class _ScheduleBadge extends StatelessWidget {
  const _ScheduleBadge({
    required this.icon,
    required this.label,
    this.color,
    this.backgroundColor,
  });

  final IconData icon;
  final String label;
  final Color? color;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = color ?? botSecondaryText(context);
    final bg = backgroundColor ?? colors.surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(color: fg),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CollapsibleScriptViewer extends StatelessWidget {
  const _CollapsibleScriptViewer({
    required this.operationId,
    required this.runtime,
    required this.script,
    required this.expanded,
    required this.onToggle,
    this.root,
  });

  final String operationId;
  final String runtime;
  final String script;
  final String? root;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('bot_schedule_script_toggle_$operationId'),
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(10),
              bottom: expanded ? Radius.zero : const Radius.circular(10),
            ),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(Icons.code_rounded, size: 15, color: secondary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      root != null && root!.isNotEmpty
                          ? '$runtime · ${shortenHomePath(root!)}'
                          : runtime,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: secondary,
                      ),
                    ),
                  ),
                  Text(
                    expanded
                        ? l.botScheduleHideScript
                        : l.botScheduleShowScript,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: colors.primary,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            const Divider(height: 1, thickness: .5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(10),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SelectableText(
                    script,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      height: 1.45,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Inline result box for `dryRunSchedule` output (stdout, stderr, exit code,
/// duration, and optional "Send error to Bot" CTA).
class ScheduleDryRunResultBox extends StatelessWidget {
  const ScheduleDryRunResultBox({
    super.key,
    required this.result,
    this.sendErrorKey,
    this.onSendError,
  });

  final ScheduleDryRunResult result;
  final Key? sendErrorKey;
  final VoidCallback? onSendError;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    final failed =
        !result.ok || result.error != null || (result.exitCode ?? 0) != 0;
    final accent = failed ? colors.error : colors.primary;
    final hasStdout = result.stdout.trim().isNotEmpty;
    final hasStderr = result.stderr.trim().isNotEmpty;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: failed
            ? colors.errorContainer.withValues(alpha: 0.35)
            : colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      failed
                          ? Icons.error_outline_rounded
                          : Icons.check_circle_outline_rounded,
                      size: 16,
                      color: accent,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      failed
                          ? l.botScheduleTestFailed
                          : l.botScheduleTestPassed,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                if (result.exitCode != null)
                  Text(
                    l.botScheduleExitCode(result.exitCode!),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: secondary,
                    ),
                  ),
                Text(
                  '${result.durationMs}ms',
                  style: theme.textTheme.labelSmall?.copyWith(color: secondary),
                ),
              ],
            ),
            if (result.error != null && result.error!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                botError(l, result.error!),
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ],
            if (hasStdout) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  child: SelectableText(
                    result.stdout.trimRight(),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
            ],
            if (hasStderr) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 140),
                child: SingleChildScrollView(
                  child: SelectableText(
                    result.stderr.trimRight(),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: colors.error,
                    ),
                  ),
                ),
              ),
            ],
            if (!hasStdout && !hasStderr && result.error == null) ...[
              const SizedBox(height: 4),
              Text(
                l.botScheduleNoOutput,
                style: theme.textTheme.bodySmall?.copyWith(color: secondary),
              ),
            ],
            if (result.truncated) ...[
              const SizedBox(height: 4),
              Text(
                l.botScheduleTruncated,
                style: theme.textTheme.labelSmall?.copyWith(color: secondary),
              ),
            ],
            if (failed && onSendError != null) ...[
              const SizedBox(height: 6),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  key: sendErrorKey,
                  onPressed: onSendError,
                  icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                  label: Text(l.botScheduleSendErrorToBot),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Opens the Schedules management screen for [thread].
Future<BotScheduleManageResult?> manageSchedules(
  BuildContext context,
  BotThread thread,
) => showBotEditor<BotScheduleManageResult>(
  context,
  BotSchedulesScreen(botId: thread.bot.id),
  fullscreenDialog: false,
);

class BotSchedulesScreen extends StatelessWidget {
  const BotSchedulesScreen({super.key, required this.botId});

  final String botId;

  Future<void> _openEditor(BuildContext context, BotSchedule schedule) async {
    final result = await showModalBottomSheet<BotScheduleManageResult>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => BotScheduleEditorSheet(botId: botId, schedule: schedule),
    );
    if (result != null && context.mounted) {
      Navigator.pop(context, result);
    }
  }

  Future<void> _toggleActive(
    BuildContext context,
    BotSchedule schedule,
    bool active,
  ) async {
    final cubit = context.read<BotCubit>();
    await botAction(
      context,
      () => cubit.execute(botId, bot_client.botId(), {
        'kind': active ? 'resumeSchedule' : 'pauseSchedule',
        'scheduleId': schedule.id,
        'version': schedule.version,
      }),
    );
  }

  Future<void> _remove(BuildContext context, BotSchedule schedule) async {
    final l = AppLocalizations.of(context);
    final confirmed = await confirmBot(
      context,
      title: l.botWatchRemove,
      body: schedule.spec.name,
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    final cubit = context.read<BotCubit>();
    await botAction(
      context,
      () => cubit.execute(botId, bot_client.botId(), {
        'kind': 'removeSchedule',
        'scheduleId': schedule.id,
        'version': schedule.version,
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit>().state;
    final current = state.threads[botId];
    final l = AppLocalizations.of(context);
    final available = state.visible && state.canSchedule && current != null;

    return Scaffold(
      appBar: AppBar(
        leading: ModalRoute.of(context) is DialogRoute
            ? const CloseButton()
            : null,
        title: Text(l.botWatches),
        actions: [
          if (available)
            IconButton(
              key: const ValueKey('bot_schedule_add'),
              tooltip: l.botNewWatch,
              onPressed: () => Navigator.pop(
                context,
                const BotScheduleStartChat(BotNewScheduleTarget()),
              ),
              icon: const Icon(Icons.add_rounded),
            ),
        ],
      ),
      body: !available
          ? const BotScreenUnavailable(code: 'disabled')
          : SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: current.schedules.isEmpty
                      ? _SchedulesEmptyState(
                          onCreateInChat: () => Navigator.pop(
                            context,
                            const BotScheduleStartChat(BotNewScheduleTarget()),
                          ),
                        )
                      : ListView.builder(
                          key: const ValueKey('bot_schedules_list'),
                          padding: const EdgeInsets.all(16),
                          itemCount: current.schedules.length + 1,
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(
                                  l.botWatchHint,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: botSecondaryText(context),
                                      ),
                                ),
                              );
                            }
                            final schedule = current.schedules[index - 1];
                            return _ScheduleCard(
                              schedule: schedule,
                              projects: state.projects,
                              onTap: () => _openEditor(context, schedule),
                              onToggle: (active) =>
                                  _toggleActive(context, schedule, active),
                              onDelete: () => _remove(context, schedule),
                            );
                          },
                        ),
                ),
              ),
            ),
    );
  }
}

class _SchedulesEmptyState extends StatelessWidget {
  const _SchedulesEmptyState({required this.onCreateInChat});

  final VoidCallback onCreateInChat;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.event_repeat_rounded, size: 48, color: secondary),
            const SizedBox(height: 16),
            Text(
              l.botScheduleEmpty,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: secondary,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              key: const ValueKey('bot_schedule_empty_create'),
              onPressed: onCreateInChat,
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
              label: Text(l.botScheduleCreateInChat),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScheduleCard extends StatelessWidget {
  const _ScheduleCard({
    required this.schedule,
    required this.projects,
    required this.onTap,
    required this.onToggle,
    required this.onDelete,
  });

  final BotSchedule schedule;
  final List<BotProject> projects;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    final spec = schedule.spec;
    final run = spec.run;
    final projectName = spec.projectId == null
        ? null
        : projects.where((p) => p.id == spec.projectId).firstOrNull?.name;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final canResume =
        schedule.state == 'paused' &&
        (spec.timing is! OnceScheduleTiming ||
            (schedule.nextAt != null && schedule.nextAt! > nowMs));
    final canSwitch = schedule.state == 'active' || canResume;
    final stateLabel = switch (schedule.state) {
      'active' => null,
      'paused' => l.botWatchPaused,
      'missed' => l.botWatchMissed,
      _ => l.botDone,
    };

    return Card(
      key: ValueKey('bot_schedule_${schedule.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          spec.name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatScheduleTiming(
                            l,
                            spec.timing,
                            timeZone: spec.timeZone,
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch.adaptive(
                    key: ValueKey('bot_schedule_toggle_${schedule.id}'),
                    value: schedule.state == 'active',
                    onChanged: canSwitch ? onToggle : null,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (stateLabel != null)
                    _ScheduleBadge(
                      icon: schedule.state == 'missed'
                          ? Icons.warning_amber_rounded
                          : Icons.pause_circle_outline_rounded,
                      label: stateLabel,
                      color: schedule.state == 'missed'
                          ? colors.error
                          : secondary,
                    ),
                  if (schedule.pending)
                    _ScheduleBadge(
                      icon: Icons.hourglass_top_rounded,
                      label: l.botWatchPending,
                      color: colors.primary,
                    ),
                  if (run is ScriptScheduleRun) ...[
                    _ScheduleBadge(
                      icon: Icons.terminal_rounded,
                      label: run.runtime,
                    ),
                    _ScheduleBadge(
                      icon: Icons.notifications_outlined,
                      label: scheduleTriggerLabel(l, run.trigger),
                    ),
                  ] else
                    _ScheduleBadge(
                      icon: Icons.chat_bubble_outline_rounded,
                      label: l.botSchedulePromptOnly,
                    ),
                  if (projectName != null)
                    _ScheduleBadge(
                      icon: Icons.folder_outlined,
                      label: projectName,
                    ),
                  if (schedule.consecutiveFailures > 0)
                    _ScheduleBadge(
                      icon: Icons.error_outline_rounded,
                      label: l.botScheduleConsecutiveFailures(
                        schedule.consecutiveFailures,
                      ),
                      color: colors.error,
                      backgroundColor: colors.errorContainer.withValues(
                        alpha: 0.45,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (schedule.state == 'active' &&
                  schedule.nextAt != null &&
                  !(spec.timing is OnceScheduleTiming && schedule.pending))
                Text(
                  '${l.botWatchNext}  ${botTime(schedule.nextAt!)}',
                  style: theme.textTheme.bodySmall?.copyWith(color: secondary),
                ),
              if (schedule.lastRun != null)
                Text(
                  '${l.botWatchLast}  ${botTime(schedule.lastRun!)}',
                  style: theme.textTheme.bodySmall?.copyWith(color: secondary),
                ),
              if (schedule.error != null && schedule.error!.isNotEmpty) ...[
                const SizedBox(height: 8),
                BotErrorBanner(
                  schedule.error!,
                  description: schedule.pauseDetail != null
                      ? botSchedulePauseReason(l, schedule.pauseDetail!)
                      : null,
                ),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    key: ValueKey('bot_schedule_edit_${schedule.id}'),
                    onPressed: onTap,
                    icon: const Icon(Icons.tune_rounded, size: 16),
                    label: Text(
                      schedule.state == 'missed' || schedule.state == 'done'
                          ? l.botWatchRebook
                          : l.edit,
                    ),
                  ),
                  IconButton(
                    key: ValueKey('bot_schedule_delete_${schedule.id}'),
                    tooltip: l.botWatchRemove,
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    color: secondary,
                    onPressed: onDelete,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Detail / Edit modal sheet for tweaking an existing [BotSchedule] and saving
/// directly (`execute` with `kind: 'schedule'`) without re-proposing in chat.
class BotScheduleEditorSheet extends StatefulWidget {
  const BotScheduleEditorSheet({
    super.key,
    required this.botId,
    required this.schedule,
  });

  final String botId;
  final BotSchedule schedule;

  @override
  State<BotScheduleEditorSheet> createState() => _BotScheduleEditorSheetState();
}

class _BotScheduleEditorSheetState extends State<BotScheduleEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _intervalValue;
  late final TextEditingController _script;
  late final TextEditingController _prompt;

  String? _projectId;
  late String _timingKind;
  late DateTime _onceAt;
  late Set<int> _weeklyDays;
  late int _monthlyDay;
  late List<String> _times;
  late bool _intervalHours;

  late bool _isScript;
  late String _runtime;
  late String _trigger;
  int? _timeoutSec;

  bool _saving = false;
  bool _testing = false;
  String? _error;
  ScheduleDryRunResult? _dryRunResult;

  @override
  void initState() {
    super.initState();
    final spec = widget.schedule.spec;
    _name = TextEditingController(text: spec.name);
    _projectId = spec.projectId;
    _timingKind = spec.timing.kind;

    final now = DateTime.now();
    _onceAt = DateTime(now.year, now.month, now.day, now.hour, now.minute + 10);
    _weeklyDays = {1, 2, 3, 4, 5};
    _monthlyDay = 1;
    _times = ['09:00'];
    _intervalHours = false;
    var intervalNum = 60;

    switch (spec.timing) {
      case OnceScheduleTiming(:final at):
        final dt = DateTime.fromMillisecondsSinceEpoch(at);
        if (dt.isAfter(now)) _onceAt = dt;
      case IntervalScheduleTiming(:final everyMinutes):
        if (everyMinutes >= 60 && everyMinutes % 60 == 0) {
          _intervalHours = true;
          intervalNum = everyMinutes ~/ 60;
        } else {
          _intervalHours = false;
          intervalNum = everyMinutes;
        }
      case WeeklyScheduleTiming(:final days, :final times):
        _weeklyDays = days.isEmpty ? {1, 2, 3, 4, 5} : days.toSet();
        _times = times.isEmpty ? ['09:00'] : (times.toSet().toList()..sort());
      case MonthlyScheduleTiming(:final dayOfMonth, :final times):
        _monthlyDay = dayOfMonth;
        _times = times.isEmpty ? ['09:00'] : (times.toSet().toList()..sort());
    }
    _intervalValue = TextEditingController(text: '$intervalNum');

    switch (spec.run) {
      case ScriptScheduleRun(
        :final runtime,
        :final script,
        :final prompt,
        :final trigger,
        :final timeoutSec,
      ):
        _isScript = true;
        _runtime = runtime;
        _trigger = trigger;
        _timeoutSec = timeoutSec;
        _script = TextEditingController(text: script);
        _prompt = TextEditingController(text: prompt ?? '');
      case PromptScheduleRun(:final prompt):
        _isScript = false;
        _runtime = 'bash';
        _trigger = 'on_output';
        _script = TextEditingController();
        _prompt = TextEditingController(text: prompt);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _intervalValue.dispose();
    _script.dispose();
    _prompt.dispose();
    super.dispose();
  }

  ScheduleSpec? _buildSpec() {
    final name = _name.text.trim();
    if (name.isEmpty) return null;

    final ScheduleTiming timing;
    switch (_timingKind) {
      case 'once':
        timing = OnceScheduleTiming(at: _onceAt.millisecondsSinceEpoch);
      case 'interval':
        final raw = int.tryParse(_intervalValue.text.trim());
        if (raw == null || raw <= 0) return null;
        final minutes = _intervalHours ? raw * 60 : raw;
        if (minutes < 5 || minutes > 43200) return null;
        timing = IntervalScheduleTiming(everyMinutes: minutes);
      case 'weekly':
        if (_weeklyDays.isEmpty || _times.isEmpty) return null;
        final days = _weeklyDays.toList()..sort();
        timing = WeeklyScheduleTiming(days: days, times: List.of(_times));
      case 'monthly':
        if (_times.isEmpty) return null;
        timing = MonthlyScheduleTiming(
          dayOfMonth: _monthlyDay,
          times: List.of(_times),
        );
      default:
        return null;
    }

    final ScheduleRun run;
    if (_isScript) {
      final script = _script.text;
      if (script.trim().isEmpty) return null;
      final prompt = _prompt.text.trim();
      run = ScriptScheduleRun(
        runtime: _runtime,
        script: script,
        prompt: prompt.isEmpty ? null : prompt,
        trigger: _trigger,
        timeoutSec: _timeoutSec,
      );
    } else {
      final prompt = _prompt.text.trim();
      if (prompt.isEmpty) return null;
      run = PromptScheduleRun(prompt: prompt);
    }

    return ScheduleSpec(
      name: name,
      projectId: _projectId,
      timeZone: widget.schedule.spec.timeZone,
      timing: timing,
      run: run,
    );
  }

  Future<void> _pickOnceDateTime() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      initialDate: _onceAt.isBefore(now) ? now : _onceAt,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_onceAt),
    );
    if (time == null || !mounted) return;
    setState(() {
      _onceAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
      _error = null;
    });
  }

  Future<void> _addTime() async {
    if (_times.length >= 12) return;
    final picked = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 9, minute: 0),
    );
    if (picked == null || !mounted) return;
    final formatted = _formatTimeOfDay(picked);
    setState(() {
      if (!_times.contains(formatted)) {
        _times = [..._times, formatted]..sort();
      }
      _error = null;
    });
  }

  Future<void> _editTime(String existing) async {
    final parts = existing.split(':');
    final initial = TimeOfDay(
      hour: int.tryParse(parts.first) ?? 9,
      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
    );
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null || !mounted) return;
    final formatted = _formatTimeOfDay(picked);
    setState(() {
      final next = {..._times}
        ..remove(existing)
        ..add(formatted);
      _times = next.toList()..sort();
      _error = null;
    });
  }

  String _formatTimeOfDay(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _dryRun() async {
    if (_testing) return;
    final spec = _buildSpec();
    if (spec == null) {
      setState(() => _error = 'invalid_schedule');
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
    });
    final cubit = context.read<BotCubit>();
    try {
      final raw = await cubit.send(
        'dryRunSchedule',
        id: widget.botId,
        args: {'spec': spec.toJson()},
      );
      if (!mounted) return;
      setState(() {
        _dryRunResult = ScheduleDryRunResult(raw);
        _testing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = bot_client.botErrorCode(e);
        _testing = false;
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final spec = _buildSpec();
    if (spec == null) {
      setState(() => _error = 'invalid_schedule');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final cubit = context.read<BotCubit>();
    try {
      await cubit.execute(widget.botId, bot_client.botId(), {
        'kind': 'schedule',
        'scheduleId': widget.schedule.id,
        'version': widget.schedule.version,
        'schedule': spec.toJson(),
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = bot_client.botErrorCode(e);
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    final state = context.watch<BotCubit>().state;
    final bot = state.bot(widget.botId);
    final projects = bot == null ? const <BotProject>[] : state.assigned(bot);
    final selectedProject = projects.any((p) => p.id == _projectId)
        ? _projectId
        : null;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(l.botEditWatch, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 14),
                      TextField(
                        key: const ValueKey('bot_schedule_name_field'),
                        controller: _name,
                        maxLength: 80,
                        decoration: InputDecoration(
                          labelText: l.botName,
                          counterText: '',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String?>(
                        key: ValueKey((
                          'bot_schedule_project_field',
                          selectedProject,
                        )),
                        initialValue: selectedProject,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: l.botProjects,
                          border: const OutlineInputBorder(),
                        ),
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(l.botScheduleProjectNone),
                          ),
                          for (final p in projects)
                            DropdownMenuItem<String?>(
                              value: p.id,
                              child: Text(
                                p.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (value) => setState(() {
                          _projectId = value;
                          _error = null;
                        }),
                      ),
                      BotSection(
                        l.botScheduleTiming,
                        trailing: Text(
                          widget.schedule.spec.timeZone,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: secondary,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final (kind, label) in [
                            ('once', l.botScheduleOnce),
                            ('weekly', l.botScheduleWeekly),
                            ('monthly', l.botScheduleMonthly),
                            ('interval', l.botScheduleInterval),
                          ])
                            ChoiceChip(
                              key: ValueKey('bot_schedule_timing_$kind'),
                              showCheckmark: false,
                              label: Text(label),
                              selected: _timingKind == kind,
                              onSelected: (_) => setState(() {
                                _timingKind = kind;
                                _error = null;
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_timingKind == 'once')
                        _OnceTimingEditor(
                          at: _onceAt,
                          onPick: _pickOnceDateTime,
                        )
                      else if (_timingKind == 'weekly') ...[
                        _WeeklyDaysEditor(
                          selectedDays: _weeklyDays,
                          onChanged: (days) => setState(() {
                            _weeklyDays = days;
                            _error = null;
                          }),
                        ),
                        const SizedBox(height: 10),
                        _ScheduleTimesEditor(
                          times: _times,
                          onAdd: _addTime,
                          onEdit: _editTime,
                          onRemove: (t) => setState(() {
                            if (_times.length > 1) {
                              _times = [..._times]..remove(t);
                            }
                          }),
                        ),
                      ] else if (_timingKind == 'monthly') ...[
                        _MonthlyDayEditor(
                          dayOfMonth: _monthlyDay,
                          onChanged: (day) => setState(() {
                            _monthlyDay = day;
                            _error = null;
                          }),
                        ),
                        const SizedBox(height: 10),
                        _ScheduleTimesEditor(
                          times: _times,
                          onAdd: _addTime,
                          onEdit: _editTime,
                          onRemove: (t) => setState(() {
                            if (_times.length > 1) {
                              _times = [..._times]..remove(t);
                            }
                          }),
                        ),
                      ] else if (_timingKind == 'interval')
                        _IntervalTimingEditor(
                          controller: _intervalValue,
                          isHours: _intervalHours,
                          onUnitChanged: (hours) => setState(() {
                            _intervalHours = hours;
                            _error = null;
                          }),
                          onPreset: (value, hours) => setState(() {
                            _intervalValue.text = '$value';
                            _intervalHours = hours;
                            _error = null;
                          }),
                        ),
                      if (_isScript) ...[
                        BotSection(l.botScheduleTrigger),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final trigger in const [
                              'always',
                              'on_change',
                              'on_output',
                              'on_alert',
                            ])
                              ChoiceChip(
                                key: ValueKey('bot_schedule_trigger_$trigger'),
                                showCheckmark: false,
                                label: Text(scheduleTriggerLabel(l, trigger)),
                                selected: _trigger == trigger,
                                onSelected: (_) => setState(() {
                                  _trigger = trigger;
                                  _error = null;
                                }),
                              ),
                          ],
                        ),
                        BotSection(l.botScheduleRuntime),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final rt in const ['bash', 'node', 'python3'])
                              ChoiceChip(
                                key: ValueKey('bot_schedule_runtime_$rt'),
                                showCheckmark: false,
                                label: Text(rt),
                                selected: _runtime == rt,
                                onSelected: (_) => setState(() {
                                  _runtime = rt;
                                  _error = null;
                                }),
                              ),
                          ],
                        ),
                        BotSection(l.botScheduleScriptLabel),
                        TextField(
                          key: const ValueKey('bot_schedule_script_field'),
                          controller: _script,
                          minLines: 4,
                          maxLines: 12,
                          keyboardType: TextInputType.multiline,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ],
                      BotSection(l.botSchedulePromptLabel),
                      TextField(
                        key: const ValueKey('bot_schedule_prompt_field'),
                        controller: _prompt,
                        minLines: 2,
                        maxLines: 6,
                        maxLength: 4000,
                        keyboardType: TextInputType.multiline,
                        decoration: const InputDecoration(
                          counterText: '',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      if (_isScript) ...[
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                          key: const ValueKey('bot_schedule_editor_dry_run'),
                          onPressed: _testing ? null : _dryRun,
                          icon: _testing
                              ? const SizedBox.square(
                                  dimension: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.play_arrow_rounded, size: 18),
                          label: Text(
                            _testing
                                ? l.botScheduleTesting
                                : l.botScheduleTestRunNow,
                          ),
                        ),
                      ],
                      if (_dryRunResult != null) ...[
                        const SizedBox(height: 10),
                        ScheduleDryRunResultBox(
                          key: const ValueKey(
                            'bot_schedule_editor_dry_run_result',
                          ),
                          result: _dryRunResult!,
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        BotErrorBanner(_error!),
                      ],
                    ],
                  ),
                ),
              ),
              const Divider(height: 1, thickness: .5),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: OutlinedButton.icon(
                        key: const ValueKey('bot_schedule_ask_bot'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(
                                context,
                                BotScheduleStartChat(
                                  BotEditScheduleTarget(
                                    scheduleId: widget.schedule.id,
                                    name: widget.schedule.spec.name,
                                  ),
                                ),
                              ),
                        icon: const Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 16,
                        ),
                        label: Text(
                          l.botScheduleAskBotToRevise,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        key: const ValueKey('bot_schedule_save'),
                        onPressed: _saving ? null : _save,
                        child: _saving
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(
                                l.save,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OnceTimingEditor extends StatelessWidget {
  const _OnceTimingEditor({required this.at, required this.onPick});

  final DateTime at;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: const ValueKey('bot_schedule_once_at'),
        title: Text(l.botScheduleDateTime),
        subtitle: Text(botTime(at.millisecondsSinceEpoch)),
        trailing: const Icon(Icons.calendar_month_outlined),
        onTap: onPick,
      ),
    );
  }
}

class _WeeklyDaysEditor extends StatelessWidget {
  const _WeeklyDaysEditor({
    required this.selectedDays,
    required this.onChanged,
  });

  final Set<int> selectedDays;
  final ValueChanged<Set<int>> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ActionChip(
              key: const ValueKey('bot_schedule_shortcut_daily'),
              label: Text(l.botScheduleEveryDay),
              visualDensity: VisualDensity.compact,
              onPressed: () => onChanged({0, 1, 2, 3, 4, 5, 6}),
            ),
            ActionChip(
              key: const ValueKey('bot_schedule_shortcut_weekdays'),
              label: Text(l.botScheduleWeekdays),
              visualDensity: VisualDensity.compact,
              onPressed: () => onChanged({1, 2, 3, 4, 5}),
            ),
            ActionChip(
              key: const ValueKey('bot_schedule_shortcut_weekends'),
              label: Text(l.botScheduleWeekends),
              visualDensity: VisualDensity.compact,
              onPressed: () => onChanged({0, 6}),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (var d = 0; d < 7; d++) ...[
              if (d > 0) const SizedBox(width: 4),
              Expanded(
                child: FilterChip(
                  key: ValueKey('bot_schedule_day_$d'),
                  showCheckmark: false,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 6,
                  ),
                  labelPadding: EdgeInsets.zero,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  label: SizedBox(
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        scheduleWeekdayLabel(l, d),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                  selected: selectedDays.contains(d),
                  onSelected: (selected) {
                    final next = Set<int>.of(selectedDays);
                    if (selected) {
                      next.add(d);
                    } else if (next.length > 1) {
                      next.remove(d);
                    }
                    onChanged(next);
                  },
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _MonthlyDayEditor extends StatelessWidget {
  const _MonthlyDayEditor({required this.dayOfMonth, required this.onChanged});

  final int dayOfMonth;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: DropdownButtonFormField<int>(
            key: ValueKey(('bot_schedule_month_day', dayOfMonth)),
            initialValue: dayOfMonth,
            isExpanded: true,
            decoration: const InputDecoration(border: OutlineInputBorder()),
            items: [
              for (var day = 1; day <= 31; day++)
                DropdownMenuItem(
                  value: day,
                  child: Text(l.botScheduleDayOfMonth(day)),
                ),
              DropdownMenuItem(value: -1, child: Text(l.botScheduleMonthEnd)),
            ],
            onChanged: (value) {
              if (value != null) onChanged(value);
            },
          ),
        ),
        const SizedBox(width: 8),
        ChoiceChip(
          key: const ValueKey('bot_schedule_month_end'),
          showCheckmark: false,
          label: Text(l.botScheduleMonthEnd),
          selected: dayOfMonth == -1,
          onSelected: (selected) => onChanged(selected ? -1 : 1),
        ),
      ],
    );
  }
}

class _ScheduleTimesEditor extends StatelessWidget {
  const _ScheduleTimesEditor({
    required this.times,
    required this.onAdd,
    required this.onEdit,
    required this.onRemove,
  });

  final List<String> times;
  final VoidCallback onAdd;
  final ValueChanged<String> onEdit;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final time in times)
          InputChip(
            key: ValueKey('bot_schedule_time_$time'),
            avatar: const Icon(Icons.access_time_rounded, size: 16),
            label: Text(time),
            deleteIcon: Icon(
              Icons.close_rounded,
              key: ValueKey('bot_schedule_time_remove_$time'),
              size: 16,
            ),
            onPressed: () => onEdit(time),
            onDeleted: times.length > 1 ? () => onRemove(time) : null,
          ),
        if (times.length < 12)
          ActionChip(
            key: const ValueKey('bot_schedule_add_time'),
            avatar: const Icon(Icons.add_rounded, size: 16),
            label: Text(l.botScheduleAddTime),
            onPressed: onAdd,
          ),
      ],
    );
  }
}

class _IntervalTimingEditor extends StatelessWidget {
  const _IntervalTimingEditor({
    required this.controller,
    required this.isHours,
    required this.onUnitChanged,
    required this.onPreset,
  });

  final TextEditingController controller;
  final bool isHours;
  final ValueChanged<bool> onUnitChanged;
  final void Function(int value, bool hours) onPreset;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('bot_schedule_interval_value'),
                controller: controller,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              key: const ValueKey('bot_schedule_interval_min'),
              showCheckmark: false,
              label: Text(l.botScheduleUnitMinutes),
              selected: !isHours,
              onSelected: (_) => onUnitChanged(false),
            ),
            const SizedBox(width: 6),
            ChoiceChip(
              key: const ValueKey('bot_schedule_interval_hr'),
              showCheckmark: false,
              label: Text(l.botScheduleUnitHours),
              selected: isHours,
              onSelected: (_) => onUnitChanged(true),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (value, hours, label) in [
              (15, false, l.botScheduleEveryMinutes(15)),
              (30, false, l.botScheduleEveryMinutes(30)),
              (1, true, l.botScheduleEveryHours(1)),
              (6, true, l.botScheduleEveryHours(6)),
              (24, true, l.botScheduleEveryHours(24)),
            ])
              ActionChip(
                label: Text(label),
                visualDensity: VisualDensity.compact,
                onPressed: () => onPreset(value, hours),
              ),
          ],
        ),
      ],
    );
  }
}
