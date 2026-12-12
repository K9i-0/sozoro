import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification_service.dart';
import '../../widgets/markdown/ccpocket_markdown.dart';
import 'bot_avatar.dart';
import 'bot_calls.dart';
import 'bot_client.dart';
import 'bot_editor.dart';
import 'bot_models.dart';
import 'bot_requests.dart';
import 'bot_ui.dart';
import 'bot_watches.dart';
import 'state/bot_cubit.dart';

class BotChatScreen extends StatefulWidget {
  const BotChatScreen({
    super.key,
    required this.id,
    required this.onBack,
    this.focusOperation,
  });
  final String id;
  final String? focusOperation;
  final VoidCallback onBack;
  @override
  State<BotChatScreen> createState() => _BotChatScreenState();
}

class _BotChatScreenState extends State<BotChatScreen>
    with WidgetsBindingObserver {
  late final BotCubit _cubit;
  late String? _requestedFocus = widget.focusOperation;

  // An older worker link may outlive the retained thread. Resolve both the
  // timeline position and its read receipt against the same loaded items.
  String? get _focus {
    final id = _requestedFocus;
    final thread = _cubit.state.threads[widget.id];
    if (id == null || thread == null) return null;
    return thread.operation(id) != null || thread.posts.any((p) => p.id == id)
        ? id
        : null;
  }

  String? _marked;
  final _draft = _ChatDraft();
  final _scroll = ScrollController();
  bool _atEnd = true;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cubit = context.read<BotCubit>();
    _cubit.watch(widget.id);
    _scroll.addListener(() {
      final atEnd = _scroll.offset <= 32;
      if (mounted && _atEnd != atEnd) setState(() => _atEnd = atEnd);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) {
      setState(() => _foreground = state == AppLifecycleState.resumed);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cubit.unwatch(widget.id);
    _draft.text.dispose();
    _scroll.dispose();
    NotificationService.instance.clearActiveSession(owner: this);
    super.dispose();
  }

  Future<void> _jumpAfter(Future<String?> result, {bool latest = false}) async {
    final id = await result;
    if (id == null || !mounted) return;
    await _cubit.load(widget.id);
    if (mounted) _jump(latest ? null : id);
  }

  void _jump(String? id) {
    if (id == null && _scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _requestedFocus = id;
      _atEnd = true;
    });
  }

  Future<void> _menu(String value) async {
    if (!mounted) return;
    final thread = _cubit.state.threads[widget.id];
    if (thread == null) return;
    final l = AppLocalizations.of(context);
    final bot = thread.bot;
    if (value == 'edit') return editBot(context, existing: bot);
    if (value == 'watch') return _jumpAfter(manageWatches(context, thread));
    final delete = value == 'delete';
    final confirmed = await confirmBot(
      context,
      title: delete ? l.botDelete : l.botReset,
      body: [
        bot.name,
        '${l.botPending} ${bot.pending} · ${l.botWatches} ${bot.watchCount}',
        '',
        delete ? l.botDeleteHint : l.botResetHint,
      ].join('\n'),
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    await botAction(context, () async {
      await _cubit.send(value, id: widget.id, args: {'version': bot.version});
      if (!mounted) return;
      if (delete) {
        widget.onBack();
      } else {
        _jump(null);
      }
    });
  }

  void _markWhenVisible(BotProfile bot) {
    final visible =
        _foreground &&
        _atEnd &&
        _focus == null &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        TickerMode.valuesOf(context).enabled;
    if (!visible) {
      NotificationService.instance.clearActiveSession(owner: this);
      return;
    }
    NotificationService.instance.setActiveSession(
      sessionId: 'bot-${bot.id}',
      provider: bot.provider,
      owner: this,
    );
    final unread = bot.unread;
    if (unread == null || _marked == unread) return;
    _marked = unread;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          !_foreground ||
          !_atEnd ||
          _focus != null ||
          !(ModalRoute.isCurrentOf(context) ?? true)) {
        _marked = null;
        return;
      }
      try {
        await _cubit.send('read', id: widget.id, args: {'messageId': unread});
      } catch (_) {
        _marked = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit>().state;
    final l = AppLocalizations.of(context);
    final thread = state.threads[widget.id];
    final bot = thread?.bot ?? state.bot(widget.id);
    if (bot != null && thread != null) {
      _markWhenVisible(bot);
    } else {
      _marked = null;
      NotificationService.instance.clearActiveSession(owner: this);
    }
    final missing = state.loaded && state.bot(widget.id) == null;
    return Scaffold(
      key: ValueKey('bot_chat_${widget.id}'),
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: BackButton(onPressed: widget.onBack),
        centerTitle: false,
        titleSpacing: 0,
        title: bot == null
            ? const Text('Bots')
            : Row(
                children: [
                  BotAvatar(bot: bot, size: 35),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          bot.name,
                          style: Theme.of(context).textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${bot.providerName} · ${botStatus(l, bot)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
        actions: [
          if (bot != null) BotCallButton(bot: bot),
          if (thread != null)
            _ChatMenu(
              key: const ValueKey('bot_chat_menu'),
              icon: Icons.adaptive.more,
              tooltip: MaterialLocalizations.of(context).showMenuTooltip,
              items: [
                MenuItemButton(
                  onPressed: () => _menu('edit'),
                  child: Text(l.botEdit),
                ),
                if (state.canWatch)
                  MenuItemButton(
                    onPressed: () => _menu('watch'),
                    child: Text('${l.botWatches} (${thread.watches.length})'),
                  ),
                MenuItemButton(
                  onPressed: thread.bot.busy || thread.bot.calling
                      ? null
                      : () => _menu('reset'),
                  child: Text(l.botReset),
                ),
                MenuItemButton(
                  onPressed: () => _menu('delete'),
                  child: Text(l.botDelete),
                ),
              ],
            ),
        ],
      ),
      body: !state.visible || thread == null || missing
          ? BotScreenUnavailable(
              code: missing
                  ? 'bot_not_found'
                  : !state.visible
                  ? 'disconnected'
                  : state.error,
            )
          : SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Column(
                    children: [
                      _Assignments(thread: thread, jump: _jump),
                      if (state.error != null)
                        BotErrorBanner(state.error!, retry: _cubit.refresh),
                      Expanded(
                        child: _Timeline(
                          thread: thread,
                          focus: _focus,
                          jump: _jump,
                          scroll: _scroll,
                        ),
                      ),
                      if (_focus != null || !_atEnd)
                        TextButton.icon(
                          key: const ValueKey('bot_latest'),
                          icon: const Icon(
                            Icons.arrow_downward_rounded,
                            size: 16,
                          ),
                          onPressed: () => _jump(null),
                          label: Text(
                            thread.bot.unread == null
                                ? l.botLatest
                                : l.botUnread,
                          ),
                        ),
                      _Composer(
                        thread: thread,
                        draft: _draft,
                        onSent: () => _jump(null),
                        onRequest: () => _jumpAfter(
                          composeRequest(context, thread),
                          latest: true,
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

// Keep the menu in the chat's overlay. A separate popup route can outlive
// the chat or try to measure it during an iOS page transition.
class _ChatMenu extends StatelessWidget {
  const _ChatMenu({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.items,
  });

  final IconData icon;
  final String tooltip;
  final List<MenuItemButton> items;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: items,
      builder: (context, controller, _) => PopScope(
        canPop: !controller.isOpen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && controller.isOpen) controller.close();
        },
        child: IconButton(
          tooltip: tooltip,
          icon: Semantics(expanded: controller.isOpen, child: Icon(icon)),
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
        ),
      ),
    );
  }
}

class _Assignments extends StatelessWidget {
  const _Assignments({required this.thread, required this.jump});
  final BotThread thread;
  final ValueChanged<String> jump;
  @override
  Widget build(BuildContext context) {
    final state = context.read<BotCubit>().state;
    final l = AppLocalizations.of(context);
    final projects = state.assigned(thread.bot).map((p) => p.name).join(', ');
    final pending = thread.operations
        .where((op) => op.pending)
        .toList()
        .reversed;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Row(
          children: [
            for (final op in pending)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ActionChip(
                  key: ValueKey('bot_pending_${op.id}'),
                  visualDensity: VisualDensity.compact,
                  avatar: Icon(
                    op.approval || op.proposed
                        ? Icons.pending_actions
                        : Icons.schedule,
                    size: 16,
                  ),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 208),
                    child: Text(
                      [
                        operationStatus(l, op),
                        op.target?.name ??
                            op.project ??
                            operationName(l, op.kind),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  onPressed: () => jump(op.id),
                ),
              ),
            TextButton.icon(
              icon: const Icon(Icons.folder_outlined, size: 16),
              onPressed: () => editBot(context, existing: thread.bot),
              label: Text(projects.isEmpty ? l.botNoProjects : projects),
            ),
          ],
        ),
      ),
    );
  }
}

class _Timeline extends StatelessWidget {
  const _Timeline({
    required this.thread,
    required this.focus,
    required this.jump,
    required this.scroll,
  });
  final ScrollController scroll;
  final BotThread thread;
  final String? focus;
  final ValueChanged<String?> jump;

  @override
  Widget build(BuildContext context) {
    final items = <({String id, int at, Object value})>[
      for (final op in thread.operations)
        (id: op.id, at: op.createdAt, value: op),
      for (final post in thread.posts) (id: post.id, at: post.at, value: post),
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Text(
            thread.bot.role.isNotEmpty
                ? thread.bot.role
                : thread.bot.autoMemory
                ? AppLocalizations.of(context).botFirstTask
                : AppLocalizations.of(context).botIntro,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
      );
    }
    final index = items.indexWhere((item) => item.id == focus);
    Widget entry(int i) {
      final item = items[i];
      return Padding(
        key: ValueKey('bot_item_${item.id}'),
        padding: const EdgeInsets.fromLTRB(14, 7, 14, 7),
        child: item.value is BotOperation
            ? BotRequestCard(
                thread: thread,
                operation: item.value as BotOperation,
                jump: jump,
              )
            : _Post(thread: thread, post: item.value as BotPost, jump: jump),
      );
    }

    if (index == -1) {
      return ListView.builder(
        key: ValueKey(('bot_timeline', thread.bot.id)),
        reverse: true,
        controller: scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: items.length,
        itemBuilder: (_, i) => entry(items.length - 1 - i),
      );
    }
    // Center slivers let an arbitrary older request open at the top, with
    // scroll in both directions, without laying out every previous bubble.
    final center = ValueKey(('bot_focus', focus));
    return CustomScrollView(
      key: ValueKey(('timeline', focus)),
      center: center,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverList.builder(
          itemCount: index,
          itemBuilder: (_, i) => entry(index - 1 - i),
        ),
        SliverList.builder(
          key: center,
          itemCount: items.length - index,
          itemBuilder: (_, i) => entry(index + i),
        ),
      ],
    );
  }
}

class _Post extends StatelessWidget {
  const _Post({required this.thread, required this.post, required this.jump});
  final BotThread thread;
  final BotPost post;
  final ValueChanged<String> jump;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final user = post.role == 'user';
    final op = thread.operation(post.operationId);
    Widget sourceLink(BotSource source) => TextButton.icon(
      key: ValueKey('bot_source_${post.id}_${source.id}'),
      onPressed: () => openBotSource(context, source, thread),
      icon: const Icon(Icons.link, size: 16),
      label: Text(
        '${source.uniqueLabel} · ${botTime(source.checkedAt)}',
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
    );
    final watch = thread.watches.where((w) => w.id == post.watchId).firstOrNull;
    if (post.role == 'voice') {
      return ExpansionTile(
        dense: true,
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.graphic_eq, size: 18),
        title: Text(
          [
            l.botVoice,
            if (post.speaker == 'assistant') thread.bot.name,
            botTime(post.at, date: false),
          ].join(' · '),
          style: theme.textTheme.labelMedium,
        ),
        children: [SelectableText(post.text)],
      );
    }
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: user ? 560 : 740),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
        decoration: BoxDecoration(
          color: user ? colors.primaryContainer : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!user)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  [
                    thread.bot.name,
                    if (post.role == 'watch')
                      (watch?.spec['name'] as String? ?? l.botWatches),
                    if (op != null) op.target?.name ?? l.botReply,
                    botTime(post.at, date: false),
                  ].join(' · '),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            if (post.role == 'failure')
              BotErrorBanner(post.text)
            else if (user)
              SelectableText(
                post.text,
                style: TextStyle(color: colors.onPrimaryContainer),
              )
            else
              CcpocketMarkdown(data: post.text),
            if (post.remembered.isNotEmpty)
              TextButton.icon(
                key: ValueKey('bot_remembered_${post.id}'),
                onPressed: () =>
                    editBot(context, existing: thread.bot, showMemory: true),
                icon: const Icon(Icons.auto_stories_outlined, size: 16),
                label: Text(l.botRemembered),
              ),
            if (post.sources.length > 3)
              Material(
                type: MaterialType.transparency,
                child: ExpansionTile(
                  dense: true,
                  tilePadding: EdgeInsets.zero,
                  title: Text(
                    '${l.botSource} (${post.sources.length})',
                    style: theme.textTheme.labelLarge,
                  ),
                  children: post.sources.map(sourceLink).toList(),
                ),
              )
            else
              ...post.sources.map(sourceLink),
            if (op != null)
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => jump(op.id),
                    child: Text(l.botViewRequest),
                  ),
                  if (op.reply != null)
                    TextButton(
                      key: ValueKey('bot_report_original_${op.id}'),
                      onPressed: () => viewOriginal(context, op),
                      child: Text(l.botViewOriginal),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _ChatDraft {
  final text = TextEditingController();
  String? messageId;
  String? shared;
}

class _Composer extends StatefulWidget {
  const _Composer({
    required this.thread,
    required this.draft,
    required this.onRequest,
    required this.onSent,
  });
  final _ChatDraft draft;
  final BotThread thread;
  final VoidCallback onRequest, onSent;
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  TextEditingController get _text => widget.draft.text;
  String? get _shared => widget.draft.shared;
  set _shared(String? value) => widget.draft.shared = value;
  String? get _messageId => widget.draft.messageId;
  set _messageId(String? value) => widget.draft.messageId = value;
  String? _error;
  bool _sending = false;
  Future<void> _send() async {
    final content = _text.text.trim();
    if (_sending || content.isEmpty) return;
    final shared = _shared;
    final bot = widget.thread.bot;
    if (shared != null && widget.thread.target(shared)?.isClaude != true) {
      setState(() => _error = 'scope_changed');
      return;
    }
    final cubit = context.read<BotCubit>();
    final id = _messageId ??= botId();
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await cubit.send(
        'chat',
        id: bot.id,
        args: {
          'messageId': id,
          'text': content,
          if (shared != null) 'shareClaude': [shared],
        },
      );
      if (!mounted) return;
      setState(() {
        _text.clear();
        _messageId = null;
        _shared = null;
      });
      widget.onSent();
    } catch (e) {
      if (mounted) setState(() => _error = botErrorCode(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _shareClaude(String id) async {
    if (!mounted) return;
    final source = widget.thread.target(id);
    if (source == null || !source.isClaude) return;
    final l = AppLocalizations.of(context);
    final ok = await confirmBot(
      context,
      title: l.botClaudeShare,
      body:
          '${l.botClaudeHint}\n${widget.thread.bot.name}\n\n${source.uniqueLabel}',
      action: l.botShare,
    );
    if (mounted && ok) {
      setState(() {
        _shared = id;
        _messageId = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final bot = widget.thread.bot;
    final cubit = context.read<BotCubit>();
    final claude = widget.thread.targets.where((t) => t.isClaude).toList();
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_error != null) BotErrorBanner(_error!),
            if (_shared != null)
              InputChip(
                label: Text(
                  '${widget.thread.target(_shared!)?.uniqueLabel ?? _shared} → Codex · ${bot.name}',
                  overflow: TextOverflow.ellipsis,
                ),
                onDeleted: () => setState(() {
                  _shared = null;
                  _messageId = null;
                }),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  key: const ValueKey('bot_delegate'),
                  tooltip: l.botRequest,
                  onPressed: widget.onRequest,
                  icon: const Icon(Icons.add_circle_outline_rounded),
                ),
                if (bot.isCodex && claude.isNotEmpty)
                  _ChatMenu(
                    key: const ValueKey('bot_share_claude'),
                    tooltip: l.botClaudeShare,
                    icon: Icons.link,
                    items: [
                      for (final source in claude)
                        MenuItemButton(
                          onPressed: () => _shareClaude(source.id),
                          child: Text('Claude · ${source.uniqueLabel}'),
                        ),
                    ],
                  ),
                Expanded(
                  child: TextField(
                    key: const ValueKey('bot_chat_input'),
                    controller: _text,
                    minLines: 1,
                    maxLines: 5,
                    readOnly: _sending,
                    maxLength: 12000,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => setState(() => _messageId = null),
                    decoration: InputDecoration(
                      hintText: l.botAsk,
                      counterText: '',
                      filled: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                if (bot.busy && _text.text.trim().isEmpty)
                  IconButton.filledTonal(
                    key: const ValueKey('bot_interrupt'),
                    tooltip: l.stop,
                    icon: const Icon(Icons.stop_rounded),
                    onPressed: () => botAction(context, () async {
                      await cubit.send('interrupt', id: bot.id);
                    }),
                  )
                else
                  IconButton.filled(
                    key: const ValueKey('bot_send'),
                    tooltip: l.send,
                    icon: const Icon(Icons.arrow_upward_rounded),
                    onPressed: _sending || _text.text.trim().isEmpty
                        ? null
                        : _send,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
