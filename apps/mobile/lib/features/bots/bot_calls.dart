import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import 'bot_avatar.dart';
import 'bot_editor.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';
import 'state/bot_state.dart';

class SessionCallButton extends StatelessWidget {
  const SessionCallButton({super.key, required this.sessionId});
  final String sessionId;
  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit?>()?.state;
    if (state == null ||
        !state.visible ||
        !state.canCall ||
        state.activeCall != null) {
      return const SizedBox.shrink();
    }
    return IconButton(
      key: const ValueKey('session_call_bot'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      tooltip: AppLocalizations.of(context).botCall,
      icon: const Icon(Icons.call_outlined, size: 18),
      onPressed: state.ready ? () => _chooseBot(context, [sessionId]) : null,
    );
  }
}

class BotCallButton extends StatelessWidget {
  const BotCallButton({super.key, required this.bot});
  final BotProfile bot;

  // Menu items run after their overlay closes. Use the host screen's context.
  static VoidCallback? action(BuildContext context, BotProfile bot) {
    final cubit = context.watch<BotCubit>();
    if (!cubit.state.ready || cubit.state.activeCall != null || bot.calling) {
      return null;
    }
    return () => botAction(context, () => cubit.call(bot.id, [], []));
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final l = AppLocalizations.of(context);
    if (!bot.isCodex || !cubit.state.canCall) return const SizedBox.shrink();
    return IconButton(
      key: ValueKey('bot_call_${bot.id}'),
      tooltip: bot.calling ? l.botConnected : l.botCall,
      onPressed: action(context, bot),
      icon: Icon(bot.calling ? Icons.call_rounded : Icons.call_outlined),
    );
  }
}

Future<void> selectSessionsForCall(BuildContext context) async {
  final cubit = context.read<BotCubit>();
  if (cubit.state.activeCall != null) {
    await _editSelection(context, cubit.state.activeCall!);
    return;
  }
  final selected = await _select(context);
  if (context.mounted && selected != null && selected.isNotEmpty) {
    await _chooseBot(context, selected);
  }
}

Future<void> _chooseBot(BuildContext context, List<String> selected) async {
  final cubit = context.read<BotCubit>();
  final l = AppLocalizations.of(context);
  await cubit.refresh();
  if (!context.mounted || !cubit.state.ready) return;
  final candidates = cubit.state.bots
      .where((bot) => bot.isCodex && selected.every(bot.sessionIds.contains))
      .toList();
  final last = cubit.preferred(selected.first);
  if (candidates.isEmpty) {
    final create = await confirmBot(
      context,
      title: l.botCallChoose,
      body: l.botNoCaller,
      action: l.botCreate,
    );
    if (create && context.mounted) await editBot(context, provider: 'codex');
    return;
  }
  if (!candidates.any((bot) => !bot.calling)) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l.botBusyError)));
    return;
  }
  final bot = candidates.length == 1
      ? candidates.single
      : await showModalBottomSheet<BotProfile>(
          context: context,
          useSafeArea: true,
          showDragHandle: true,
          builder: (context) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  title: Text(
                    l.botCallChoose,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                for (final bot in candidates)
                  ListTile(
                    key: ValueKey('bot_choose_${bot.id}'),
                    enabled: !bot.calling,
                    selected: bot.id == last,
                    leading: BotAvatar(bot: bot),
                    title: Text(bot.name),
                    subtitle: Text(
                      cubit.state.assigned(bot).map((p) => p.name).join(' · '),
                    ),
                    trailing: Icon(
                      bot.id == last ? Icons.history : Icons.call_outlined,
                    ),
                    onTap: () => Navigator.pop(context, bot),
                  ),
              ],
            ),
          ),
        );
  if (bot == null || !context.mounted) return;
  final shared = await _confirmSharing(context, bot, selected);
  if (shared == null || !context.mounted) return;
  await botAction(context, () => cubit.call(bot.id, selected, shared));
}

Future<List<String>?> _confirmSharing(
  BuildContext context,
  BotProfile bot,
  List<String> ids,
) async {
  final sessions = context.read<BridgeService>().sessions;
  final claude = sessions
      .where((s) => ids.contains(s.id) && providerFromSession(s) == 'claude')
      .toList();
  if (claude.isEmpty) return [];
  final l = AppLocalizations.of(context);
  final ok = await confirmBot(
    context,
    title: l.botClaudeShare,
    body: [
      l.botClaudeHint,
      bot.name,
      '',
      for (final session in claude) '${_sessionTitle(session)} · ${session.id}',
    ].join('\n'),
    action: l.botShare,
  );
  return ok ? claude.map((s) => s.id).toList() : null;
}

String providerFromSession(SessionInfo session) => session.provider ?? 'claude';
String _sessionTitle(SessionInfo session) => [
  session.projectName,
  if (session.name?.isNotEmpty ?? false) session.name,
].join(' · ');

String _sessionDetails(AppLocalizations l, SessionInfo session) => [
  botProviderName(providerFromSession(session)),
  switch (session.status) {
    'idle' => l.liteModeIdle,
    'running' => l.liteModeRunning,
    'starting' => l.liteModeStarting,
    'waiting_approval' => l.liteModeWaiting,
    'compacting' => l.liteModeCompacting,
    _ => session.status,
  },
  session.id,
].join(' · ');

