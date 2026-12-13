import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../providers/bridge_cubits.dart';
import '../../widgets/auto_review_escalation_badge.dart';
import '../../widgets/bubbles/ask_user_question_widget.dart';
import '../../widgets/session_card.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';
import 'state/bot_state.dart';

/// A timeline request can open its own chat's panel without pushing a route.
class WorkerReviewRequested extends Notification {
  WorkerReviewRequested(this.approval);
  final WorkerApproval approval;
}

class BotWorkerPanel extends StatefulWidget {
  const BotWorkerPanel({
    super.key,
    required this.thread,
    required this.child,
    this.onRequest,
    this.onInstruct,
    this.onSchedule,
    this.latest,
    this.instructionActive = false,
    this.scheduleActive = false,
    required this.onJump,
  });
  final BotThread thread;
  final Widget child;
  final ValueChanged<String> onJump;
  final VoidCallback? onRequest, onSchedule;
  final ValueChanged<BotSource>? onInstruct;
  final bool instructionActive, scheduleActive;
  final Widget? latest;
  @override
  State<BotWorkerPanel> createState() => _BotWorkerPanelState();
}

class _BotWorkerPanelState extends State<BotWorkerPanel> {
  bool _open = false;
  WorkerApproval? _selection;
  bool _failed = false;
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _select(WorkerApproval? value, {bool open = true, bool failed = false}) {
    if (open && !_open) {
      // Give the cards room to show the request and follow-up controls.
      // Choosing a worker puts focus back in the same draft.
      FocusManager.instance.primaryFocus?.unfocus();
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _open = open;
      _selection = value;
      _failed = failed;
    });
  }

  void _respond(
    WorkerApproval reviewed,
    WorkerDecision decision, [
    String? answer,
  ]) {
    if (!mounted ||
        _selection != reviewed ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final cubit = context.read<BotCubit>();
    if (!cubit.respondToWorker(reviewed, decision, answer: answer)) {
      _select(null, failed: true);
      return;
    }
    _select(null, open: cubit.workerApprovals(widget.thread.bot.id).isNotEmpty);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<ActiveSessionsCubit?>();
    final thread = widget.thread;
    final cubit = context.watch<BotCubit>();
    final pending = cubit.workerApprovals(thread.bot.id);
    final operations = thread.operations.any((op) => op.pending);
    final workerCount = thread.targets.where((worker) => worker.owned).length;
    final welcome =
        thread.posts.isEmpty && thread.operations.isEmpty && !thread.bot.busy;
    final visible = workerCount > 0 || operations;
    final expanded = visible && _open;
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final label = pending.isEmpty
        ? workerCount == 0
              ? l.botPending
              : l.botWorkers
        : '${l.botApproval} · ${pending.length}';
    final panel = NotificationListener<WorkerReviewRequested>(
      onNotification: (event) {
        _select(event.approval);
        return true;
      },
      child: LayoutBuilder(
        builder: (context, box) {
          final height = box.maxHeight;
          final horizontal = expanded || height < 180;
          return Column(
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Leave the latest reply and its links reachable at offset zero.
                    Padding(
                      padding: horizontal
                          ? EdgeInsets.only(bottom: height >= 130 ? 64 : 0)
                          : EdgeInsets.only(left: 56, right: welcome ? 56 : 0),
                      child: widget.child,
                    ),
                    if (widget.latest != null)
                      Positioned(right: 12, bottom: 12, child: widget.latest!),
                    Positioned(
                      left: 12,
                      bottom: 12,
                      child: TextFieldTapRegion(
                        child: Flex(
                          direction: horizontal
                              ? Axis.horizontal
                              : Axis.vertical,
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            if (widget.onRequest != null)
                              FloatingActionButton.small(
                                heroTag: null,
                                key: const ValueKey('bot_delegate'),
                                tooltip: l.botRequest,
                                backgroundColor: widget.instructionActive
                                    ? colors.primary
                                    : null,
                                foregroundColor: widget.instructionActive
                                    ? colors.onPrimary
                                    : null,
                                onPressed: widget.onRequest,
                                child: const Icon(Icons.add_rounded),
                              ),
                            if (widget.onSchedule != null)
                              FloatingActionButton.small(
                                heroTag: null,
                                key: const ValueKey('bot_schedule_mode_button'),
                                tooltip: l.botScheduleMode,
                                backgroundColor: widget.scheduleActive
                                    ? colors.primary
                                    : null,
                                foregroundColor: widget.scheduleActive
                                    ? colors.onPrimary
                                    : null,
                                onPressed: widget.onSchedule,
                                child: const Icon(Icons.event_repeat_rounded),
                              ),
                            if (visible && !expanded)
                              FloatingActionButton.small(
                                heroTag: null,
                                key: const ValueKey('bot_worker_approvals'),
                                tooltip: label,
                                onPressed: () => _select(pending.singleOrNull),
                                child: Badge.count(
                                  count: pending.length,
                                  isLabelVisible: pending.isNotEmpty,
                                  offset: const Offset(10, -10),
                                  backgroundColor: colors.error,
                                  textColor: colors.onError,
                                  child: const Icon(Icons.layers_rounded),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (expanded)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (height * .60).clamp(
                      0,
                      (height - 68).clamp(0, height),
                    ),
                  ),
                  child: Card(
                    margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                    color: colors.surfaceContainerHigh,
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: (height * .28).clamp(0, 44),
                          child: Row(
                            children: [
                              const SizedBox(width: 16),
                              Expanded(
                                child: Text(
                                  pending.isEmpty && workerCount > 0
                                      ? '${l.botWorkers} · $workerCount'
                                      : label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey('worker_panel_history'),
                                tooltip: l.botWorkerHistory,
                                icon: const Icon(Icons.history),
                                onPressed: () =>
                                    openWorkerHistory(context, thread.bot.id),
                              ),
                              CloseButton(
                                key: const ValueKey('worker_approvals_close'),
                                onPressed: () => _select(null, open: false),
                              ),
                            ],
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                            child: _WorkerList(
                              thread: thread,
                              compact: height < 320,
                              pending: pending,
                              selection: _selection,
                              failed: _failed,
                              onSelect: _select,
                              onRespond: _respond,
                              onInstruct:
                                  widget.onInstruct == null ||
                                      _selection?.request.usesAskUserUi == true
                                  ? null
                                  : (worker) {
                                      _select(null, open: false);
                                      widget.onInstruct!(worker);
                                    },
                              onJump: (id) {
                                // Closing the last question view discards its draft.
                                if (_selection?.request.usesAskUserUi != true) {
                                  _select(null, open: false);
                                }
                                widget.onJump(id);
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
    return BlocListener<BotCubit, BotState>(
      listenWhen: (before, after) => !before.restoring && after.restoring,
      listener: (_, _) {
        // Decisions are scoped to the socket they were reviewed on. Require a
        // fresh selection without labelling a still-pending request expired.
        if (_selection != null || _failed) _select(null, open: _open);
      },
      child: panel,
    );
  }
}

class _WorkerList extends StatelessWidget {
  const _WorkerList({
    required this.thread,
    required this.compact,
    required this.pending,
    required this.selection,
    required this.failed,
    required this.onSelect,
    required this.onRespond,
    required this.onInstruct,
    required this.onJump,
  });
  final BotThread thread;
  final bool compact;
  final List<WorkerApproval> pending;
  final ValueChanged<BotSource>? onInstruct;
  final WorkerApproval? selection;
  final bool failed;
  final ValueChanged<WorkerApproval?> onSelect;
  final void Function(WorkerApproval, WorkerDecision, [String?]) onRespond;
  final ValueChanged<String> onJump;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final sessions = {
      for (final s
          in context.read<ActiveSessionsCubit?>()?.state ??
              const <SessionInfo>[])
        (s.id, s.provider, s.claudeSessionId): s,
    };
    final selected = selection;
    final current = selected == null
        ? null
        : pending.where(selected.matches).firstOrNull;
    final requests = {for (final item in pending) item.worker.id: item};
    final workers = [
      if (current != null) current.worker,
      for (final item in pending)
        if (item != current) item.worker,
      for (final worker in thread.targets)
        if (worker.owned && !requests.containsKey(worker.id)) worker,
    ];

    // Follow the same conversation across session restarts. Older targets
    // without a conversation ID can only be matched by session ID.
    final conversations = {
      for (final worker in workers)
        if (worker.conversationId != null)
          (worker.provider, worker.conversationId): worker,
    };
    final sessionsById = {
      for (final worker in workers) (worker.provider, worker.id): worker,
    };
    final byWorker = <String, List<BotOperation>>{};
    final other = <BotOperation>[];
    for (final op in thread.operations.reversed.where((op) => op.pending)) {
      final target = op.target;
      final owner = target == null
          ? null
          : target.conversationId == null
          ? sessionsById[(target.provider, target.id)]
          : conversations[(target.provider, target.conversationId)];
      if (owner == null || owner.projectId != target?.projectId) {
        other.add(op);
      } else {
        (byWorker[owner.id] ??= []).add(op);
      }
    }

    final names = <String, String>{};
    final seen = <String>{};
    final duplicates = <String>{};
    for (final worker in workers) {
      final live = sessions[(worker.id, worker.provider, worker.conversationId)]
          ?.name
          ?.trim();
      final name = live != null && live.isNotEmpty ? live : worker.name;
      names[worker.id] = name;
      if (!seen.add(name)) duplicates.add(name);
    }
    // A short viewport may show only the foot of the card.
    String? pendingLabel(BotSource worker) {
      if (!compact) return null;
      final name = names[worker.id]!;
      return duplicates.contains(name) ? '$name · ${worker.id}' : name;
    }

    bool canInstruct(BotSource worker) {
      final live =
          sessions[(worker.id, worker.provider, worker.conversationId)];
      return requests[worker.id] == null &&
          (live == null || live.status == worker.status) &&
          thread.canInstruct(worker);
    }

    return Column(
      children: [
        if (failed || selected != null && current == null)
          Text(failed ? l.botUnavailable : l.botExpired),
        for (final worker in workers)
          _WorkerCard(
            key: ValueKey(worker.id),
            worker: worker,
            name: names[worker.id]!,
            duplicate: duplicates.contains(names[worker.id]),
            session:
                sessions[(worker.id, worker.provider, worker.conversationId)] ??
                requests[worker.id]?.session,
            operations: [
              for (final op in byWorker[worker.id] ?? const <BotOperation>[])
                _PendingOperation(
                  operation: op,
                  label: pendingLabel(worker),
                  jump: onJump,
                ),
              if (onInstruct != null && canInstruct(worker))
                BotWorkerInstructionLink(
                  key: ValueKey('bot_worker_instruct_${worker.id}'),
                  worker: worker,
                  onInstruct: onInstruct!,
                ),
            ],
            request: requests[worker.id],
            onOpen: () => openBotSource(context, worker, thread),
            onSelect: onSelect,
            details:
                current != null &&
                    selected != null &&
                    worker.id == current.worker.id
                ? _ReviewDetails(
                    key: ObjectKey(selected),
                    approval: selected,
                    onOpen: () => openBotSource(context, worker, thread),
                    onDecision: (decision, [answer]) =>
                        onRespond(selected, decision, answer),
                  )
                : null,
          ),
        if (other.isNotEmpty)
          Wrap(
            spacing: 8,
            children: [
              for (final op in other)
                _PendingOperation(
                  operation: op,
                  jump: onJump,
                  label:
                      op.target?.name ??
                      op.project ??
                      operationName(l, op.kind),
                ),
            ],
          ),
      ],
    );
  }
}

class _WorkerCard extends StatelessWidget {
  const _WorkerCard({
    super.key,
    required this.worker,
    required this.name,
    required this.duplicate,
    required this.session,
    required this.operations,
    required this.request,
    required this.details,
    required this.onOpen,
    required this.onSelect,
  });
  final BotSource worker;
  final String name;
  final bool duplicate;
  final SessionInfo? session;
  final List<Widget> operations;
  final WorkerApproval? request;
  final Widget? details;
  final VoidCallback onOpen;
  final ValueChanged<WorkerApproval?> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final info =
        session?.copyWith(name: name) ??
        SessionInfo(
          id: worker.id,
          provider: worker.provider,
          claudeSessionId: worker.conversationId,
          name: name,
          projectPath: '',
          createdAt: '',
          lastActivityAt: '',
          status: worker.status ?? '',
          lastMessage: worker.lastMessage ?? '',
        );
    final statusText = request != null
        ? l.botApproval
        : switch (info.status) {
            'idle' => l.liteModeIdle,
            'running' => l.liteModeRunning,
            'starting' => l.liteModeStarting,
            'waiting_approval' => l.liteModeWaiting,
            'compacting' => l.liteModeCompacting,
            '' => l.botUnknown,
            _ => info.status,
          };
    return Column(
      children: [
        RunningSessionCard(
          session: info,
          projectNameOverride: worker.project.isEmpty ? null : worker.project,
          isSelected: details != null,
          onTap: request == null
              ? onOpen
              : () => onSelect(details == null ? request : null),
          embedded: (
            status: Row(
              key: ValueKey('worker_review_${worker.id}'),
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 116),
                  child: Text(
                    statusText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: request == null
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.primary,
                    ),
                  ),
                ),
                Icon(
                  details == null
                      ? Icons.chevron_right_rounded
                      : Icons.expand_more,
                  size: 16,
                ),
              ],
            ),
            footer: operations.isEmpty && (!duplicate || details != null)
                ? null
                : Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (duplicate && details == null)
                        Text(worker.id, style: theme.textTheme.bodySmall),
                      ...operations,
                    ],
                  ),
          ),
        ),
        ?details,
      ],
    );
  }
}

class _PendingOperation extends StatelessWidget {
  const _PendingOperation({
    required this.operation,
    required this.label,
    required this.jump,
  });
  final BotOperation operation;
  final String? label;
  final ValueChanged<String> jump;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final op = operation;
    return ActionChip(
      key: ValueKey('bot_pending_${op.id}'),
      visualDensity: VisualDensity.compact,
      backgroundColor: colors.primary.withValues(alpha: .08),
      side: BorderSide(color: colors.primary.withValues(alpha: .18)),
      shape: const StadiumBorder(),
      labelStyle: theme.textTheme.labelMedium?.copyWith(color: colors.primary),
      avatar: Icon(
        op.approval || op.proposed ? Icons.pending_actions : Icons.schedule,
        color: colors.primary,
        size: 16,
      ),
      label: Text(
        [operationStatus(l, op), ?label].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onPressed: () => jump(op.id),
    );
  }
}

class _ReviewDetails extends StatelessWidget {
  const _ReviewDetails({
    super.key,
    required this.approval,
    required this.onOpen,
    required this.onDecision,
  });
  final WorkerApproval approval;
  final VoidCallback onOpen;
  final void Function(WorkerDecision decision, [String? answer]) onDecision;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final worker = approval.worker;
    final session = approval.session;
    final request = approval.request;
    final plan = request.toolName == 'ExitPlanMode';
    final info = request.presentation;
    final provider = botProviderName(worker.provider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(provider, style: theme.textTheme.labelMedium),
          Text(
            '${worker.id} · ${session.worktreePath ?? session.projectPath}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 6),
          if (request.autoReview case final review?)
            AutoReviewEscalationBadge(autoReview: review),
          if (request.usesAskUserUi)
            AskUserQuestionWidget(
              // The shared draft store otherwise uses the bare tool id, which
              // can collide across workers. Only send the original request id.
              toolUseId:
                  'worker:${identityHashCode(approval)}:${worker.id}:${request.toolUseId}',
              input: request.input,
              agentName: provider,
              onAnswer: (_, answer) =>
                  onDecision(WorkerDecision.answer, answer),
            )
          else ...[
            Text(
              plan ? l.planApproval : info.title,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            SelectableText(
              plan
                  ? request.input['plan'] as String? ?? info.summary
                  : info.summary,
            ),
            if (info.primaryTarget case final String target when !plan)
              Container(
                margin: const EdgeInsets.symmetric(vertical: 10),
                padding: const EdgeInsets.all(12),
                color: theme.colorScheme.surfaceContainerHigh,
                child: SelectableText(
                  target,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ),
            for (final line in info.secondaryDetails) Text(line),
            ExpansionTile(
              dense: true,
              tilePadding: EdgeInsets.zero,
              title: Text(l.guardianApprovalDetails),
              expandedAlignment: AlignmentDirectional.centerStart,
              children: [SelectableText(info.rawDetails)],
            ),
            if (!request.isToolSuggestion)
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 10,
                children: [
                  if (request.canDecline)
                    OutlinedButton(
                      key: const ValueKey('worker_reject'),
                      onPressed: () => onDecision(WorkerDecision.reject),
                      child: Text(
                        plan
                            ? l.continuePlanning
                            : request.showsCancelAction
                            ? l.cancel
                            : l.reject,
                      ),
                    ),
                  if (request.canApprove)
                    FilledButton(
                      key: const ValueKey('worker_approve'),
                      onPressed: () => onDecision(WorkerDecision.approve),
                      child: Text(plan ? l.acceptPlan : l.approveOnce),
                    ),
                ],
              ),
          ],
          TextButton.icon(
            key: const ValueKey('worker_review_open_session'),
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: Text(l.botOpenWorker),
            onPressed: onOpen,
          ),
        ],
      ),
    );
  }
}
