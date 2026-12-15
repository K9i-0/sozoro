import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import 'bot_avatar.dart';
import 'bot_calls.dart';
import 'bot_editor.dart';
import 'bot_identity.dart';
import 'bot_icon.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

class BotStories extends StatelessWidget {
  const BotStories({super.key, required this.embedded});
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit?>();
    if (cubit == null || !cubit.state.showStories(embedded)) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context);
    final state = cubit.state;
    if (state.error != null && (!state.loaded || state.restoring)) {
      return BotErrorBanner(state.error!, retry: cubit.refresh);
    }
    final loading = !state.loaded;

    final first = state.bots.isEmpty;
    final scaler = MediaQuery.textScalerOf(context);
    final labelSize = scaler.scale(12);
    final statusSize = scaler.scale(10);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 64 + labelSize * 1.4 + statusSize * 1.35,
        child: ListView.builder(
          key: ValueKey(loading ? 'bot_stories_loading' : 'bot_stories'),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.zero,
          itemExtent: 74 * (labelSize / 12).clamp(1, 2.5),
          itemCount: loading
              ? 6
              : first
              ? 1
              : state.bots.length + (state.canCall ? 2 : 1),
          itemBuilder: (context, index) {
            if (loading) {
              return const ExcludeSemantics(
                child: Column(
                  children: [
                    SizedBox(height: 4),
                    _Placeholder(width: 50, height: 50),
                    SizedBox(height: 8),
                    _Placeholder(width: 42, height: 10),
                    SizedBox(height: 6),
                    _Placeholder(width: 28, height: 7),
                  ],
                ),
              );
            }
            if (first) {
              return _Story(
                key: const ValueKey('bot_first'),
                label: l.botCreate,
                onTap: state.ready ? () => editBot(context) : null,
                child: const BotActionAvatar(badge: Icons.add_rounded),
              );
            }
            if (index < state.bots.length) {
              final bot = state.bots[index];
              return _Story(
                key: ValueKey('bot_story_${bot.id}'),
                label: bot.name,
                status: bot.statusDescription(l),
                statusLabel: bot.activityLabel(l),
                statusColor: bot.activityColor(context),
                statusEmphasized: bot.active,
                statusKey: ValueKey('bot_story_status_${bot.id}'),
                unread: bot.hasReport,
                onTap: () => openBots(context, id: bot.id),
                child: BotAvatar(bot: bot, size: 50),
              );
            }
            final share = index > state.bots.length;
            return _Story(
              key: ValueKey(share ? 'bot_story_call' : 'bot_story_all'),
              label: share ? l.botCall : l.botAll,
              onTap: share && !state.ready
                  ? null
                  : () => share
                        ? selectSessionsForCall(context)
                        : openBots(context),
              child: BotActionAvatar(
                icon: share ? Icons.call_outlined : Icons.grid_view_rounded,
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
    this.statusLabel,
    this.statusColor,
    this.statusEmphasized = false,
    this.statusKey,
    this.unread = false,
  });

  final String label;
  final String? status;
  final String? statusLabel;
  final Color? statusColor;
  final bool statusEmphasized;
  final Key? statusKey;
  final Widget child;
  final VoidCallback? onTap;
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
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.start,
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
                if (statusLabel != null) ...[
                  const SizedBox(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Text(
                      statusLabel!,
                      key: statusKey,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10,
                        height: 1.25,
                        letterSpacing: 0,
                        color: statusColor ?? botSecondaryText(context),
                        fontWeight: statusEmphasized
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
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
          child: BotIcon(
            BotGlyph.bot,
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
  const BotsScreen({super.key, this.onBack});
  final VoidCallback? onBack;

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
              onPressed: state.ready
                  ? () => selectSessionsForCall(context)
                  : null,
            ),
          if (state.visible) const _BotCreateButton(),
          const _BotOrderMenu(),
        ],
      ),
      body: const _BotList(),
    );
  }
}

class BotTabContent extends StatelessWidget {
  const BotTabContent({super.key, required this.usageSummary});
  final Widget usageSummary;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              if (context.select<BotCubit, bool>((c) => c.state.visible))
                const _BotCreateButton()
              else
                const SizedBox.square(dimension: 48),
              const SizedBox(width: 10),
              Expanded(child: SizedBox(height: 44, child: usageSummary)),
              const _BotOrderMenu(),
            ],
          ),
        ),
        const Expanded(child: _BotList(reserveDuringHandshake: true)),
      ],
    );
  }
}

