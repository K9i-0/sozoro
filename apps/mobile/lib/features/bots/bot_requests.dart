import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../theme/provider_style.dart';
import 'bot_client.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'bot_watches.dart';
import 'state/bot_cubit.dart';

String operationName(AppLocalizations l, String kind) => switch (kind) {
  'start' => l.botNewWorker,
  'send' => l.botSend,
  'supplement' => l.botSupplement,
  'stop' => l.botStopWorker,
  'pauseWatch' => l.botWatchPause,
  'resumeWatch' => l.botWatchResume,
  'removeWatch' => l.botWatchRemove,
  'watch' => l.botWatches,
  _ => l.botRequest,
};

String operationStatus(AppLocalizations l, BotOperation op) {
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

Future<String?> composeRequest(
  BuildContext context,
  BotThread thread, {
  String? target,
  bool supplement = false,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (context) =>
      _RequestComposer(thread: thread, target: target, supplement: supplement),
);

class _RequestComposer extends StatefulWidget {
  const _RequestComposer({
    required this.thread,
    this.target,
    required this.supplement,
  });
  final bool supplement;
  final BotThread thread;
  final String? target;
  @override
  State<_RequestComposer> createState() => _RequestComposerState();
}

class _RequestComposerState extends State<_RequestComposer> {
  final _text = TextEditingController();
  final _ids = <String, String>{};
  late String _provider = widget.thread.bot.provider;
  BotProject? _project;
  BotSource? _target;
  late bool _start = widget.target == null;
  bool _worktree = false;
  late String? _kind = widget.supplement ? 'supplement' : null;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    final thread = widget.thread;
    _project = context.read<BotCubit>().state.assigned(thread.bot).firstOrNull;
    _target = widget.target == null
        ? thread.targets.where((t) => t.canSend).firstOrNull
        : thread.target(widget.target!);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send(BotJson action) async {
    if (_sending) return;
    final cubit = context.read<BotCubit>();
    // An acknowledgement can disappear after the worker has started.
    // Retrying unchanged text and destination reuses its original id.
    final expected = <String, dynamic>{
      if (_start) 'roots': _project!.roots,
      if (!_start) ...{
        'provider': _target!.provider,
        'conversationId': ?_target!.conversationId,
        'projectId': ?_target!.projectId,
      },
    };
    final id = _ids.putIfAbsent(jsonEncode([action, expected]), botId);
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await cubit.execute(widget.thread.bot.id, id, action, expected: expected);
      if (mounted) Navigator.pop(context, id);
    } catch (error) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = botErrorCode(error);
        });
      }
    }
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
    final project = projects
        .where(
          (p) => p.id == _project?.id && listEquals(p.roots, _project?.roots),
        )
        .firstOrNull
        ?.id;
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
    final actions = <String>[
      if (!waiting && target != null) 'send',
      if (running) 'supplement',
      if (target?.owned == true) 'stop',
    ];
    // A running target that goes idle must not silently turn an immediate
    // supplement into a new request. Require a deliberate change of mode.
    final kind = _start ? 'start' : _kind ?? (!waiting ? 'send' : null);
    final stop = kind == 'stop';
    final valid = _start
        ? projects.any((p) => p.id == project)
        : actions.contains(kind);
    final label = kind == 'send' && running
        ? l.botQueue
        : operationName(l, kind ?? '');
    final ready =
        valid &&
        state.visible &&
        !_sending &&
        (stop || _text.text.trim().isNotEmpty);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
          children: [
            Text(l.botRequest, style: Theme.of(context).textTheme.titleLarge),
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
                  items: [
                    for (final p in projects)
                      DropdownMenuItem(
                        value: p.id,
                        child: Text(p.name, overflow: TextOverflow.ellipsis),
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
                value: _provider,
                onChanged: (value) => setState(() => _provider = value),
              ),
              SwitchListTile.adaptive(
                key: const ValueKey('bot_worktree'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.botWorktree, style: theme.textTheme.titleSmall),
                subtitle: Text(
                  projects
                          .where((p) => p.id == project)
                          .firstOrNull
                          ?.roots
                          .join('\n') ??
                      '',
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
                  _kind = null;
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
                    detail: waiting ? l.botSent : null,
                  ),
                ),
              if (actions.isNotEmpty)
                Material(
                  borderRadius: BorderRadius.circular(12),
                  color: colors.surfaceContainerHigh,
                  clipBehavior: Clip.antiAlias,
                  child: RadioGroup<String>(
                    groupValue: kind,
                    onChanged: (action) => setState(() => _kind = action),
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
                              action == 'send' && running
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
              if (_kind != null && !actions.contains(_kind))
                BotErrorBanner(
                  _kind == 'supplement'
                      ? 'supplement_refused'
                      : 'scope_changed',
                ),
            ],
            if ((_start && _project != null && project == null) ||
                (!_start && _target != null && target == null))
              const BotErrorBanner('scope_changed'),
            if (!stop) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('bot_request_text'),
                controller: _text,
                minLines: 3,
                maxLines: 8,
                maxLength: 12000,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: l.botPrompt,
                  labelStyle: labelStyle,
                  alignLabelWithHint: true,
                  counterText: '',
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
            if (_error != null) BotErrorBanner(_error!),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('bot_execute'),
              style: stop
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    )
                  : null,
              onPressed: !ready
                  ? null
                  : () => _send({
                      'kind': kind,
                      if (_start) ...{
                        'projectId': project,
                        'provider': _provider,
                        'useWorktree': _worktree,
                      } else
                        'targetId': target!.id,
                      if (!stop) 'prompt': _text.text.trim(),
                    }),
              icon: Icon(
                stop ? Icons.stop_circle_outlined : Icons.send_rounded,
                size: 18,
              ),
              label: Text(_start ? l.botApprove : label),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> viewOriginal(BuildContext context, BotOperation operation) async {
  final l = AppLocalizations.of(context);
  final reply = operation.reply;
  if (reply == null) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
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
                onPressed: () => Clipboard.setData(ClipboardData(text: reply)),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
                child: SizedBox(
                  width: double.infinity,
                  child: SelectableText(
                    reply,
                    key: const ValueKey('bot_original_text'),
                  ),
                ),
              ),
            ),
          ],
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
      'failure' => colors.error,
      'done' ||
      'reply' => theme.extension<AppColors>()?.statusPlan ?? colors.secondary,
      _ when op.pending => colors.primary,
      _ => secondary,
    };
    final target = op.target;
    final label = target?.label ?? op.project;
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
            DecoratedBox(
              decoration: ShapeDecoration(
                shape: const StadiumBorder(),
                color: statusColor.withValues(alpha: .1),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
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
          detail: botTime(op.createdAt),
        ),
      ],
    );
  }
}

