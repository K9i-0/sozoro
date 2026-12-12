import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'bot_client.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

String _check(AppLocalizations l, String value) => switch (value) {
  'disk' => l.botWatchDisk,
  'issues' => l.botWatchIssues,
  'pulls' => l.botWatchPulls,
  'checks' => l.botWatchChecks,
  'worktrees' => l.botWatchTrees,
  _ => l.botWatchVersion,
};

String _mode(AppLocalizations l, String value) => switch (value) {
  'once' => l.botWatchOnce,
  'change' => l.botWatchChange,
  _ => l.botWatchCondition,
};

String _condition(AppLocalizations l, String check) => switch (check) {
  'disk' => l.botWatchFloor,
  'checks' => l.botWatchHasFailure,
  'worktrees' => l.botWatchHasTrees,
  _ => l.botWatchHasItems,
};

String _zone(DateTime local) {
  final minutes = local.timeZoneOffset.inMinutes;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${minutes < 0 ? '-' : '+'}${two(minutes.abs() ~/ 60)}:${two(minutes.abs() % 60)}';
}

class WatchDetails extends StatelessWidget {
  const WatchDetails({
    super.key,
    required this.spec,
    required this.check,
    required this.roots,
  });
  final BotJson spec, check;
  final List<String> roots;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final mode = spec['mode'] as String;
    final key = spec['check'] as String;
    final at = DateTime.fromMillisecondsSinceEpoch(spec['at'] as int);
    final zone = spec['timeZone'] as String;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(spec['name'] as String, style: theme.textTheme.titleSmall),
          Text('${_check(l, key)} · ${_mode(l, mode)}'),
          if (mode == 'condition')
            Text(
              [
                _condition(l, key),
                if (key == 'disk') spec['thresholdGB'],
              ].join(' '),
            ),
          Text(
            '${l.botWatchAt}  ${botTime(spec['at'] as int)} UTC${_zone(at)}',
          ),
          if (zone != _zone(at)) Text(zone),
          if (mode != 'once')
            Text('${l.botWatchInterval}  ${spec['intervalMinutes']}'),
          const SizedBox(height: 8),
          DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: SelectableText(
                [
                  if (roots.isNotEmpty) roots.first,
                  [check['command'], ...botIds(check['args'])].join(' '),
                  '${l.botWatchOutput}  ${check['output']}',
                ].join('\n'),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<String?> manageWatches(BuildContext context, BotThread thread) =>
    showBotEditor<String>(
      context,
      _Watches(thread: thread),
      fullscreenDialog: false,
    );

class _Watches extends StatelessWidget {
  const _Watches({required this.thread});
  final BotThread thread;

  Future<void> _edit(BuildContext context, BotWatch? watch) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _WatchEditor(botId: thread.bot.id, watch: watch),
    );
    if (id != null && context.mounted) Navigator.pop(context, id);
  }