class _BotOrderMenu extends StatelessWidget {
  const _BotOrderMenu();

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final id = cubit.bridgeId;
    final state = cubit.state;
    if (id == null || !cubit.canReorder || state.bots.length < 2) {
      return const SizedBox.shrink();
    }
    return PopupMenuButton<bool>(
      key: const ValueKey('bot_order_menu'),
      icon: Icon(Icons.adaptive.more),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: true,
          child: Text(AppLocalizations.of(context).botReorder),
        ),
      ],
      onSelected: (_) => showBotOrderEditor(context, id),
    );
  }
}

Future<void> showBotOrderEditor(BuildContext context, String bridgeId) =>
    showBotEditor<void>(
      context,
      BlocProvider.value(
        value: context.read<BotCubit>(),
        child: _BotOrderEditor(bridgeId: bridgeId),
      ),
    );

class _BotOrderEditor extends StatelessWidget {
  const _BotOrderEditor({required this.bridgeId});
  final String bridgeId;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final bots = cubit.state.bots;
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.botReorder),
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            key: const ValueKey('bot_order_done'),
            onPressed: () => Navigator.pop(context),
            child: Text(l.done),
          ),
        ],
      ),
      body: !cubit.canReorder || cubit.bridgeId != bridgeId
          ? const BotScreenUnavailable(code: 'disconnected')
          : SafeArea(
              key: PageStorageKey('bot_order_$bridgeId'),
              child: ReorderableListView.builder(
                // A remote move can put a different bot at the drag index.
                key: ValueKey(bots.map((b) => b.id).join(',')),
                buildDefaultDragHandles: false,
                itemCount: bots.length,
                onReorderItem: (from, to) => botAction(
                  context,
                  () => cubit.reorderBots(bridgeId, bots, from, to),
                ),
                itemBuilder: (context, index) {
                  final bot = bots[index];
                  return ListTile(
                    key: ValueKey(bot.id),
                    leading: BotAvatar(bot: bot, size: 36),
                    title: Text(
                      bot.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: ReorderableDragStartListener(
                      key: ValueKey('bot_drag_${bot.id}'),
                      index: index,
                      child: const SizedBox.square(
                        dimension: 48,
                        child: Icon(Icons.drag_handle),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

class _BotCreateButton extends StatelessWidget {
  const _BotCreateButton();

  @override
  Widget build(BuildContext context) {
    final ready = context.select<BotCubit, bool>((c) => c.state.ready);
    return IconButton(
      key: const ValueKey('bot_create'),
      tooltip: AppLocalizations.of(context).botCreate,
      onPressed: ready ? () => editBot(context) : null,
      icon: const Icon(Icons.add_rounded),
    );
  }
}

class _BotList extends StatelessWidget {
  const _BotList({this.reserveDuringHandshake = false});
  final bool reserveDuringHandshake;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    final state = cubit.state;
    final l = AppLocalizations.of(context);
    return (!state.restoring &&
                reserveDuringHandshake &&
                state.checkingSupport &&
                !state.supported) ||
            (state.visible && !state.loaded && state.error == null)
        ? const _BotListSkeleton()
        : !state.visible || !state.loaded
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
                    if (state.restoring && state.error == null)
                      const BotReconnectNotice(),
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
                            const BotActionAvatar(size: 78),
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
                              onPressed: state.ready
                                  ? () => editBot(context)
                                  : null,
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
          );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.width, required this.height});
  final double width, height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .09),
      borderRadius: BorderRadius.circular(height / 2),
    ),
  );
}

class _BotListSkeleton extends StatelessWidget {
  const _BotListSkeleton();

  @override
  Widget build(BuildContext context) => Semantics(
    label: AppLocalizations.of(context).loading,
    excludeSemantics: true,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView.builder(
          key: const ValueKey('bot_cards_loading'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          itemCount: 5,
          itemBuilder: (_, index) => const Card(
            margin: EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _Placeholder(width: 48, height: 48),
                      SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Placeholder(width: 110, height: 15),
                            SizedBox(height: 7),
                            _Placeholder(width: 72, height: 11),
                          ],
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 12),
                  FractionallySizedBox(
                    widthFactor: .85,
                    child: _Placeholder(width: double.infinity, height: 12),
                  ),
                  SizedBox(height: 14),
                  _Placeholder(width: 92, height: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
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
    final preview = bot.preview;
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
                          onPressed: state.ready
                              ? () => editBot(context, existing: bot)
                              : null,
                          icon: const Icon(Icons.edit_outlined),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (bot.hasIssue)
                _BotIssueRow(bot: bot, ready: state.ready)
              else ...[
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
              ],
              _BotCardFooter(bot: bot, projects: projects),
            ],
          ),
        ),
      ),
    );
  }
}

