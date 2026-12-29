import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/provider_style.dart';
import 'bot_client.dart';
import 'bot_markdown.dart';
import 'bot_models.dart';
import 'bot_project_picker.dart';
import 'bot_schedules.dart';
import 'bot_ui.dart';
import 'bot_watches.dart';
import 'bot_worker_approvals.dart';
import 'state/bot_cubit.dart';
import 'state/bot_state.dart';

/// Immutable destination selected for the unified Bot composer's worker
/// instruction mode.
@immutable
sealed class BotInstructionTarget {
  const BotInstructionTarget();

  String get provider;
  String? get projectId;

  /// Build the bridge `action` payload for [BotCubit.execute].
  BotJson buildAction(String prompt);

  /// Build the `expected` snapshot for [BotCubit.execute].
  BotJson buildExpected();
}

/// Starts a new worker session in the selected project.
@immutable
final class BotStartWorkerTarget extends BotInstructionTarget {
  const BotStartWorkerTarget({
    required this.projectId,
    required this.projectName,
    required this.roots,
    required this.provider,
    required this.useWorktree,
  });

  @override
  final String projectId;
  final String projectName;
  final List<String> roots;
  @override
  final String provider;
  final bool useWorktree;

  @override
  BotJson buildAction(String prompt) => {
    'kind': 'start',
    'projectId': projectId,
    'provider': provider,
    'useWorktree': useWorktree,
    'prompt': prompt,
  };

  @override
  BotJson buildExpected() => {'roots': roots};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotStartWorkerTarget &&
          other.projectId == projectId &&
          other.projectName == projectName &&
          listEquals(other.roots, roots) &&
          other.provider == provider &&
          other.useWorktree == useWorktree;

  @override
  int get hashCode => Object.hash(
    projectId,
    projectName,
    Object.hashAll(roots),
    provider,
    useWorktree,
  );
}

/// Sends a request or immediate supplement to an existing session.
@immutable
final class BotSessionTarget extends BotInstructionTarget {
  factory BotSessionTarget.fromSource(
    BotSource source, {
    required String kind,
  }) => BotSessionTarget(
    targetId: source.id,
    kind: kind,
    provider: source.provider,
    conversationId: source.conversationId,
    projectId: source.projectId,
    label: source.label,
  );

  const BotSessionTarget({
    required this.targetId,
    required this.kind,
    required this.provider,
    required this.conversationId,
    required this.projectId,
    required this.label,
  });

  final String targetId;

  /// Either `'send'` or `'supplement'`.
  final String kind;
  @override
  final String provider;
  final String? conversationId;
  @override
  final String? projectId;
  final String label;

  @override
  BotJson buildAction(String prompt) => {
    'kind': kind,
    'targetId': targetId,
    'prompt': prompt,
  };