  Future<void> _act(
    BuildContext context,
    BotWatch w,
    String kind,
    String label,
  ) async {
    final cubit = context.read<BotCubit>();
    final removing = kind == 'removeWatch';
    if (removing &&
        !await confirmBot(
          context,
          title: label,
          body: w.spec['name'] as String,
          destructive: true,
        )) {
      return;
    }
    if (!context.mounted) return;
    await botAction(
      context,
      () => cubit.execute(thread.bot.id, botId(), {
        'kind': kind,
        'watchId': w.id,
        'version': w.version,
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit>().state;
    final current = state.threads[thread.bot.id];
    final l = AppLocalizations.of(context);
    final available = state.visible && state.canWatch && current != null;
    return Scaffold(
      appBar: AppBar(
        leading: ModalRoute.of(context) is DialogRoute
            ? const CloseButton()
            : null,
        title: Text(l.botWatches),
        actions: [
          if (available)
            IconButton(
              key: const ValueKey('bot_watch_add'),
              tooltip: l.botNewWatch,
              onPressed: () => _edit(context, null),
              icon: const Icon(Icons.add),
            ),
        ],
      ),
      body: !available
          ? const BotScreenUnavailable(code: 'disabled')
          : SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(l.botWatchHint),
                      const SizedBox(height: 14),
                      if (current.watches.isEmpty)
                        OutlinedButton.icon(
                          onPressed: () => _edit(context, null),
                          icon: const Icon(Icons.add),
                          label: Text(l.botNewWatch),
                        ),
                      for (final w in current.watches)
                        Card(
                          key: ValueKey('bot_watch_${w.id}'),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  [
                                    switch (w.state) {
                                      'active' => l.botWatchActive,
                                      'paused' => l.botWatchPaused,
                                      'missed' => l.botWatchMissed,
                                      _ => l.botDone,
                                    },
                                    'v${w.version}',
                                    if (w.pending) l.botWatchPending,
                                  ].join(' · '),
                                  style: Theme.of(context).textTheme.labelLarge,
                                ),
                                WatchDetails(
                                  spec: w.spec,
                                  check: w.check,
                                  roots: w.roots,
                                ),
                                if (w.lastRun != null)
                                  Text(
                                    '${l.botWatchLast}  ${botTime(w.lastRun!)}',
                                  ),
                                if (w.state == 'active' &&
                                    !(w.spec['mode'] == 'once' && w.pending))
                                  Text(
                                    '${l.botWatchNext}  ${botTime(w.nextAt)}',
                                  ),
                                if (w.error != null) BotErrorBanner(w.error!),
                                Wrap(
                                  alignment: WrapAlignment.end,
                                  children: [
                                    if (w.state == 'active')
                                      TextButton(
                                        onPressed: () => _act(
                                          context,
                                          w,
                                          'pauseWatch',
                                          l.botWatchPause,
                                        ),
                                        child: Text(l.botWatchPause),
                                      ),
                                    if (w.state == 'paused' &&
                                        (w.spec['mode'] != 'once' ||
                                            w.nextAt >
                                                DateTime.now()
                                                    .millisecondsSinceEpoch))
                                      TextButton(
                                        onPressed: () => _act(
                                          context,
                                          w,
                                          'resumeWatch',
                                          l.botWatchResume,
                                        ),
                                        child: Text(l.botWatchResume),
                                      ),
                                    TextButton(
                                      onPressed: () => _edit(context, w),
                                      child: Text(
                                        w.state == 'missed' || w.state == 'done'
                                            ? l.botWatchRebook
                                            : l.edit,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: l.botWatchRemove,
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => _act(
                                        context,
                                        w,
                                        'removeWatch',
                                        l.botWatchRemove,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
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
}

class _WatchEditor extends StatefulWidget {
  const _WatchEditor({required this.botId, required this.watch});
  final String botId;
  final BotWatch? watch;
  @override
  State<_WatchEditor> createState() => _WatchEditorState();
}

class _WatchEditorState extends State<_WatchEditor> {
  BotJson get _old => widget.watch?.spec ?? const {};
  late final _name = TextEditingController(text: _old['name'] as String?);
  late final _interval = TextEditingController(
    text: (_old['intervalMinutes'] ?? 60).toString(),
  );
  late final _threshold = TextEditingController(
    text: (_old['thresholdGB'] ?? 10).toString(),
  );
  late String _checkKey = _old['check'] as String? ?? 'issues';
  late String _modeKey = _old['mode'] as String? ?? 'once';
  String? _project;
  @override
  void initState() {
    super.initState();
    final state = context.read<BotCubit>().state;
    final bot = state.bot(widget.botId);
    _project =
        _old['projectId'] as String? ??
        (bot == null ? null : state.assigned(bot).firstOrNull?.id);
  }

  late DateTime _at = _initialTime();
  bool _saving = false;
  String? _error;

  DateTime _initialTime() {
    final now = DateTime.now();
    final saved = widget.watch?.nextAt;
    if (saved != null && saved > now.millisecondsSinceEpoch) {
      return DateTime.fromMillisecondsSinceEpoch(saved);
    }
    return DateTime(now.year, now.month, now.day, now.hour, now.minute + 10);
  }

  @override
  void dispose() {
    _name.dispose();
    _interval.dispose();
    _threshold.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      initialDate: _at.isBefore(now) ? now : _at,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_at),
    );
    if (time == null || !mounted) return;
    setState(
      () => _at = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      ),
    );
  }

  Future<void> _propose(String project, String fallback) async {
    if (_saving) return;
    final interval = _modeKey == 'once' ? 5 : int.tryParse(_interval.text);
    final threshold = int.tryParse(_threshold.text);
    final disk = _modeKey == 'condition' && _checkKey == 'disk';
    if (interval == null ||
        interval < 5 ||
        interval > 43200 ||
        (disk && (threshold == null || threshold < 1 || threshold > 100000)) ||
        !_at.isAfter(DateTime.now())) {
      setState(() => _error = 'invalid_schedule');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final cubit = context.read<BotCubit>();
    try {
      final result = await cubit.send(
        'propose',
        id: widget.botId,
        args: {
          'action': {
            'kind': 'watch',
            'watchId': ?widget.watch?.id,
            'version': ?widget.watch?.version,
            'watch': {
              'name': _name.text.trim().isEmpty ? fallback : _name.text.trim(),
              'projectId': project,
              'check': _checkKey,
              'mode': _modeKey,
              'at': _at.millisecondsSinceEpoch,
              'timeZone': _zone(_at),
              'intervalMinutes': interval,
              if (disk) 'thresholdGB': threshold,
            },
          },
        },
      );
      if (mounted) Navigator.pop(context, result['operation']['id'] as String);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = botErrorCode(e);
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final state = context.watch<BotCubit>().state;
    final bot = state.bot(widget.botId);
    final projects = bot == null ? <BotProject>[] : state.assigned(bot);
    final project = projects.any((p) => p.id == _project) ? _project : null;
    final condition = _modeKey == 'condition';
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
          shrinkWrap: true,
          children: [
            Text(
              widget.watch == null ? l.botNewWatch : l.botEditWatch,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              maxLength: 80,
              key: const ValueKey('bot_watch_name'),
              decoration: InputDecoration(
                labelText: l.botName,
                counterText: '',
                hintText: _check(l, _checkKey),
              ),
            ),
            const SizedBox(height: 16),
            if (projects.isEmpty)
              Text(l.botNoProjects)
            else
              DropdownButtonFormField<String>(
                key: ValueKey(('bot_watch_project', project)),
                initialValue: project,
                isExpanded: true,
                decoration: InputDecoration(labelText: l.botProjects),
                items: [
                  for (final p in projects)
                    DropdownMenuItem(value: p.id, child: Text(p.name)),
                ],
                onChanged: (value) => setState(() => _project = value),
              ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              key: const ValueKey('bot_watch_check'),
              initialValue: _checkKey,
              isExpanded: true,
              decoration: InputDecoration(labelText: l.botWatchCheck),
              items: [
                for (final key in [
                  'issues',
                  'pulls',
                  'checks',
                  'disk',
                  'worktrees',
                  'codexVersion',
                ])
                  DropdownMenuItem(value: key, child: Text(_check(l, key))),
              ],
              onChanged: (value) => setState(() {
                _checkKey = value!;
                if (_checkKey == 'codexVersion' && condition) {
                  _modeKey = 'change';
                }
              }),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              key: ValueKey(('bot_watch_mode', _checkKey)),
              initialValue: _modeKey,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: l.botWatchMode,
                helperText: condition && _checkKey != 'disk'
                    ? _condition(l, _checkKey)
                    : null,
                helperMaxLines: 3,
              ),
              items: [
                for (final key in [
                  'once',
                  'change',
                  if (_checkKey != 'codexVersion') 'condition',
                ])
                  DropdownMenuItem(value: key, child: Text(_mode(l, key))),
              ],
              onChanged: (value) => setState(() => _modeKey = value!),
            ),
            if (condition && _checkKey == 'disk') ...[
              const SizedBox(height: 16),
              TextField(
                controller: _threshold,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: l.botWatchFloor),
              ),
            ],
            if (_modeKey != 'once') ...[
              const SizedBox(height: 16),
              TextField(
                controller: _interval,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: l.botWatchInterval),
              ),
            ],
            const SizedBox(height: 8),
            ListTile(
              key: const ValueKey('bot_watch_at'),
              contentPadding: EdgeInsets.zero,
              title: Text(l.botWatchAt),
              subtitle: Text(
                '${botTime(_at.millisecondsSinceEpoch)} UTC${_zone(_at)}',
              ),
              trailing: const Icon(Icons.calendar_month_outlined),
              onTap: _pickTime,
            ),
            if (_error != null) BotErrorBanner(_error!),
            FilledButton(
              key: const ValueKey('bot_watch_propose'),
              onPressed: project == null || _saving
                  ? null
                  : () => _propose(project, _check(l, _checkKey)),
              child: Text(l.botViewRequest),
            ),
          ],
        ),
      ),
    );
  }
}