class BotRequestCard extends StatelessWidget {
  const BotRequestCard({
    super.key,
    required this.thread,
    required this.operation,
    required this.jump,
  });
  final BotThread thread;
  final BotOperation operation;
  final ValueChanged<String?> jump;

  @override
  Widget build(BuildContext context) {
    final op = operation;
    final cubit = context.read<BotCubit>();
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final a = op.action;
    final title = op.kind == 'supplement' && !op.proposed
        ? l.botSupplementTitle
        : op.kind == 'send' &&
              op.proposed &&
              thread.target(op.target?.id ?? '')?.status == 'running'
        ? l.botQueue
        : operationName(l, op.kind);
    final target = op.target;
    final liveTarget = target != null && op.live
        ? thread.target(target.id)
        : null;
    final running = liveTarget?.status == 'running';
    final canSend =
        !op.proposed &&
        liveTarget != null &&
        liveTarget.canSend &&
        (!thread.waitingFor(liveTarget.id) || running);
    final id = thread.bot.id;
    final watch = thread.watches.where((w) => w.id == a['watchId']).firstOrNull;
    final prompt = a['prompt'] as String?;
    final report = op.reportId;
    final hasReport = report != null && thread.posts.any((m) => m.id == report);
    final isWatch = op.kind.toLowerCase().contains('watch');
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
              icon: isWatch
                  ? Icons.notifications_active_outlined
                  : op.voice
                  ? Icons.call_outlined
                  : Icons.account_tree_outlined,
              onOpen: op.live && target != null
                  ? () => openBotSource(context, target, thread)
                  : null,
            ),
            const SizedBox(height: 4),
            if (op.kind == 'watch')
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
              if (op.kind == 'start') ...[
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
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 4),
                  child: SelectableText(prompt),
                ),
            ],
            if (op.status == 'unknown')
              Text(
                '${l.botLastChecked} ${botTime(op.updatedAt)}',
                style: theme.textTheme.bodySmall,
              ),
            if (op.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: BotErrorBanner(op.error!),
              ),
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
            if (op.reply != null || hasReport || canSend || op.proposed)
              const Divider(height: 16, thickness: .5),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                if (op.reply != null)
                  BotLink(
                    key: ValueKey('bot_original_${op.id}'),
                    onPressed: () => viewOriginal(context, op),
                    icon: Icons.article_outlined,
                    label: l.botViewOriginal,
                  ),
                if (hasReport)
                  BotLink(
                    onPressed: () => jump(report),
                    icon: Icons.arrow_downward_rounded,
                    label: l.botViewReport,
                  ),
                if (canSend)
                  BotLink(
                    icon: running ? Icons.bolt_outlined : Icons.add_rounded,
                    emphasized: true,
                    onPressed: () async {
                      final sent = await composeRequest(
                        context,
                        thread,
                        target: liveTarget.id,
                        supplement: running,
                      );
                      if (sent != null && context.mounted) jump(null);
                    },
                    label: running ? l.botSupplement : l.botRequest,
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
                    onPressed: () =>
                        botAction(context, () => cubit.execute(id, op.id, a)),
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
