import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import 'bot_avatar.dart';
import 'bot_calls.dart';
import 'bot_editor.dart';
import 'bot_identity.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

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
    if (state.error != null && !state.loaded) {
      return BotErrorBanner(state.error!, retry: cubit.refresh);
    }
    if (!state.loaded && state.bots.isEmpty) return const SizedBox.shrink();

    final first = state.bots.isEmpty;
    final scaler = MediaQuery.textScalerOf(context);
    final labelSize = scaler.scale(12);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 62 + labelSize * 1.4,
        child: ListView.builder(
          key: const ValueKey('bot_stories'),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.zero,
          itemExtent: 74 * (labelSize / 12).clamp(1, 2.5),
          itemCount: first ? 1 : state.bots.length + (state.canCall ? 2 : 1),
          itemBuilder: (context, index) {
            if (first) {
              return _Story(
                key: const ValueKey('bot_first'),
                label: l.botCreate,
                onTap: () => editBot(context),
                child: const _StoryAction(
                  Icons.smart_toy_outlined,
                  create: true,
                ),
              );
            }
            if (index < state.bots.length) {
              final bot = state.bots[index];
              return _Story(
                key: ValueKey('bot_story_${bot.id}'),
                label: bot.name,
                status: [
                  botStatus(l, bot),
                  if (bot.calling) l.botConnected,
                ].join(' · '),
                unread: bot.unread != null,
                onTap: () => openBots(context, id: bot.id),
                child: BotAvatar(bot: bot, size: 50),
              );
            }
            final share = index > state.bots.length;
            return _Story(
              key: ValueKey(share ? 'bot_story_call' : 'bot_story_all'),
              label: share ? l.botCall : l.botAll,
              onTap: () =>
                  share ? selectSessionsForCall(context) : openBots(context),
              child: _StoryAction(
                share ? Icons.call_outlined : Icons.grid_view_rounded,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Story extends StatelessWidget {
  const _Story({
    required super.key,
    required this.label,
    required this.child,
    required this.onTap,
    this.status,
    this.unread = false,
  });

  final String label;
  final String? status;
  final Widget child;
  final VoidCallback onTap;
  final bool unread;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = [label, ?status].join(' · ');
    return Semantics(
      button: true,
      label: title,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: title,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              child,
              const SizedBox(height: 5),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    height: 1.35,
                    letterSpacing: 0,
                    color: status == null
                        ? botSecondaryText(context)
                        : theme.colorScheme.onSurface,
                    fontWeight: unread ? FontWeight.w700 : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StoryAction extends StatelessWidget {
  const _StoryAction(this.icon, {this.create = false});

  final IconData icon;
  final bool create;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 50,
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(1),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colors.surfaceContainerHigh,
                  shape: CircleBorder(
                    side: BorderSide(color: colors.outlineVariant, width: .6),
                  ),
                ),
                child: Icon(
                  icon,
                  size: create ? 25 : 21,
                  color: botSecondaryText(context),
                ),
              ),
            ),
          ),
          if (create)
            PositionedDirectional(
              bottom: 0,
              end: 0,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colors.primary,
                  shape: CircleBorder(
                    side: BorderSide(width: 2, color: colors.surface),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    Icons.add_rounded,
                    size: 15,
                    color: colors.onPrimary,
                  ),
                ),
              ),
            ),
        ],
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
                    padding: EdgeInsets.fromLTRB(
                      14,
                      10,
                      14,
                      MediaQuery.paddingOf(context).bottom + 16,
                    ),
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
    final secondary = botSecondaryText(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        key: ValueKey('bot_card_${bot.id}'),
        onTap: () => openBots(context, id: bot.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: BotIdentity(bot: bot)),
                  IconButtonTheme(
                    data: IconButtonThemeData(
                      style: IconButton.styleFrom(
                        foregroundColor: secondary,
                        iconSize: 19,
                        minimumSize: const Size.square(44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                    child: Row(
                      children: [
                        if (state.canCall && bot.isCodex)
                          BotCallButton(bot: bot),
                        IconButton(
                          key: ValueKey('bot_edit_${bot.id}'),
                          tooltip: l.botEdit,
                          onPressed: () => editBot(context, existing: bot),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (preview != null && preview.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 9),
                  child: Text(
                    preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.folder_outlined, size: 15, color: secondary),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      projects.isEmpty ? l.botNoProjects : projects,
                      maxLines: projects.isEmpty ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: secondary,
                      ),
                    ),
                  ),
                  if (bot.workers > 0) ...[
                    const SizedBox(width: 10),
                    Tooltip(
                      message: '${l.botWorkers} ${bot.workers}',
                      child: Row(
                        children: [
                          Icon(
                            Icons.account_tree_outlined,
                            size: 14,
                            color: secondary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '${bot.workers}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