  @override
  BotJson buildExpected() => {
    'provider': provider,
    'conversationId': ?conversationId,
    'projectId': ?projectId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotSessionTarget &&
          other.targetId == targetId &&
          other.kind == kind &&
          other.provider == provider &&
          other.conversationId == conversationId &&
          other.projectId == projectId &&
          other.label == label;

  @override
  int get hashCode =>
      Object.hash(targetId, kind, provider, conversationId, projectId, label);
}

/// Result returned by [selectRequestTarget].
@immutable
sealed class BotTargetPickerResult {
  const BotTargetPickerResult();
}

/// User selected a destination to feed into the unified composer.
@immutable
final class BotTargetSelected extends BotTargetPickerResult {
  const BotTargetSelected(this.target);
  final BotInstructionTarget target;
}

/// User directly stopped an owned worker from the sheet.
@immutable
final class BotTargetStopped extends BotTargetPickerResult {
  const BotTargetStopped(this.operationId, {required this.targetId});
  final String operationId;
  final String targetId;
}

/// Validates [target] against the live [thread] and [state].
///
/// Returns `null` when sending is allowed, or a Bot error code (`scope_changed`,
/// `supplement_refused`, `disconnected`) when the destination/mode is no longer
/// valid. Preserves the safety rule that a running worker becoming idle must
/// never silently turn a `supplement` into a `send`.
String? validateBotInstructionTarget(
  BotInstructionTarget target,
  BotThread thread,
  BotState state,
) {
  if (!state.visible) return 'disconnected';
  switch (target) {
    case BotStartWorkerTarget():
      final matched = state
          .assigned(thread.bot)
          .any(
            (p) =>
                p.id == target.projectId && listEquals(p.roots, target.roots),
          );
      return matched ? null : 'scope_changed';
    case BotSessionTarget():
      final live = thread.targets
          .where(
            (t) =>
                t.canSend &&
                t.id == target.targetId &&
                t.provider == target.provider &&
                t.conversationId == target.conversationId &&
                t.projectId == target.projectId,
          )
          .firstOrNull;
      if (live == null) return 'scope_changed';
      final waiting = thread.waitingFor(live.id);
      final running = live.status == 'running';
      if (target.kind == 'supplement') {
        return running ? null : 'supplement_refused';
      }
      if (target.kind == 'send') {
        return waiting ? 'scope_changed' : null;
      }
      return 'scope_changed';
  }
}

/// Resolves the project directory path for `@` file mention completion while
/// [target] is active in the composer.
String? resolveBotInstructionProjectPath(
  BotInstructionTarget target,
  String botId,
  BotState state,
  BridgeService? bridge,
) {
  final bot = state.bot(botId);
  if (bot == null) return null;
  final project = state
      .assigned(bot)
      .where((p) => p.id == target.projectId)
      .firstOrNull;
  if (project == null) return null;
  switch (target) {
    case BotStartWorkerTarget():
      if (!listEquals(project.roots, target.roots)) return null;
      final first = project.roots.firstOrNull?.trim();
      return first != null && first.isNotEmpty ? first : null;
    case BotSessionTarget():
      // Runtime sessions and the Bot thread arrive independently. Never
      // substitute the main checkout for a missing or replaced worker.
      final session = bridge?.sessions
          .where((s) => s.id == target.targetId)
          .firstOrNull;
      if (session == null ||
          session.provider != target.provider ||
          session.claudeSessionId != target.conversationId ||
          !project.roots.contains(session.projectPath) ||
          (session.workspace?.projectId != null &&
              session.workspace?.projectId != target.projectId)) {
        return null;
      }
      final worktree = session.worktreePath;
      return worktree != null && worktree.isNotEmpty
          ? worktree
          : session.projectPath;
  }
}

/// Opens the worker destination & action picker bottom sheet.
Future<BotTargetPickerResult?> selectRequestTarget(
  BuildContext context,
  BotThread thread, {
  BotInstructionTarget? initial,
  String? targetId,
  bool supplement = false,
}) => showModalBottomSheet<BotTargetPickerResult>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (context) => BotTargetPickerSheet(
    thread: thread,
    initial: initial,
    targetId: targetId,
    supplement: supplement,
  ),
);

/// Bottom sheet for choosing a worker destination (start new worker vs
/// existing session + action) to feed into the unified chat composer, or
/// directly stopping an owned worker.
class BotTargetPickerSheet extends StatefulWidget {
  const BotTargetPickerSheet({
    super.key,
    required this.thread,
    this.initial,
    this.targetId,
    this.supplement = false,
  });

  final BotThread thread;
  final BotInstructionTarget? initial;
  final String? targetId;
  final bool supplement;

  @override
  State<BotTargetPickerSheet> createState() => _BotTargetPickerSheetState();
}

