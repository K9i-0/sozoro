import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/bridge_cubits.dart';
import '../../widgets/auto_review_escalation_badge.dart';
import '../../widgets/bubbles/ask_user_question_widget.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

/// Stays outside the horizontally scrolling operation strip. New prompts
/// never open a route, move focus out of the composer, or select a request.
class BotWorkerApprovalButton extends StatelessWidget {
  const BotWorkerApprovalButton({super.key, required this.botId});
  final String botId;

  @override
  Widget build(BuildContext context) {
    context.watch<ActiveSessionsCubit?>();
    final pending = context.watch<BotCubit>().workerApprovals(botId);
    if (pending.isEmpty) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final label = '${l.botApproval} · ${pending.length}';
    void open() => showWorkerApprovals(context, botId, pending.singleOrNull);
    if (MediaQuery.textScalerOf(context).scale(14) > 19) {
      return IconButton(
        key: const ValueKey('bot_worker_approvals'),
        tooltip: label,
        icon: Badge.count(
          count: pending.length,
          child: const Icon(Icons.pending_actions_rounded),
        ),
        onPressed: open,
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 10),
      child: TextButton.icon(
        key: const ValueKey('bot_worker_approvals'),
        style: TextButton.styleFrom(
          foregroundColor: colors.onTertiaryContainer,
          backgroundColor: colors.tertiaryContainer,
          visualDensity: VisualDensity.compact,
        ),
        icon: const Icon(Icons.pending_actions_rounded, size: 17),
        label: Text(label, maxLines: 1),
        onPressed: open,
      ),
    );
  }
}

Future<void> showWorkerApprovals(
  BuildContext context,
  String botId,
  WorkerApproval? initial,
) async {
  final cubit = context.read<BotCubit>();
  final sessions = context.read<ActiveSessionsCubit?>();
  final source = await showModalBottomSheet<BotSource>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (_) => MultiBlocProvider(
      providers: [
        BlocProvider.value(value: cubit),
        if (sessions != null) BlocProvider.value(value: sessions),
      ],
      child: _ReviewSheet(botId: botId, initial: initial),
    ),
  );
  if (!context.mounted || source == null) return;
  final thread = cubit.state.threads[botId];
  if (thread != null) openBotSource(context, source, thread);
}

class _ReviewSheet extends StatefulWidget {
  const _ReviewSheet({required this.botId, required this.initial});
  final String botId;
  final WorkerApproval? initial;
  @override
  State<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends State<_ReviewSheet> {
  late WorkerApproval? _selection = widget.initial;
  bool _failed = false;

  void _select(WorkerApproval? value) => setState(() {
    _selection = value;
    _failed = false;
  });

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
      setState(() {
        _selection = null;
        _failed = true;
      });
      return;
    }
    _select(null);
    if (cubit.workerApprovals(widget.botId).isEmpty) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<ActiveSessionsCubit?>();
    final cubit = context.watch<BotCubit>();
    final pending = cubit.workerApprovals(widget.botId);
    final selected = _selection;
    final current = selected == null
        ? null
        : pending.where(selected.matches).firstOrNull;
    final valid = selected != null && current != null;
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: FractionallySizedBox(
          heightFactor: .85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 6, 6),
                child: Row(
                  children: [
                    if (valid && pending.length > 1)
                      BackButton(
                        key: const ValueKey('worker_approvals_back'),
                        onPressed: () => _select(null),
                      ),
                    Expanded(
                      child: Text(
                        '${l.botWorkers} · ${l.botApproval} (${pending.length})',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    CloseButton(key: const ValueKey('worker_approvals_close')),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: valid
                    ? _ReviewDetails(
                        key: ObjectKey(selected),
                        approval: selected,
                        name: current.name,
                        onDecision: (decision, [answer]) =>
                            _respond(selected, decision, answer),
                      )
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          if (_failed || selected != null || pending.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                _failed ? l.botUnavailable : l.botExpired,
                              ),
                            ),
                          for (final item in pending)
                            Card(
                              key: ObjectKey(item.request),
                              child: ListTile(
                                key: ValueKey(
                                  'worker_review_${item.worker.id}',
                                ),
                                title: Text(
                                  '${item.worker.project} · ${item.name}',
                                ),
                                subtitle: Text(
                                  [
                                    '${botProviderName(item.worker.provider)} · ${item.worker.id}',
                                    '${item.request.displayToolName} · ${item.request.presentation.primaryTarget ?? item.request.summary}',
                                  ].join('\n'),
                                  maxLines: 4,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: const Icon(
                                  Icons.chevron_right_rounded,
                                ),
                                onTap: () => _select(item),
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

class _ReviewDetails extends StatelessWidget {
  const _ReviewDetails({
    super.key,
    required this.approval,
    required this.name,
    required this.onDecision,
  });
  final WorkerApproval approval;
  final String name;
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
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(name, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          '$provider · ${worker.project} · ${worker.id}',
          style: theme.textTheme.bodyMedium,
        ),
        Text(
          session.worktreePath ?? session.projectPath,
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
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
            onAnswer: (_, answer) => onDecision(WorkerDecision.answer, answer),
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
        const SizedBox(height: 12),
        TextButton.icon(
          key: const ValueKey('worker_review_open_session'),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: Text(l.botOpenWorker),
          onPressed: () => Navigator.pop(context, worker),
        ),
      ],
    );
  }
}