class _BotIssueRow extends StatelessWidget {
  const _BotIssueRow({required this.bot, required this.ready});
  final BotProfile bot;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    final operation = bot.workerIssueId;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (bot.error?.isNotEmpty ?? false)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    botProblem(l, bot, compact: true),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              if (operation != null)
                Tooltip(
                  message: l.botViewRequest,
                  child: TextButton(
                    key: ValueKey('worker_issue_${bot.id}'),
                    onPressed: () =>
                        openBots(context, id: bot.id, operation: operation),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    child: Row(
                      children: [
                        Expanded(child: Text(bot.workerProblem(l))),
                        Icon(Icons.chevron_right, size: 16, color: secondary),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (operation != null)
          ResolveWorkerIssue(
            key: ValueKey('bot_dismiss_issue_${bot.id}'),
            bot: bot,
            compact: true,
          )
        else if (bot.issueToken case final token?)
          IconButton(
            key: ValueKey('bot_dismiss_issue_${bot.id}'),
            tooltip: l.botMarkReviewed,
            icon: Icon(Icons.close_rounded, size: 18, color: secondary),
            onPressed: !ready
                ? null
                : () => botAction(context, () async {
                    await context.read<BotCubit>().send(
                      'dismissIssue',
                      id: bot.id,
                      args: {'token': token},
                    );
                  }),
          ),
      ],
    );
  }
}

class _BotCardFooter extends StatelessWidget {
  const _BotCardFooter({required this.bot, required this.projects});

  final BotProfile bot;
  final String projects;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    final badges = <Widget>[
      if (bot.workers > 0)
        _BotMetaBadge(
          key: ValueKey('bot_card_workers_${bot.id}'),
          icon: Icons.account_tree_outlined,
          count: bot.workers,
          tooltip: '${l.botWorkers} ${bot.workers}',
          color: secondary,
        ),
      if (bot.pending > 0)
        _BotMetaBadge(
          key: ValueKey('bot_card_pending_${bot.id}'),
          icon: Icons.pending_actions_rounded,
          count: bot.pending,
          tooltip: '${l.botPending} ${bot.pending}',
          color: bot.waiting ? theme.colorScheme.primary : secondary,
          emphasized: bot.waiting,
        ),
      if (bot.watchCount > 0)
        _BotMetaBadge(
          key: ValueKey('bot_card_watches_${bot.id}'),
          icon: Icons.event_repeat_rounded,
          count: bot.watchCount,
          tooltip: '${l.botWatches} ${bot.watchCount}',
          color: secondary,
        ),
    ];

    final projectRow = Row(
      children: [
        Icon(Icons.folder_outlined, size: 15, color: secondary),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            projects.isEmpty ? l.botNoProjects : projects,
            maxLines: projects.isEmpty ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: secondary),
          ),
        ),
      ],
    );

    if (badges.isEmpty) return projectRow;

    return LayoutBuilder(
      builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final estimatedBadgesWidth =
            badges.length * (18 + scaler.scale(24)) + (badges.length - 1) * 10;
        final stack = constraints.maxWidth - estimatedBadgesWidth < 96;
        if (stack) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              projectRow,
              const SizedBox(height: 6),
              Wrap(spacing: 10, runSpacing: 4, children: badges),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: projectRow),
            const SizedBox(width: 10),
            for (var i = 0; i < badges.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              badges[i],
            ],
          ],
        );
      },
    );
  }
}

class _BotMetaBadge extends StatelessWidget {
  const _BotMetaBadge({
    super.key,
    required this.icon,
    required this.count,
    required this.tooltip,
    required this.color,
    this.emphasized = false,
  });

  final IconData icon;
  final int count;
  final String tooltip;
  final Color color;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: color,
      fontWeight: emphasized ? FontWeight.w600 : null,
    );
    return Semantics(
      label: tooltip,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text('$count', style: style),
          ],
        ),
      ),
    );
  }
}