class _BotTargetPickerSheetState extends State<BotTargetPickerSheet> {
  final _stopIds = <String, String>{};
  late String _provider;
  BotProject? _project;
  BotSource? _target;
  bool _missingInitialTarget = false;
  late bool _start;
  bool _worktree = false;
  String? _kind;
  String? _error;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    final thread = widget.thread;
    final assigned = context.read<BotCubit>().state.assigned(thread.bot);
    final initial = widget.initial;
    switch (initial) {
      case BotStartWorkerTarget():
        _start = true;
        _provider = initial.provider;
        _worktree = initial.useWorktree;
        _project =
            assigned
                .where(
                  (p) =>
                      p.id == initial.projectId &&
                      listEquals(p.roots, initial.roots),
                )
                .firstOrNull ??
            BotProject({
              'id': initial.projectId,
              'name': initial.projectName,
              'roots': initial.roots,
            });
        _target = thread.targets.where((t) => t.canSend).firstOrNull;
        _kind = null;
      case BotSessionTarget():
        _start = false;
        _provider = thread.bot.provider;
        _project = assigned.firstOrNull;
        final live = thread.target(initial.targetId);
        if (live != null &&
            live.provider == initial.provider &&
            live.conversationId == initial.conversationId &&
            live.projectId == initial.projectId) {
          _target = live;
        } else {
          _target = null;
          _missingInitialTarget = true;
        }
        _kind = initial.kind;
      case null:
        _start = widget.targetId == null;
        _provider = thread.bot.provider;
        _project = assigned.firstOrNull;
        _target = widget.targetId == null
            ? thread.targets.where((t) => t.canSend).firstOrNull
            : thread.target(widget.targetId!);
        _kind = widget.supplement ? 'supplement' : null;
    }
  }

  Future<void> _executeStop(BotSource target) async {
    if (_stopping) return;
    final cubit = context.read<BotCubit>();
    final action = <String, dynamic>{'kind': 'stop', 'targetId': target.id};
    final expected = <String, dynamic>{
      'provider': target.provider,
      'conversationId': ?target.conversationId,
      'projectId': ?target.projectId,
    };
    final id = _stopIds.putIfAbsent(jsonEncode([action, expected]), botId);
    setState(() {
      _stopping = true;
      _error = null;
    });
    try {
      await cubit.execute(widget.thread.bot.id, id, action, expected: expected);
      if (mounted) {
        Navigator.pop(context, BotTargetStopped(id, targetId: target.id));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _stopping = false;
          _error = botErrorCode(error);
        });
      }
    }
  }

  void _confirmSelection({
    required BotProject? project,
    required BotSource? target,
    required String provider,
    required String kind,
  }) {
    final BotInstructionTarget selected;
    if (_start) {
      final p = project!;
      selected = BotStartWorkerTarget(
        projectId: p.id,
        projectName: p.name,
        roots: List<String>.unmodifiable(p.roots),
        provider: provider,
        useWorktree: _worktree,
      );
    } else {
      selected = BotSessionTarget.fromSource(target!, kind: kind);
    }
    Navigator.pop(context, BotTargetSelected(selected));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    final labelStyle = TextStyle(color: secondary);
    final state = context.watch<BotCubit>().state;
    final thread = state.threads[widget.thread.bot.id] ?? widget.thread;
    final projects = state.assigned(thread.bot);
    // A bot can still run on an agent that no new work should go to.
    final offered = [
      for (final provider in offeredBotProviders(
        context,
        state.workerProviders,
        inUse: (_) => false,
      ))
        provider.value,
    ];
    final provider = offered.contains(_provider) ? _provider : offered.first;
    final matchedProject = projects
        .where(
          (p) => p.id == _project?.id && listEquals(p.roots, _project?.roots),
        )
        .firstOrNull;
    final project = matchedProject?.id;
    final targets = thread.targets.where((t) => t.canSend).toList();
    final target = targets
        .where(
          (t) =>
              t.id == _target?.id &&
              t.provider == _target?.provider &&
              t.conversationId == _target?.conversationId &&
              t.projectId == _target?.projectId,
        )
        .firstOrNull;
    final waiting = target != null && thread.waitingFor(target.id);
    final running = target?.status == 'running';
    final awaitingApproval = target?.status == 'waiting_approval';
    final actions = <String>[
      if (!waiting && target != null) 'send',
      if (running) 'supplement',
      if (target?.owned == true) 'stop',
    ];
    // A running target that goes idle must not silently turn an immediate
    // supplement into a new request. Require a deliberate change of mode.
    final kind = _start ? 'start' : _kind ?? (!waiting ? 'send' : null);
    final stop = kind == 'stop';
    final valid = _start ? matchedProject != null : actions.contains(kind);
    final ready = valid && state.ready && !_stopping;
    final showScopeChanged =
        (_start && _project != null && matchedProject == null) ||
        (!_start &&
            (_missingInitialTarget || _target != null) &&
            target == null);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
          children: [
            Text(l.botRequest, style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                backgroundColor: colors.surfaceContainerHigh,
                selectedBackgroundColor: colors.primary.withValues(alpha: .10),
                foregroundColor: secondary,
                selectedForegroundColor: colors.primary,
                side: BorderSide(color: colors.outlineVariant),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                textStyle: theme.textTheme.labelLarge,
              ),
              segments: [
                ButtonSegment(value: true, label: Text(l.botNewWorker)),
                ButtonSegment(value: false, label: Text(l.botToSession)),
              ],
              selected: {_start},
              onSelectionChanged: (value) => setState(() {
                _start = value.first;
                _kind = null;
                _error = null;
              }),
            ),
            const SizedBox(height: 16),
            if (_start) ...[
              if (projects.isEmpty)
                Text(l.botNoProjects)
              else
                DropdownButtonFormField<String>(
                  key: ValueKey(('bot_request_project', project)),
                  initialValue: project,
                  decoration: InputDecoration(
                    labelText: l.botProjects,
                    labelStyle: labelStyle,
                  ),
                  isExpanded: true,
                  itemHeight: null,
                  items: [
                    for (final p in projects)
                      DropdownMenuItem(
                        value: p.id,
                        child:
                            projects.any(
                              (other) =>
                                  other.id != p.id && other.name == p.name,
                            )
                            ? BotProjectLabel(p)
                            : Text(p.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => setState(
                    () => _project = projects
                        .where((p) => p.id == value)
                        .firstOrNull,
                  ),
                ),
              BotSection(l.botProvider),
              BotProviderSelector(
                value: provider,
                providers: state.workerProviders,
                onChanged: (value) => setState(() => _provider = value),
              ),
              SwitchListTile.adaptive(
                key: const ValueKey('bot_worktree'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.botWorktree, style: theme.textTheme.titleSmall),
                subtitle: Text(
                  matchedProject?.roots.map(shortenHomePath).join('\n') ?? '',
                  style: theme.textTheme.bodySmall?.copyWith(color: secondary),
                ),
                value: _worktree,
                onChanged: (value) => setState(() => _worktree = value),
              ),
            ] else if (targets.isEmpty)
              Text(l.botNoTargets)
            else ...[
              DropdownButtonFormField<String>(
                key: ValueKey(('bot_destination', target?.id)),
                initialValue: target?.id,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l.botDestination,
                  labelStyle: labelStyle,
                ),
                selectedItemBuilder: (context) => [
                  for (final t in targets)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        t.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                itemHeight: null,
                items: [
                  for (final t in targets)
                    DropdownMenuItem(
                      value: t.id,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.label),
                            _RequestMeta(provider: t.provider, target: t),
                          ],
                        ),
                      ),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _target = thread.target(value!);
                  _missingInitialTarget = false;
                  _kind = null;
                  _error = null;
                }),
              ),
              if (target != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
                  child: _RequestMeta(
                    provider: target.provider,
                    target: target,
                    // Long selected names can hide even an ID suffix.
                    alwaysShowId: true,
                    detail: awaitingApproval
                        ? l.botApproval
                        : waiting
                        ? l.botSent
                        : null,
                  ),
                ),
              if (actions.isNotEmpty)
                Material(
                  borderRadius: BorderRadius.circular(12),
                  color: colors.surfaceContainerHigh,
                  clipBehavior: Clip.antiAlias,
                  child: RadioGroup<String>(
                    groupValue: kind,
                    onChanged: (action) => setState(() {
                      _kind = action;
                      _error = null;
                    }),
                    child: Column(
                      children: [
                        for (final action in actions)
                          RadioListTile<String>(
                            key: ValueKey('bot_request_$action'),
                            value: action,
                            contentPadding: const EdgeInsetsDirectional.only(
                              start: 4,
                              end: 12,
                            ),
                            title: Text(
                              action == 'send' && (running || awaitingApproval)
                                  ? l.botQueue
                                  : operationName(l, action),
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: action == 'stop'
                                    ? colors.error
                                    : colors.onSurface,
                              ),
                            ),
                            subtitle: action == 'supplement' && waiting
                                ? Text(
                                    l.botSupplementHint,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: secondary,
                                    ),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ),
                ),
              if (_kind != null && target != null && !actions.contains(_kind))
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: BotErrorBanner(
                    _kind == 'supplement'
                        ? 'supplement_refused'
                        : 'scope_changed',
                  ),
                ),
            ],
            if (showScopeChanged)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: BotErrorBanner('scope_changed'),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: BotErrorBanner(_error!),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('bot_execute'),
              style: stop
                  ? FilledButton.styleFrom(backgroundColor: colors.error)
                  : null,
              onPressed: !ready
                  ? null
                  : stop
                  ? () => _executeStop(target!)
                  : () => _confirmSelection(
                      project: matchedProject,
                      target: target,
                      provider: provider,
                      kind: kind!,
                    ),
              icon: Icon(
                stop ? Icons.stop_circle_outlined : Icons.check_rounded,
                size: 18,
              ),
              label: Text(stop ? l.botStopWorker : l.botSetDestination),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> viewOriginal(
  BuildContext context,
  String botId,
  BotOperation operation,
) async {
  final l = AppLocalizations.of(context);
  final reply = operation.reply;
  if (reply == null) return;
  final cubit = context.read<BotCubit>();
  final sourceBridge = cubit.bridgeId;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => BlocListener<BotCubit, BotState>(
      listenWhen: (_, next) =>
          !next.visible ||
          cubit.bridgeId != sourceBridge ||
          next.threads[botId]?.operation(operation.id) == null,
      listener: (context, _) {
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      },
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .78,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(operation.target?.label ?? l.botReply),
                subtitle: _RequestMeta(
                  provider: operation.target?.provider,
                  target: operation.target,
                  detail: botTime(operation.updatedAt),
                ),
                trailing: IconButton(
                  tooltip: l.copy,
                  icon: const Icon(Icons.copy_rounded),
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: reply)),
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
                  child: SizedBox(
                    width: double.infinity,
                    child: SelectionArea(
                      key: const ValueKey('bot_original_text'),
                      child: BotMarkdown(
                        botId: botId,
                        text: reply,
                        operation: operation,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _RequestMeta extends StatelessWidget {
  const _RequestMeta({
    required this.provider,
    this.target,
    this.detail,
    this.alwaysShowId = false,
  });
  final bool alwaysShowId;
  final String? provider;
  final BotSource? target;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: botSecondaryText(context));
    final raw = provider;
    final source = target;
    final info = detail;
    final logo = raw == null ? null : providerFromRaw(raw);
    return Wrap(
      spacing: 10,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (raw != null && logo != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProviderIcon(
                logo,
                color: providerStyleFor(context, logo).foreground,
                size: 13,
              ),
              const SizedBox(width: 4),
              Flexible(child: Text(botProviderName(raw), style: style)),
            ],
          ),
        if (source != null &&
            (alwaysShowId || source.uniqueLabel != source.label))
          Text(source.id, style: style),
        if (info != null) Text(info, style: style),
      ],
    );
  }
}

class _RequestHeader extends StatelessWidget {
  const _RequestHeader({
    required this.operation,
    required this.title,
    required this.icon,
    required this.onOpen,
  });

  final BotOperation operation;
  final String title;
  final IconData icon;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final op = operation;
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    final colors = theme.colorScheme;
    final statusColor = switch (op.status) {
      'failure' when !op.issueDismissed => colors.error,
      'done' ||
      'reply' => theme.extension<AppColors>()?.statusPlan ?? colors.secondary,
      _ when op.pending => colors.primary,
      _ => secondary,
    };
    final target = op.target;
    final proposedName = op.action['workerName'] as String?;
    final label =
        target?.label ??
        (proposedName == null
            ? op.project
            : [if (op.project != null) op.project, proposedName].join(' · '));
    final provider = target?.provider ?? op.action['provider'] as String?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.end,
          spacing: 8,
          overflowSpacing: 6,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: secondary),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (op.isAuto) ...[
                  DecoratedBox(
                    key: ValueKey('bot_auto_badge_${op.id}'),
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: colors.secondaryContainer,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Text(
                        l.botAutoExecuted,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSecondaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: const StadiumBorder(),
                    color: statusColor.withValues(alpha: .1),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    child: Text(
                      operationStatus(l, op),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: statusColor,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (label != null)
          Padding(
            padding: EdgeInsets.symmetric(vertical: onOpen == null ? 6 : 0),
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 6,
              children: [
                Text(label, style: theme.textTheme.bodyMedium),
                if (onOpen != null)
                  BotLink(
                    key: ValueKey('bot_open_worker_${op.id}'),
                    icon: Icons.open_in_new_rounded,
                    label: op.approval ? l.botOpenApproval : l.botOpenWorker,
                    emphasized: op.approval,
                    onPressed: onOpen!,
                  ),
              ],
            ),
          )
        else
          const SizedBox(height: 8),
        _RequestMeta(
          provider: provider,
          target: target,
          detail: op.reconnected
              ? '${l.botReconnected} · ${botTime(op.createdAt)}'
              : botTime(op.createdAt),
        ),
      ],
    );
  }
}