Future<List<String>?> _select(BuildContext context, {BotCallState? call}) {
  final state = context.read<BotCubit>().state;
  final selected = <String>{...?call?.targets};
  final bot = call == null ? null : state.bot(call.botId);
  final sessions = context
      .read<BridgeService>()
      .sessions
      .where(
        (s) =>
            (bot == null || bot.sessionIds.contains(s.id)) &&
            s.status != 'stopped',
      )
      .toList();
  final l = AppLocalizations.of(context);
  return showModalBottomSheet<List<String>>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .75,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  l.botCallTargets,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                subtitle: call == null ? null : Text(l.botRemoveHint),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if (sessions.isEmpty) ListTile(title: Text(l.botNoTargets)),
                    for (final session in sessions)
                      CheckboxListTile(
                        key: ValueKey('bot_target_${session.id}'),
                        title: Text(_sessionTitle(session)),
                        subtitle: Text(_sessionDetails(l, session)),
                        value: selected.contains(session.id),
                        onChanged: (checked) => update(() {
                          if (checked == true) {
                            selected.add(session.id);
                          } else {
                            selected.remove(session.id);
                          }
                        }),
                      ),
                  ],
                ),
              ),
              if (selected.length > 32)
                Text(
                  l.botTooMany,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('bot_confirm_targets'),
                    onPressed:
                        selected.length > 32 ||
                            (selected.isEmpty && call == null)
                        ? null
                        : () => Navigator.pop(context, selected.toList()),
                    child: Text(
                      '${call == null ? l.botCall : l.save} · ${selected.length}',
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

Future<void> _editSelection(BuildContext context, BotCallState call) async {
  final cubit = context.read<BotCubit>();
  final bot = cubit.state.bot(call.botId);
  if (bot == null || !call.connected || call.changing) return;
  final targets = await _select(context, call: call);
  if (!context.mounted ||
      targets == null ||
      cubit.state.activeCall?.id != call.id) {
    return;
  }
  final shared = await _confirmSharing(context, bot, targets);
  if (shared != null &&
      context.mounted &&
      cubit.state.activeCall?.id == call.id) {
    await botAction(context, () => cubit.setTargets(targets, shared));
  }
}

/// Mounted above the router so a call can continue when the user opens a
/// worker approval or switches panes. Keep the navigator mounted throughout.
class BotCallHost extends StatelessWidget {
  const BotCallHost({
    super.key,
    required this.navigatorKey,
    required this.child,
  });
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit?>()?.state;
    final call = state?.activeCall;
    final error = state?.callError;
    final show = call != null || error != null;
    return Column(
      children: [
        if (show)
          Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: SafeArea(
              bottom: false,
              child: call == null
                  ? Row(
                      children: [
                        Expanded(child: BotErrorBanner(error!)),
                        IconButton(
                          onPressed: context.read<BotCubit>().clearCallError,
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    )
                  : _CallBar(call: call, navigatorKey: navigatorKey),
            ),
          ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: show,
            child: child,
          ),
        ),
      ],
    );
  }
}

class _CallBar extends StatelessWidget {
  const _CallBar({required this.call, required this.navigatorKey});
  final BotCallState call;
  final GlobalKey<NavigatorState> navigatorKey;
  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final thread = cubit.state.threads[call.botId];
    final bot = cubit.state.bot(call.botId);
    final l = AppLocalizations.of(context);
    final title =
        '${bot?.name ?? "Codex"} · ${call.connected ? l.botConnected : l.botConnecting}';
    final targets = call.targets
        .map((id) => thread?.target(id)?.uniqueLabel ?? id)
        .join(', ');
    final proposal = thread?.operations
        .where((op) => op.proposed && op.voice)
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              key: const ValueKey('bot_call_bar'),
              onTap: () =>
                  openBots(context, id: call.botId, operation: proposal?.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    if (targets.isNotEmpty)
                      Text(
                        targets,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    if (proposal != null)
                      Text(
                        '${l.botWaiting} ›',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // The persistent bar sits above the Navigator. A Tooltip here has
          // no Overlay ancestor. Keep accessible labels on the controls.
          Semantics(
            label: l.botCallTargets,
            child: IconButton(
              key: const ValueKey('bot_call_targets'),
              icon: Badge.count(
                count: call.targets.length,
                isLabelVisible: call.targets.isNotEmpty,
                child: const Icon(Icons.playlist_add_rounded),
              ),
              onPressed: call.connected && !call.changing
                  ? () {
                      final ctx = navigatorKey.currentState?.overlay?.context;
                      if (ctx != null) unawaited(_editSelection(ctx, call));
                    }
                  : null,
            ),
          ),
          Semantics(
            label: call.muted ? l.botUnmute : l.botMute,
            child: IconButton(
              key: const ValueKey('bot_call_mute'),
              onPressed: call.connected ? cubit.mute : null,
              icon: Icon(call.muted ? Icons.mic_off : Icons.mic),
            ),
          ),
          Semantics(
            label: l.botHangup,
            child: IconButton.filled(
              key: const ValueKey('bot_call_hangup'),
              style: IconButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => cubit.hangup(),
              icon: const Icon(Icons.call_end),
            ),
          ),
        ],
      ),
    );
  }
}
