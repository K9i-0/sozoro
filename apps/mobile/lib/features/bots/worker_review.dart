import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import 'bot_ui.dart';
import 'worker_policy_client.dart';

class WorkerReviewHost extends StatefulWidget {
  const WorkerReviewHost({
    super.key,
    required this.navigatorKey,
    required this.child,
  });
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;
  @override
  State<WorkerReviewHost> createState() => _WorkerReviewHostState();
}

class _WorkerReviewHostState extends State<WorkerReviewHost> {
  final pending = <String, WorkerReviewMessage>{};
  StreamSubscription<ServerMessage>? messages;
  StreamSubscription<Object?>? status;
  DialogRoute<String>? route;
  String? active;
  late final bridge = context.read<BridgeService?>();
  @override
  void initState() {
    super.initState();
    status = bridge?.connectionStatus.listen((_) {
      if (bridge?.isConnected != true) {
        pending.clear();
        _dismiss();
      }
    });
    messages = bridge?.messages.listen((event) {
      if (event is! WorkerReviewMessage ||
          bridge?.supportsWorkerReview != true) {
        return;
      }
      if (event.details == null) {
        pending.remove(event.id);
        if (active == event.id) _dismiss();
      } else {
        pending[event.id] = event;
        _next();
      }
    });
  }

  void _dismiss() {
    final dialog = route;
    if (dialog != null && dialog.isActive) {
      dialog.navigator?.removeRoute(dialog);
    }
  }

  Future<void> _next() async {
    final nav = widget.navigatorKey.currentState;
    if (nav == null || active != null || pending.isEmpty) return;
    final message = pending.values.first;
    active = message.id;
    final epoch = bridge!.connectionEpoch;
    final dialog = DialogRoute<String>(
      context: nav.context,
      barrierDismissible: false,
      builder: (_) => WorkerReviewCard(details: message.details!),
    );
    route = dialog;
    final choice = await nav.push(dialog);
    if (!mounted) return;
    if (pending.remove(message.id) != null) {
      bridge!.decideWorker(epoch, message.id, choice ?? 'deny');
    }
    route = null;
    active = null;
    _next();
  }

  @override
  void dispose() {
    messages?.cancel();
    status?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

String _endpoint(dynamic value) => [
  if (value['projectId'] != '') value['projectId'],
  ...value['roots'],
].join('\n');

class WorkerReviewCard extends StatelessWidget {
  const WorkerReviewCard({super.key, required this.details});
  final Map<String, dynamic> details;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final launch = details['kind'] == 'launch';
    final lines = <String>[
      details['requester'],
      if (launch) ...[
        l.workerLaunchWarning,
        l.workerFrom,
        _endpoint(details['source']),
        l.workerTo,
        _endpoint(details['target']),
        [
          details['provider'],
          details['permissionMode'],
          if (details['useWorktree'] == true)
            'worktree ${details['worktreeBranch'] ?? ""}',
        ].join(' · '),
        details['prompt'],
      ] else ...[
        [details['scope'], details['scopeKey']].whereType<String>().join(' · '),
        for (final key in ['disabledProviders', 'autonomy', 'rules'])
          if (jsonEncode(details['before'][key]) !=
              jsonEncode(details['after'][key])) ...[
            switch (key) {
              'rules' => l.workerPolicyRules,
              'autonomy' => l.workerPolicyAutonomy,
              _ => l.workerPolicyBlockedTools,
            },
            ..._diff(key),
          ],
      ],
    ];
    return AlertDialog(
      key: const ValueKey('worker_review'),
      scrollable: true,
      title: Text(launch ? l.workerLaunchReview : l.workerPolicyReview),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(line),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, 'deny'),
          child: Text(l.reject),
        ),
        if (launch && details['persistent'] == true)
          OutlinedButton(
            onPressed: () => Navigator.pop(context, 'always'),
            child: Text(l.workerLaunchAlways),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context, 'once'),
          child: Text(launch ? l.workerLaunchOnce : l.save),
        ),
      ],
    );
  }

  Iterable<String> _diff(String key) sync* {
    final before = details['before'][key];
    final after = details['after'][key];
    if (key == 'rules') {
      for (final rule in before) {
        if (!after.any(
          (item) => item['id'] == rule['id'] && item['text'] == rule['text'],
        )) {
          yield '− ${jsonEncode(rule['text'])}';
        }
      }
      for (final rule in after) {
        if (!before.any(
          (item) => item['id'] == rule['id'] && item['text'] == rule['text'],
        )) {
          yield '+ ${jsonEncode(rule['text'])}';
        }
      }
    } else {
      yield '− ${jsonEncode(before)}';
      yield '+ ${jsonEncode(after)}';
    }
  }
}

class WorkerGrants extends StatefulWidget {
  const WorkerGrants({super.key, required this.bridge});
  final BridgeService bridge;
  @override
  State<WorkerGrants> createState() => _WorkerGrantsState();
}

class _WorkerGrantsState extends State<WorkerGrants> {
  late final epoch = widget.bridge.connectionEpoch;
  late var snapshot = WorkerPolicyClient(widget.bridge).fetch();
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ExpansionTile(
      key: const ValueKey('worker_grants'),
      title: Text(l.workerLaunchGrants),
      children: [
        FutureBuilder(
          future: snapshot,
          builder: (context, state) {
            if (state.hasError || epoch != widget.bridge.connectionEpoch) {
              return const BotErrorBanner('disconnected');
            }
            if (state.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            final grants = state.requireData.grants;
            if (grants.isEmpty) return Text(l.workerNoGrants);
            return Column(
              children: [
                for (final grant in grants)
                  ListTile(
                    title: Text(
                      '${_endpoint(grant['source'])}\n↓\n${_endpoint(grant['target'])}',
                    ),
                    trailing: IconButton(
                      tooltip: l.remove,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () {
                        if (widget.bridge.decideWorker(
                          epoch,
                          grant['id'],
                          'revoke',
                        )) {
                          setState(
                            () =>
                                snapshot = WorkerPolicyClient(widget.bridge)
                                    .fetch(),
                          );
                        }
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