class _WorkerImagePreviews extends StatelessWidget {
  const _WorkerImagePreviews(this.op);

  final BotOperation op;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.attachedImages(op.imageCount),
            style: Theme.of(context).textTheme.labelMedium,
          ),
          if (op.proposed)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                key: ValueKey('bot_forward_images_${op.id}'),
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preview in op.imagePreviews)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.memory(
                        base64Decode(preview),
                        width: 68,
                        height: 68,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) =>
                            const Icon(Icons.broken_image_outlined),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Renders a request prompt, collapsing long prompts on non-proposed
/// operations with a compact expand/collapse toggle.
class _RequestPrompt extends StatefulWidget {
  const _RequestPrompt({
    required this.operationId,
    required this.prompt,
    required this.collapsible,
  });

  final String operationId;
  final String prompt;
  final bool collapsible;

  static const _maxCollapsedChars = 180;
  static const _maxCollapsedNewlines = 3;

  static bool isLongPrompt(String text) =>
      text.length > _maxCollapsedChars ||
      '\n'.allMatches(text).length >= _maxCollapsedNewlines;

  @override
  State<_RequestPrompt> createState() => _RequestPromptState();
}

class _RequestPromptState extends State<_RequestPrompt> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final canCollapse =
        widget.collapsible && _RequestPrompt.isLongPrompt(widget.prompt);
    if (!canCollapse) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: SelectableText(widget.prompt),
      );
    }
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_expanded)
            SelectableText(widget.prompt)
          else
            Text(widget.prompt, maxLines: 3, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          TextButton.icon(
            key: ValueKey('bot_prompt_toggle_${widget.operationId}'),
            style: TextButton.styleFrom(
              foregroundColor: botSecondaryText(context),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: theme.textTheme.labelMedium,
            ),
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: Icon(
              _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 16,
            ),
            label: Text(_expanded ? l.botCollapsePrompt : l.botShowFullPrompt),
          ),
        ],
      ),
    );
  }
}

