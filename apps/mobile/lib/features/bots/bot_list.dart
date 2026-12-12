import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import 'bot_avatar.dart';
import 'bot_calls.dart';
import 'bot_editor.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

class BotTabs extends StatelessWidget {
  const BotTabs({required this.botsFirst, required this.selected, super.key});
  final bool botsFirst, selected;

  @override
  Widget build(BuildContext context) {
    final sessions = NavigationDestination(
      key: const ValueKey('bot_tab_sessions'),
      icon: const Icon(Icons.forum_outlined),
      selectedIcon: const Icon(Icons.forum_rounded),
      label: AppLocalizations.of(context).botSessions,
    );
    final attention = context.select<BotCubit, bool>(
      (c) => c.state.bots.any((b) => b.needsAttention),
    );
    final bots = NavigationDestination(
      key: const ValueKey('bot_tab_bots'),
      icon: Badge(
        isLabelVisible: attention,
        child: const Icon(Icons.smart_toy_outlined),
      ),
      selectedIcon: Badge(
        isLabelVisible: attention,
        child: const Icon(Icons.smart_toy_rounded),
      ),
      label: 'Bots',
    );
    return NavigationBar(
      height: 64,
      selectedIndex: selected == botsFirst ? 0 : 1,
      onDestinationSelected: (index) =>
          context.read<BotCubit>().selectTab((index == 0) == botsFirst),
      destinations: botsFirst ? [bots, sessions] : [sessions, bots],
    );
  }
}

class BotStories extends StatelessWidget {
  const BotStories({super.key, required this.embedded});
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit?>();
    if (cubit == null ||
        !cubit.state.visible ||
        cubit.state.showTabs(embedded)) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context);
    final state = cubit.state;
    final colors = Theme.of(context).colorScheme;
    if (state.error != null && !state.loaded) {
      return BotErrorBanner(state.error!, retry: cubit.refresh);
    }
    if (state.bots.isEmpty) {
      if (!state.loaded) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('bot_first'),
          icon: const Icon(Icons.add_circle_outline_rounded),
          label: Text(l.botCreate),
          onPressed: () => editBot(context),
        ),
      );
    }
    final call = state.canCall;
    final extent = 66 + MediaQuery.textScalerOf(context).scale(17);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SizedBox(
        height: extent,
        child: ListView.builder(
          key: const ValueKey('bot_stories'),
          scrollDirection: Axis.horizontal,
          itemExtent: 74,
          itemCount: state.bots.length + (call ? 2 : 1),
          itemBuilder: (context, index) {
            final BotProfile? bot = index < state.bots.length
                ? state.bots[index]
                : null;
            final share = index > state.bots.length;
            final label = bot?.name ?? (share ? l.botCall : l.botAll);
            return Tooltip(
              message: label,
              child: InkWell(
                key: ValueKey(
                  'bot_story_${bot?.id ?? (share ? "call" : "all")}',
                ),
                borderRadius: BorderRadius.circular(16),
                onTap: () => share
                    ? selectSessionsForCall(context)
                    : openBots(context, id: bot?.id),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (bot != null)
                      BotAvatar(bot: bot, size: 50)
                    else
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHigh,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          share ? Icons.call_outlined : Icons.grid_view_rounded,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(height: 5),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              fontWeight: bot?.unread != null
                                  ? FontWeight.w700
                                  : null,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class BotOriginBadge extends StatelessWidget {
  const BotOriginBadge({super.key, required this.origin});
  final BotOrigin origin;
  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit?>()?.state;
    if (state == null || !state.visible) return const SizedBox.shrink();
    final bot = state.bot(origin.botId);
    final l = AppLocalizations.of(context);
    const gap = EdgeInsetsDirectional.only(end: 4);
    // Recent rows can be cached while another device deletes this bot.
    if (origin.deleted || (state.loaded && bot == null)) {
      return Padding(
        padding: gap,
        child: Tooltip(
          message: l.botRemoved,
          child: Icon(
            Icons.smart_toy_outlined,
            color: Theme.of(context).disabledColor,
            size: BotAvatar.inlineSize,
          ),
        ),
      );
    }
    return Tooltip(
      message: '${bot?.name ?? origin.name ?? "Bot"} · ${l.botOrigin}',
      child: InkWell(
        key: ValueKey('bot_origin_${origin.operationId}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () =>
            openBots(context, id: origin.botId, operation: origin.operationId),
        child: Padding(
          padding: gap,
          child: BotAvatar.inline(bot: bot),
        ),
      ),
    );
  }
}

class BotsScreen extends StatelessWidget {
  const BotsScreen({super.key, this.onBack, this.onSettings});
  final VoidCallback? onBack, onSettings;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final state = cubit.state;
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bots'),
        centerTitle: false,
        automaticallyImplyLeading: false,
        leading: onBack == null ? null : BackButton(onPressed: onBack),
        actions: [
          if (state.canCall && state.visible)
            IconButton(
              key: const ValueKey('bot_select_sessions'),
              icon: const Icon(Icons.add_call),
              tooltip: l.botCallTargets,
              onPressed: () => selectSessionsForCall(context),
            ),
          if (state.visible)
            IconButton(
              key: const ValueKey('bot_create'),
              tooltip: l.botCreate,
              onPressed: () => editBot(context),
              icon: const Icon(Icons.add_rounded),
            ),
          if (onSettings != null)
            IconButton(
              onPressed: onSettings,
              tooltip: l.settings,
              icon: const Icon(Icons.settings_outlined),
            ),
        ],
      ),
      body: !state.visible || !state.loaded
          ? BotScreenUnavailable(
              code: !state.visible ? 'disconnected' : state.error,
            )
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: RefreshIndicator(
                  onRefresh: cubit.refresh,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 40),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      if (state.error != null)
                        BotErrorBanner(state.error!, retry: cubit.refresh),
                      if (state.bots.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 56,
                          ),
                          child: Column(
                            children: [
                              const BotAvatar(size: 82),
                              const SizedBox(height: 16),
                              Text(
                                l.botIntro,
                                style: Theme.of(context).textTheme.bodyLarge,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 24),
                              FilledButton.icon(
                                key: const ValueKey('bot_create_empty'),
                                icon: const Icon(Icons.add),
                                label: Text(l.botCreate),
                                onPressed: () => editBot(context),
                              ),
                            ],
                          ),
                        ),
                      for (final bot in state.bots)
                        _BotCard(key: ValueKey(bot.id), bot: bot),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class _BotCard extends StatelessWidget {
  const _BotCard({required this.bot, super.key});
  final BotProfile bot;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final state = context.read<BotCubit>().state;
    final projects = state.assigned(bot).map((p) => p.name).join(' · ');
    final preview = bot.error != null ? botError(l, bot.error!) : bot.preview;
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('bot_card_${bot.id}'),
        onTap: () => openBots(context, id: bot.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  BotAvatar(bot: bot, size: 52),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          bot.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${bot.providerName} · ${botStatus(l, bot)}',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: bot.needsAttention
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: l.botEdit,
                    onPressed: () => editBot(context, existing: bot),
                    icon: const Icon(Icons.edit_outlined, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                projects.isEmpty ? l.botNoProjects : projects,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (preview != null && preview.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 4),
                  child: Text(
                    preview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.account_tree_outlined, size: 16),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '${l.botWorkers} ${bot.workers}',
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                  if (state.canCall && bot.isCodex)
                    BotCallButton(bot: bot)
                  else
                    const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(Icons.chevron_right_rounded, size: 18),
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