class BotRequestCard extends StatelessWidget {
  const BotRequestCard({
    super.key,
    required this.thread,
    required this.operation,
    required this.jump,
    this.onInstruct,
    this.onScheduleApproved,
    this.onSendScheduleError,
  });

  final BotThread thread;
  final BotOperation operation;
  final ValueChanged<String?> jump;
  final ValueChanged<BotSource>? onInstruct;
  final ValueChanged<BotOperation>? onScheduleApproved;
  final void Function(String errorPrompt, BotScheduleTarget target)?
  onSendScheduleError;

  @override
  Widget build(BuildContext context) {
    final op = operation;
    final cubit = context.read<BotCubit>();
    final state = context.watch<BotCubit>().state;
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final a = op.action;
    final title = op.kind == 'project'
        ? a['projectId'] == null
              ? l.createProject
              : l.editProject
        : op.kind == 'supplement' && !op.proposed
        ? l.botSupplementTitle
        : op.kind == 'send' &&
              op.proposed &&
              thread.target(op.target?.id ?? '')?.status == 'running'
        ? l.botQueue
        : operationName(l, op.kind);
    final target = op.target;
    final liveTarget = thread.liveTarget(op);
    final canSend =
        !op.proposed &&
        onInstruct != null &&
        liveTarget != null &&
        thread.canInstruct(liveTarget);
    final canCancelStarting = op.status == 'starting' && state.canAutoDelegate;
    final canStopLive =
        !op.proposed && op.waiting && liveTarget != null && liveTarget.owned;
    final resumeConvId =
        target?.conversationId ?? a['conversationId'] as String?;
    final resumeProjectId = target?.projectId ?? a['projectId'] as String?;
    final resumeProvider = target?.provider ?? a['provider'] as String?;
    final canResumeInterrupted =
        state.canResume &&
        op.status == 'unknown' &&
        !op.live &&
        resumeConvId != null &&
        resumeProjectId != null &&
        state.workerProviders.any((p) => p.value == resumeProvider) &&
        state.assigned(thread.bot).any((p) => p.id == resumeProjectId);
    final id = thread.bot.id;
    final watch = thread.watches.where((w) => w.id == a['watchId']).firstOrNull;
    final schedule = thread.schedule(a['scheduleId'] as String?);
    final prompt = a['prompt'] as String?;
    final report = op.reportId;
    final hasReport = report != null && thread.posts.any((m) => m.id == report);
    final isScheduleAction =
        op.kind == 'schedule' ||
        op.kind == 'pauseSchedule' ||
        op.kind == 'resumeSchedule' ||
        op.kind == 'removeSchedule';
    final isWatch = op.kind.toLowerCase().contains('watch') || isScheduleAction;
    return Material(
      key: ValueKey('bot_operation_${op.id}'),
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: op.proposed ? colors.primary : colors.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _RequestHeader(
              operation: op,
              title: title,
              icon: isScheduleAction
                  ? Icons.event_repeat_rounded
                  : isWatch
                  ? Icons.notifications_active_outlined
                  : op.kind == 'resume'
                  ? Icons.restore_rounded
                  : op.voice
                  ? Icons.call_outlined
                  : Icons.account_tree_outlined,
              onOpen: liveTarget != null
                  ? () {
                      final approval = op.approval
                          ? cubit
                                .workerApprovals(id)
                                .where(
                                  (item) =>
                                      item.worker.id == liveTarget.id &&
                                      item.worker.provider ==
                                          liveTarget.provider &&
                                      item.worker.projectId ==
                                          liveTarget.projectId &&
                                      item.worker.conversationId ==
                                          liveTarget.conversationId,
                                )
                                .firstOrNull
                          : null;
                      if (approval != null) {
                        WorkerReviewRequested(approval).dispatch(context);
                      } else {
                        openBotSource(context, liveTarget, thread);
                      }
                    }
                  : null,
            ),
            const SizedBox(height: 4),
            if (op.proposed && op.providerReview)
              Text(
                '${thread.bot.providerName} · ${l.autoReviewEscalatedFallback}',
              ),
            if (op.kind == 'project')
              _ProjectChange(action: a)
            else if (op.kind == 'schedule' && a['schedule'] is BotJson)
              ScheduleProposalDetails(
                botId: id,
                operationId: op.id,
                spec: ScheduleSpec.fromJson(a['schedule'] as BotJson),
                roots: op.roots,
                proposed: op.proposed,
                projectName: op.project,
                scheduleId: a['scheduleId'] as String?,
                onSendErrorToComposer: onSendScheduleError,
              )
            else if (isScheduleAction)
              Text(
                (a['scheduleName'] ??
                        schedule?.spec.name ??
                        a['scheduleId'] ??
                        l.botWatches)
                    .toString(),
              )
            else if (op.kind == 'watch')
              WatchDetails(
                spec: a['watch'] as BotJson,
                check: op.check!,
                roots: op.roots,
              )
            else if (isWatch)
              Text(
                (a['watchName'] ?? watch?.spec['name'] ?? a['watchId'])
                    .toString(),
              )
            else ...[
              if (op.kind == 'start' || op.kind == 'resume') ...[
                if (op.proposed)
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 6),
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 12,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          a['useWorktree'] == true
                              ? l.botWorktree
                              : l.botWorkLocation,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: botSecondaryText(context),
                          ),
                        ),
                        const SizedBox(height: 2),
                        SelectableText(
                          op.roots.join('\n'),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  )
                else if (op.roots.isNotEmpty || op.worktree != null)
                  ExpansionTile(
                    key: ValueKey('bot_location_${op.id}'),
                    dense: true,
                    tilePadding: EdgeInsets.zero,
                    minTileHeight: 38,
                    shape: const Border(),
                    collapsedShape: const Border(),
                    iconColor: botSecondaryText(context),
                    collapsedIconColor: botSecondaryText(context),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    title: Text(
                      a['useWorktree'] == true
                          ? l.botWorktree
                          : l.botWorkLocation,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: botSecondaryText(context),
                      ),
                    ),
                    children: [
                      SelectableText(
                        [?op.worktree, ...op.roots].join('\n'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
              ],
              if (prompt != null)
                _RequestPrompt(
                  operationId: op.id,
                  prompt: prompt,
                  collapsible: !op.proposed,
                ),
            ],
            if (op.imageCount > 0) _WorkerImagePreviews(op),
            if (op.issueDismissed)
              Text(
                op.status == 'unknown'
                    ? l.botRequestUnknown
                    : l.botRequestFailed,
                style: theme.textTheme.bodySmall,
              ),
            if (op.status == 'unknown')
              Text(
                op.isInterruptedByRestart
                    ? '${l.botInterruptedByRestart} · ${l.botLastChecked} ${botTime(op.updatedAt)}'
                    : '${l.botLastChecked} ${botTime(op.updatedAt)}',
                style: theme.textTheme.bodySmall,
              ),
            if (op.issueDismissed && op.error != null)
              Text(botError(l, op.error!), style: theme.textTheme.bodySmall)
            else if (op.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: BotErrorBanner(op.error!),
              ),
            if (!op.issueDismissed &&
                (op.status == 'unknown' || op.status == 'failure'))
              ResolveWorkerIssue(bot: thread.bot, operation: op),
            if (op.proposed && op.expiresAt != null)
              Row(
                children: [
                  Icon(
                    Icons.hourglass_bottom_rounded,
                    size: 13,
                    color: botSecondaryText(context),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      botTime(op.expiresAt!),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: botSecondaryText(context),
                      ),
                    ),
                  ),
                ],
              ),
            if (op.reply != null ||
                hasReport ||
                canSend ||
                canCancelStarting ||
                canStopLive ||
                canResumeInterrupted ||
                op.proposed)
              const Divider(height: 16, thickness: .5),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                if (op.reply != null)
                  BotLink(
                    key: ValueKey('bot_original_${op.id}'),
                    onPressed: () => viewOriginal(context, thread.bot.id, op),
                    icon: Icons.article_outlined,
                    label: l.botViewOriginal,
                  ),
                if (hasReport)
                  BotLink(
                    onPressed: () => jump(report),
                    icon: Icons.arrow_downward_rounded,
                    label: l.botViewReport,
                  ),
                if (canResumeInterrupted)
                  BotLink(
                    key: ValueKey('bot_resume_${op.id}'),
                    icon: Icons.restore_rounded,
                    emphasized: true,
                    onPressed: () => botAction(context, () async {
                      final project = state
                          .assigned(thread.bot)
                          .where((p) => p.id == resumeProjectId)
                          .firstOrNull;
                      await cubit.execute(
                        id,
                        botId(),
                        {
                          'kind': 'resume',
                          'projectId': resumeProjectId,
                          'provider': resumeProvider,
                          'conversationId': resumeConvId,
                          'sourceOperationId': op.id,
                        },
                        expected: project == null
                            ? null
                            : {'roots': project.roots},
                      );
                    }),
                    label: l.botResumeAction,
                  ),
                if (canCancelStarting)
                  TextButton(
                    key: ValueKey('bot_cancel_starting_${op.id}'),
                    onPressed: () => botAction(context, () async {
                      await cubit.send(
                        'cancel',
                        id: id,
                        args: {'operationId': op.id},
                      );
                    }),
                    child: Text(l.cancel),
                  ),
                if (canStopLive)
                  BotLink(
                    key: ValueKey('bot_stop_${op.id}'),
                    icon: Icons.stop_circle_outlined,
                    onPressed: () async {
                      final confirmed = await confirmBot(
                        context,
                        title: l.botStopWorker,
                        body: liveTarget.label,
                        destructive: true,
                      );
                      if (!confirmed || !context.mounted) return;
                      await botAction(context, () async {
                        await cubit.execute(
                          id,
                          botId(),
                          {'kind': 'stop', 'targetId': liveTarget.id},
                          expected: {
                            'provider': liveTarget.provider,
                            'conversationId': ?liveTarget.conversationId,
                            'projectId': ?liveTarget.projectId,
                          },
                        );
                      });
                    },
                    label: l.botStopWorker,
                  ),
                if (canSend)
                  BotWorkerInstructionLink(
                    key: ValueKey('bot_instruct_${op.id}'),
                    worker: liveTarget,
                    onInstruct: onInstruct!,
                  ),
                if (op.proposed) ...[
                  TextButton(
                    key: ValueKey('bot_cancel_${op.id}'),
                    onPressed: () => botAction(context, () async {
                      await cubit.send(
                        'cancel',
                        id: id,
                        args: {'operationId': op.id},
                      );
                    }),
                    child: Text(l.cancel),
                  ),
                  FilledButton(
                    key: ValueKey('bot_approve_${op.id}'),
                    onPressed: () => botAction(context, () async {
                      await cubit.execute(
                        id,
                        op.id,
                        a,
                        expected: op.imageCount > 0
                            ? {'imageCount': op.imagePreviews.length}
                            : null,
                      );
                      if (op.kind == 'schedule') {
                        onScheduleApproved?.call(op);
                      }
                    }),
                    child: Text(
                      isWatch
                          ? l.botWatchApprove
                          : op.kind == 'start'
                          ? l.botApprove
                          : title,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ProjectChange extends StatelessWidget {
  const _ProjectChange({required this.action});
  final BotJson action;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final previous = action['previous'] as BotJson?;
    final affected = botRows(action['affected']);
    final roots = botIds(action['roots']);
    final old = botIds(previous?['roots']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          [if (previous != null) previous['name'], action['name']].join(' → '),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (old.isNotEmpty && old.first != roots.first)
          Text('${l.primary}  ${old.first} → ${roots.first}'),
        for (final path in roots)
          SelectableText(
            '${old.contains(path) ? '' : '+ '}${path == roots.first ? '${l.primary} · ' : ''}$path',
          ),
        for (final path in old.where((path) => !roots.contains(path)))
          SelectableText('− $path'),
        if (previous == null) Text(l.botProjectUnassigned),
        if (affected.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            l.botProjectImpact,
            style: TextStyle(color: Theme.of(context).colorScheme.tertiary),
          ),
          for (final bot in affected)
            Text('• ${[bot['name'], ...botIds(bot['schedules'])].join(' · ')}'),
        ],
      ],
    );
  }
}
