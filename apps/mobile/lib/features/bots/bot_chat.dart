import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../hooks/use_scroll_tracking.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification_service.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/bubbles/image_preview.dart';
import '../../widgets/chat_chrome_visibility.dart';
import '../../widgets/frosted_action_button.dart';
import '../../widgets/shared_low_fps_clock.dart';
import '../chat_session/widgets/chat_message_list.dart'
    show dismissChatKeyboardOnScroll;
import '../chat_session/widgets/floating_composer_layout.dart';
import '../chat_session/widgets/scroll_to_bottom_button.dart';
import '../session_list/workspace_shell_screen.dart';
import 'bot_avatar.dart';
import 'bot_calls.dart';
import 'bot_composer.dart';
import 'bot_editor.dart';
import 'bot_identity.dart';
import 'bot_markdown.dart';
import 'bot_models.dart';
import 'bot_requests.dart';
import 'bot_schedules.dart';
import 'bot_tts_widgets.dart';
import 'bot_ui.dart';
import 'bot_watches.dart';
import 'bot_worker_approvals.dart';
import 'state/bot_cubit.dart';
import 'state/bot_state.dart';

class BotChatScreen extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit>();
    return BlocListener<BotCubit, BotState>(
      listenWhen: (before, after) =>
          before.display != BotDisplay.hidden &&
          after.display == BotDisplay.hidden,
      listener: (context, _) {
        AppToast.of(context).show(AppLocalizations.of(context).botHiddenNotice);
        onBack();
      },
      child: cubit.state.display == BotDisplay.hidden
          ? const SizedBox.shrink()
          : _BotChat(
              key: ValueKey((cubit, cubit.bridgeId, id)),
              id: id,
              onBack: onBack,
              focusOperation: focusOperation,
            ),
    );
  }
}

class _BotChat extends StatefulWidget {
  const _BotChat({
    super.key,
    required this.id,
    required this.onBack,
    this.focusOperation,
  });
  final String id;
  final String? focusOperation;
  final VoidCallback onBack;
  @override
  State<_BotChat> createState() => _BotChatScreenState();
}

class _BotChatScreenState extends State<_BotChat> with WidgetsBindingObserver {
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
  late final BotChatDraft _draft;
  final _chromeVisibility = ChatChromeVisibilityController();
  bool _workerPanelExpanded = false;
  bool _chromeEnabled = false;
  bool _hasBanner = false;
  bool _showLatest = false;
  bool _returning = false;
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _atEnd = true;
  bool _foreground = true;
  Set<String>? _seenSpeakablePostIds;

  void _syncChromeConstraints() {
    _chromeVisibility.setConstraints(
      enabled: _chromeEnabled,
      forceVisible: _hasBanner || _workerPanelExpanded || _draft.sending.value,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cubit = context.read<BotCubit>();
    _draft = BotChatDraft.acquire(_cubit, widget.id);
    _draft.sending.addListener(_syncChromeConstraints);
    _cubit.watch(widget.id);
    _scroll.addListener(() {
      final atEnd = _scroll.offset <= 32;
      final show = !_returning && shouldShowScrollToLatestAt(_scroll.offset);
      if (mounted && (_atEnd != atEnd || _showLatest != show)) {
        setState(() {
          _atEnd = atEnd;
          _showLatest = show;
        });
      }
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
    _draft.sending.removeListener(_syncChromeConstraints);
    _chromeVisibility.dispose();
    if (_cubit.ttsPlayer.state.botId == widget.id) {
      unawaited(_cubit.ttsPlayer.stop());
    }
    _cubit.unwatch(widget.id);
    _draft.release();
    _scroll.dispose();
    NotificationService.instance.clearActiveSession(owner: this);
    super.dispose();
  }

  void _instructWorker(BotSource source) {
    _setInstruction(
      BotSessionTarget.fromSource(
        source,
        kind: source.status == 'running' ? 'supplement' : 'send',
      ),
    );
  }

  void _setInstruction(BotInstructionTarget? target) {
    setState(() {
      _draft.instruction = target;
      if (target != null) {
        _draft.schedule = null;
        _draft.shared = null;
        _draft.messageId = null;
      }
    });
    if (target != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _draft.requestFocus();
      });
    }
  }

  void _setSchedule(BotScheduleTarget? target) {
    setState(() {
      _draft.schedule = target;
      if (target != null) {
        _draft.instruction = null;
        _draft.messageId = null;
      }
    });
    if (target != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _draft.requestFocus();
      });
    }
  }

  Future<void> _pickScheduleTarget(BotThread thread) async {
    final result = await selectScheduleTarget(
      context,
      thread,
      current: _draft.schedule,
    );
    if (!mounted || result == null) return;
    _setSchedule(result);
  }

  bool _matchesSchedule(BotOperation op) {
    final current = _draft.schedule;
    if (current == null) return false;
    final opScheduleId = op.action['scheduleId'] as String?;
    return switch (current) {
      BotNewScheduleTarget() => opScheduleId == null,
      BotEditScheduleTarget(:final scheduleId) => opScheduleId == scheduleId,
    };
  }

  void _handleScheduleApproved(BotOperation op) {
    if (mounted && _matchesSchedule(op)) {
      setState(() => _draft.schedule = null);
    }
  }

  void _handleSendScheduleError(String errorPrompt, BotScheduleTarget target) {
    setState(() {
      _draft.instruction = null;
      _draft.schedule = target;
      _draft.messageId = null;
      _draft.text.value = TextEditingValue(
        text: errorPrompt,
        selection: TextSelection.collapsed(offset: errorPrompt.length),
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _draft.requestFocus();
    });
  }

  Future<void> _pickRequestTarget(
    BotThread thread, {
    BotInstructionTarget? initial,
  }) async {
    if (initial == null && _cubit.state.assigned(thread.bot).isEmpty) {
      await editBot(context, existing: thread.bot, selectProjects: true);
      if (!mounted || !_cubit.state.ready) return;
      final updated = _cubit.state.threads[widget.id];
      if (updated == null || _cubit.state.assigned(updated.bot).isEmpty) return;
      thread = updated;
    }
    final result = await selectRequestTarget(context, thread, initial: initial);
    if (!mounted || result == null) return;
    switch (result) {
      case BotTargetSelected(:final target):
        _setInstruction(target);
      case BotTargetStopped(:final targetId):
        if (_draft.instruction case BotSessionTarget(targetId: final current)
            when current == targetId) {
          setState(() => _draft.instruction = null);
        }
        await _cubit.load(widget.id);
        if (mounted) _jump(null);
    }
  }

  Future<void> _jumpAfter(Future<String?> result, {bool latest = false}) async {
    final id = await result;
    if (id == null || !mounted) return;
    await _cubit.load(widget.id);
    if (mounted) _jump(latest ? null : id);
  }

  Future<void> _goToLatest() async {
    _chromeVisibility.show();
    if (_focus != null || !_scroll.hasClients) {
      _jump(null);
      return;
    }
    setState(() {
      _returning = true;
      _showLatest = false;
    });
    await _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    if (!mounted) return;
    setState(() {
      _returning = false;
      _showLatest =
          _scroll.hasClients && shouldShowScrollToLatestAt(_scroll.offset);
    });
  }

  void _jump(String? id) {
    _chromeVisibility.show();
    if (id == null && _scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _requestedFocus = id;
      _showLatest = false;
      _atEnd = true;
    });
  }

  Future<void> _menu(String value) async {
    if (!mounted || !_cubit.state.ready) return;
    final thread = _cubit.state.threads[widget.id];
    if (thread == null) return;
    final l = AppLocalizations.of(context);
    final bot = thread.bot;
    if (value == 'edit') return editBot(context, existing: bot);
    if (value == 'watch') {
      if (_cubit.state.canSchedule) {
        final result = await manageSchedules(context, thread);
        if (!mounted || result == null) return;
        switch (result) {
          case BotScheduleStartChat(:final target):
            _setSchedule(target);
          case BotScheduleJumpOperation(:final operationId):
            await _cubit.load(widget.id);
            if (mounted) _jump(operationId);
        }
        return;
      }
      return _jumpAfter(manageWatches(context, thread));
    }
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

  bool _isSpeakablePost(BotPost post) =>
      post.role != 'user' &&
      post.role != 'voice' &&
      post.role != 'failure' &&
      post.text.trim().isNotEmpty;

  void _syncAutoSpeak(BotState state, BotThread thread) {
    final speakable = thread.posts.where(_isSpeakablePost).toList();
    final seen = _seenSpeakablePostIds;
    if (seen == null) {
      _seenSpeakablePostIds = {for (final p in speakable) p.id};
      return;
    }
    final arrived = <String>[];
    for (final post in speakable) {
      if (seen.add(post.id)) arrived.add(post.id);
    }
    if (arrived.isEmpty) return;
    if (!_foreground ||
        !state.ready ||
        !state.canSpeak ||
        !thread.bot.tts.enabled ||
        state.activeCall != null ||
        !_cubit.autoSpeakEnabled(widget.id)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_foreground) return;
      for (final postId in arrived) {
        _cubit.ttsPlayer.enqueueAutoRead(widget.id, postId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<BotCubit>().state;
    final l = AppLocalizations.of(context);
    final thread = state.threads[widget.id];
    final bot = thread?.bot ?? state.bot(widget.id);
    if (bot != null && thread != null && state.ready) {
      _markWhenVisible(bot);
      _syncAutoSpeak(state, thread);
    } else {
      _marked = null;
      NotificationService.instance.clearActiveSession(owner: this);
    }
    final missing = state.loaded && state.bot(widget.id) == null;
    final toolbarHeight = bot == null
        ? kToolbarHeight
        : BotChatIdentity.height(context);
    final headerHeight = toolbarHeight + MediaQuery.paddingOf(context).top;
    final quickActions = [
      if (bot != null && bot.isCodex && state.canCall)
        MenuItemButton(
          key: ValueKey('bot_call_${bot.id}'),
          leadingIcon: Icon(
            bot.calling ? Icons.call_rounded : Icons.call_outlined,
            size: 20,
          ),
          onPressed: BotCallButton.action(context, bot),
          child: Text(bot.calling ? l.botConnected : l.botCall),
        ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.edit_outlined, size: 20),
        onPressed: () => _menu('edit'),
        child: Text(l.botEdit),
      ),
    ];
    final isSinglePane =
        WorkspaceShellScreen.maybeOf(context)?.isSinglePane ?? true;
    final available = state.visible && thread != null && !missing;
    final rawAppBar = AppBar(
      automaticallyImplyLeading: false,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      leading: Align(
        alignment: Alignment.topCenter,
        child: BackButton(onPressed: widget.onBack),
      ),
      toolbarHeight: toolbarHeight,
      title: bot == null ? const Text('Bots') : null,
      flexibleSpace: bot == null
          ? null
          : BotChatHeader(
              child: BotChatIdentity(
                bot: bot,
                avatarWrapper: thread == null
                    ? null
                    : (avatar) => _ChatMenu(
                        key: const ValueKey('bot_avatar_menu'),
                        tooltip:
                            '${bot.name} · ${MaterialLocalizations.of(context).showMenuTooltip}',
                        items: quickActions,
                        avatar: avatar,
                      ),
              ),
            ),
      actionsPadding: EdgeInsetsDirectional.only(
        end: 8,
        bottom: toolbarHeight - kMinInteractiveDimension,
      ),
      actions: [
        if (thread != null && state.canSpeak && thread.bot.tts.enabled)
          BotAutoSpeakButton(botId: widget.id),
        if (thread != null)
          _ChatMenu(
            key: const ValueKey('bot_chat_menu'),
            tooltip: MaterialLocalizations.of(context).showMenuTooltip,
            items: [
              ...quickActions,
              MenuItemButton(
                key: const ValueKey('bot_menu_history'),
                leadingIcon: const Icon(Icons.history, size: 20),
                onPressed: () => openWorkerHistory(context, thread.bot.id),
                child: Text(l.botWorkerHistory),
              ),
              if (state.canManageSchedules)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.event_repeat_rounded, size: 20),
                  onPressed: () => _menu('watch'),
                  child: Text(
                    '${l.botWatches} (${state.canSchedule ? thread.schedules.length : thread.watches.length})',
                  ),
                ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.restart_alt_rounded, size: 20),
                onPressed: thread.bot.busy || thread.bot.calling
                    ? null
                    : () => _menu('reset'),
                child: Text(l.botReset),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.delete_outline, size: 20),
                style: MenuItemButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                  iconColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: () => _menu('delete'),
                child: Text(l.botDelete),
              ),
            ],
          ),
      ],
    );

    if (!available) {
      _chromeEnabled = false;
      _syncChromeConstraints();
    }

    return Scaffold(
      key: ValueKey('bot_chat_${widget.id}'),
      extendBodyBehindAppBar: available,
      appBar: isSinglePane && available
          ? CollapsibleChatAppBar(
              hiddenListenable: _chromeVisibility,
              showStatusBarScrim: true,
              child: rawAppBar,
            )
          : rawAppBar,
      body: !available
          ? BotScreenUnavailable(
              code: missing
                  ? 'bot_not_found'
                  : !state.visible
                  ? 'disconnected'
                  : state.error,
            )
          : SafeArea(
              top: false,
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      // Legacy Bridges and silent failures may lack a timeline entry.
                      final recorded =
                          thread.bot.errorId != null &&
                          thread.posts.any(
                            (p) =>
                                p.id == thread.bot.errorId &&
                                p.role == 'failure',
                          );
                      final problem = state.restoring || recorded
                          ? null
                          : thread.bot.error;
                      final code = state.error ?? problem;
                      final showAttention =
                          !state.restoring &&
                          code == null &&
                          (thread.bot.waiting ||
                              thread.bot.workerIssueId != null);
                      final hasBanner =
                          (state.restoring && state.error == null) ||
                          code != null ||
                          showAttention;
                      final unobscuredHeight = math.max(
                        0.0,
                        box.maxHeight - headerHeight,
                      );
                      final bannerLimit = hasBanner
                          ? unobscuredHeight * .25
                          : 0.0;
                      _chromeEnabled = isSinglePane;
                      _hasBanner = hasBanner;
                      _syncChromeConstraints();

                      return FloatingComposerLayout(
                        content: Column(
                          children: [
                            if (hasBanner) SizedBox(height: headerHeight),
                            if (state.restoring && state.error == null)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: bannerLimit,
                                ),
                                child: const SingleChildScrollView(
                                  child: BotReconnectNotice(),
                                ),
                              ),
                            if (code != null)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: bannerLimit,
                                ),
                                child: SingleChildScrollView(
                                  child: BotErrorBanner(
                                    code,
                                    description: state.error == null
                                        ? botProblem(l, thread.bot)
                                        : null,
                                    retry: state.error != null
                                        ? _cubit.refresh
                                        : null,
                                  ),
                                ),
                              ),
                            if (showAttention)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: bannerLimit,
                                ),
                                child: SingleChildScrollView(
                                  child: _AttentionLinks(
                                    thread: thread,
                                    jump: _jump,
                                  ),
                                ),
                              ),
                            Expanded(
                              child: BotWorkerPanel(
                                key: ValueKey(widget.id),
                                thread: thread,
                                onRequest: () => _pickRequestTarget(thread),
                                onInstruct: _instructWorker,
                                onSchedule: state.canSchedule
                                    ? () => _pickScheduleTarget(thread)
                                    : null,
                                instructionActive: _draft.instruction != null,
                                scheduleActive: _draft.schedule != null,
                                topInset: hasBanner ? 0 : headerHeight,
                                onExpandedChanged: (expanded) {
                                  _workerPanelExpanded = expanded;
                                  _syncChromeConstraints();
                                },
                                latest: _focus != null || _showLatest
                                    ? ScrollToBottomButton(
                                        key: const ValueKey('bot_latest'),
                                        onPressed: _goToLatest,
                                      )
                                    : null,
                                onJump: _jump,
                                child: _Timeline(
                                  headerInset: hasBanner ? 0 : headerHeight,
                                  draft: _draft,
                                  thread: thread,
                                  focus: _focus,
                                  jump: _jump,
                                  scroll: _scroll,
                                  chromeVisibility: _chromeVisibility,
                                  onInstruct: _instructWorker,
                                  onScheduleApproved: _handleScheduleApproved,
                                  onSendScheduleError: _handleSendScheduleError,
                                ),
                              ),
                            ),
                          ],
                        ),
                        bars: const SizedBox.shrink(),
                        composer: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: math.max(
                              0,
                              unobscuredHeight - bannerLimit - 68,
                            ),
                          ),
                          child: SingleChildScrollView(
                            reverse: true,
                            child: BlocListener<BotCubit, BotState>(
                              listenWhen: (before, after) {
                                final previous = before.threads[widget.id];
                                final current = after.threads[widget.id];
                                if (_draft.schedule == null ||
                                    previous == null ||
                                    current == null) {
                                  return false;
                                }
                                return current.operations.any(
                                  (op) =>
                                      op.kind == 'schedule' &&
                                      op.isAuto &&
                                      op.status == 'done' &&
                                      previous.operation(op.id)?.status !=
                                          'done' &&
                                      _matchesSchedule(op),
                                );
                              },
                              listener: (_, _) => _setSchedule(null),
                              child: BotComposer(
                                thread: thread,
                                draft: _draft,
                                onSent: () => _jump(null),
                                onEditTarget: () => _pickRequestTarget(
                                  thread,
                                  initial: _draft.instruction,
                                ),
                                onClearTarget: () => _setInstruction(null),
                                onEditSchedule: () =>
                                    _pickScheduleTarget(thread),
                                onClearSchedule: () => _setSchedule(null),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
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
    this.avatar,
    required this.tooltip,
    required this.items,
  });

  final Widget? avatar;
  final String tooltip;
  final List<MenuItemButton> items;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: items,
      builder: (context, controller, _) {
        void toggle() =>
            controller.isOpen ? controller.close() : controller.open();
        return PopScope(
          canPop: !controller.isOpen,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && controller.isOpen) controller.close();
          },
          child: Tooltip(
            message: tooltip,
            child: Semantics(
              expanded: controller.isOpen,
              child: avatar != null
                  ? InkResponse(onTap: toggle, child: avatar)
                  : FrostedActionButton(
                      onPressed: toggle,
                      child: Icon(Icons.adaptive.more),
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _FirstConversation extends StatelessWidget {
  const _FirstConversation({required this.thread, required this.draft});
  final BotThread thread;
  final BotChatDraft draft;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final bot = thread.bot;
    final assigned = context.watch<BotCubit>().state.assigned(bot);
    final intro = assigned.isEmpty
        ? [
            bot.name,
            if (bot.role.isNotEmpty) bot.role,
            bot.sozoroAssistant ? l.botUnassignedHelp : l.botIntro,
          ]
        : bot.role.isNotEmpty
        ? [bot.name, bot.role]
        : bot.autoMemory
        ? l.botFirstTask.split('\n')
        : [bot.name, assigned.map((p) => p.name).join(', ')];
    final example = switch (assigned.length) {
      0 => bot.sozoroAssistant ? l.botHelpExample : null,
      1 when thread.targets.isEmpty => l.botExploreExample,
      _ => l.botWorkExample,
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(child: BotAvatar(bot: bot, size: 88)),
              const SizedBox(height: 18),
              Text(
                intro.first,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (intro.length > 1) ...[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 282),
                  child: Text(
                    intro.skip(1).join('\n'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.6,
                      color: botSecondaryText(context),
                    ),
                  ),
                ),
              ],
              if (example != null &&
                  draft.instruction == null &&
                  draft.schedule == null)
                ListenableBuilder(
                  listenable: Listenable.merge([
                    draft.text,
                    draft.sending,
                    draft.projects,
                    draft.images,
                    draft.media,
                  ]),
                  builder: (context, _) {
                    if (draft.text.text.isNotEmpty ||
                        draft.sending.value ||
                        draft.projects.value.isNotEmpty ||
                        draft.images.value.isNotEmpty ||
                        draft.media.value.isNotEmpty) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: OutlinedButton.icon(
                        key: const ValueKey('bot_example'),
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        label: Text(example, textAlign: TextAlign.center),
                        onPressed: () {
                          if (draft.text.text.isNotEmpty ||
                              draft.sending.value) {
                            return;
                          }
                          draft.messageId = null;
                          draft.text.value = TextEditingValue(
                            text: example,
                            selection: TextSelection.collapsed(
                              offset: example.length,
                            ),
                          );
                          draft.requestFocus();
                        },
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AttentionLinks extends StatelessWidget {
  const _AttentionLinks({required this.thread, required this.jump});
  final BotThread thread;
  final ValueChanged<String> jump;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final bot = thread.bot;
    final issue = thread.operation(bot.workerIssueId);
    final reviews = thread.operations.where(
      (op) => bot.waiting && (op.proposed || (op.waiting && op.approval)),
    );
    return Column(
      children: [
        for (final op in [...reviews, ?issue])
          Row(
            children: [
              Expanded(
                child: TextButton(
                  key: ValueKey('bot_attention_${op.id}'),
                  onPressed: () => jump(op.id),
                  child: Row(
                    children: [
                      Icon(
                        op == issue
                            ? Icons.priority_high_rounded
                            : Icons.more_horiz_rounded,
                        size: 18,
                        color: op == issue
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.tertiary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          [
                            if (op == issue)
                              bot.workerProblem(l)
                            else if (op.proposed)
                              l.botWaiting
                            else
                              l.botApproval,
                            op.target?.name ?? operationName(l, op.kind),
                            botTime(op.updatedAt),
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const Icon(Icons.chevron_right, size: 16),
                    ],
                  ),
                ),
              ),
              if (op == issue)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * .43,
                  ),
                  child: ResolveWorkerIssue(bot: bot, operation: op),
                ),
            ],
          ),
      ],
    );
  }
}

class _Timeline extends StatelessWidget {
  // Let the last links scroll clear of the 44px floating buttons and their margin.
  static const _bottomInset = 64.0;

  final BotChatDraft draft;
  final double headerInset;
  const _Timeline({
    required this.headerInset,
    required this.draft,
    required this.thread,
    required this.focus,
    required this.jump,
    required this.scroll,
    required this.chromeVisibility,
    required this.onInstruct,
    this.onScheduleApproved,
    this.onSendScheduleError,
  });
  final ScrollController scroll;
  final ChatChromeVisibilityController chromeVisibility;
  final BotThread thread;
  final String? focus;
  final ValueChanged<String?> jump;
  final ValueChanged<BotSource> onInstruct;
  final ValueChanged<BotOperation>? onScheduleApproved;
  final void Function(String errorPrompt, BotScheduleTarget target)?
  onSendScheduleError;

  @override
  Widget build(BuildContext context) {
    final obscuredBottom = FloatingComposerStatus.obscuredBottomOf(context);
    final bottomPadding = _bottomInset + obscuredBottom;
    final items = <({String id, int at, Object value})>[
      for (final op in thread.operations)
        (id: op.id, at: op.createdAt, value: op),
      for (final post in thread.posts) (id: post.id, at: post.at, value: post),
    ]..sort((a, b) => a.at.compareTo(b.at));
    final showBusy = thread.bot.busy;
    if (items.isEmpty && !showBusy) {
      return Padding(
        padding: EdgeInsets.only(top: headerInset, bottom: bottomPadding),
        child: _FirstConversation(thread: thread, draft: draft),
      );
    }
    final index = items.indexWhere((item) => item.id == focus);
    bool onScroll(ScrollNotification notification) {
      dismissChatKeyboardOnScroll(context, notification);
      return chromeVisibility.handleScrollNotification(
        notification,
        reverse: index == -1,
      );
    }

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
                onInstruct: onInstruct,
                onScheduleApproved: onScheduleApproved,
                onSendScheduleError: onSendScheduleError,
              )
            : _Post(
                thread: thread,
                post: item.value as BotPost,
                jump: jump,
                onInstruct: onInstruct,
                images: draft.sentImages[item.id] ?? const [],
              ),
      );
    }

    Widget busyEntry() => Padding(
      padding: const EdgeInsets.fromLTRB(14, 7, 14, 7),
      child: _BotBusyIndicator(bot: thread.bot),
    );

    return LayoutBuilder(
      builder: (context, box) {
        if (index == -1) {
          final totalCount = items.length + (showBusy ? 1 : 0);
          return NotificationListener<ScrollNotification>(
            onNotification: onScroll,
            child: ListView.builder(
              key: ValueKey(('bot_timeline', thread.bot.id)),
              reverse: true,
              controller: scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
              padding: EdgeInsets.only(
                top: headerInset + 8,
                bottom: bottomPadding,
              ),
              itemCount: totalCount,
              itemBuilder: (_, i) {
                if (showBusy && i == 0) return busyEntry();
                final offset = showBusy ? i - 1 : i;
                return entry(items.length - 1 - offset);
              },
            ),
          );
        }
        // Center slivers let an arbitrary older request open at the top, with
        // scroll in both directions, without laying out every previous bubble.
        final center = ValueKey(('bot_focus', focus));
        final trailingCount = items.length - index;
        return NotificationListener<ScrollNotification>(
          onNotification: onScroll,
          child: CustomScrollView(
            key: ValueKey(('timeline', focus)),
            center: center,
            anchor: box.maxHeight == 0 ? 0 : headerInset / box.maxHeight,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: headerInset)),
              SliverList.builder(
                itemCount: index,
                itemBuilder: (_, i) => entry(index - 1 - i),
              ),
              SliverList.builder(
                key: center,
                itemCount: trailingCount + (showBusy ? 1 : 0),
                itemBuilder: (_, i) {
                  if (showBusy && i == trailingCount) return busyEntry();
                  return entry(index + i);
                },
              ),
              SliverToBoxAdapter(child: SizedBox(height: bottomPadding)),
            ],
          ),
        );
      },
    );
  }
}

class _BotBusyIndicator extends StatelessWidget {
  const _BotBusyIndicator({required this.bot});
  final BotProfile bot;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: const ValueKey('bot_busy_indicator'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: AppSpacing.assistantBubbleBorderRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(child: BotAvatar.inline(bot: bot)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                '${bot.name} · ${l.botBusy}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(color: secondary),
              ),
            ),
            const SizedBox(width: 8),
            _BusyDots(color: secondary),
          ],
        ),
      ),
    );
  }
}

class _BusyDots extends StatefulWidget {
  const _BusyDots({required this.color});
  final Color color;

  @override
  State<_BusyDots> createState() => _BusyDotsState();
}

class _BusyDotsState extends State<_BusyDots>
    with SingleTickerProviderStateMixin {
  static const _cycle = Duration(milliseconds: 1200);

  AnimationController? _controller;
  SharedClockAnimation? _clockAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  void _syncAnimation() {
    final active = shouldAnimateStatus(context);
    if (useLowFpsStatusAnimations) {
      _controller?.dispose();
      _controller = null;
      _clockAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) => clock.phase(_cycle),
        idleValue: 0,
      );
      _clockAnimation!.setActive(active);
    } else {
      _clockAnimation?.dispose();
      _clockAnimation = null;
      if (active) {
        _controller ??= AnimationController(vsync: this, duration: _cycle);
        if (!_controller!.isAnimating) _controller!.repeat();
      } else if (_controller != null) {
        _controller!.stop();
        _controller!.reset();
      }
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    _clockAnimation?.dispose();
    super.dispose();
  }

  double _opacityFor(double phase, int index) {
    final shifted = (phase - index * 0.2) % 1.0;
    final wave = 0.5 - 0.5 * math.cos(shifted * 2 * math.pi);
    return 0.3 + 0.7 * wave;
  }

  @override
  Widget build(BuildContext context) {
    final animation = _clockAnimation ?? _controller;
    Widget dots(double phase) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 3; i++)
          Padding(
            padding: EdgeInsets.only(left: i == 0 ? 0 : 3),
            // Fade the fill color directly; an animated Opacity would add a
            // saveLayer per dot on every clock tick.
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: widget.color.withValues(
                  alpha:
                      widget.color.a *
                      (animation == null ? 0.6 : _opacityFor(phase, i)),
                ),
                shape: BoxShape.circle,
              ),
              child: const SizedBox(width: 5, height: 5),
            ),
          ),
      ],
    );

    if (animation == null) return dots(0);
    return AnimatedBuilder(
      animation: animation,
      builder: (_, _) => dots(animation.value),
    );
  }
}

class _Post extends StatelessWidget {
  final List<Uint8List> images;
  const _Post({
    required this.images,
    required this.thread,
    required this.post,
    required this.jump,
    required this.onInstruct,
  });
  final BotThread thread;
  final BotPost post;
  final ValueChanged<String> jump;
  final ValueChanged<BotSource> onInstruct;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final user = post.role == 'user';
    final canSpeak = context.select<BotCubit, bool>((c) => c.state.canSpeak);
    final showSpeakButton =
        !user &&
        canSpeak &&
        thread.bot.tts.enabled &&
        post.role != 'failure' &&
        post.text.trim().isNotEmpty;
    final appColors = theme.extension<AppColors>();
    final op = thread.operation(post.operationId);
    final worker = op != null && post.role == 'reply' && !op.proposed
        ? thread.liveTarget(op)
        : null;
    Widget sourceLink(BotSource source) => BotLink(
      key: ValueKey('bot_source_${post.id}_${source.id}'),
      onPressed: () => openBotSource(context, source, thread),
      icon: Icons.link,
      label: '${source.uniqueLabel} · ${botTime(source.checkedAt)}',
    );
    final schedule = thread.schedule(post.scheduleId);
    final watch = thread.watches.where((w) => w.id == post.watchId).firstOrNull;
    final scheduleName = schedule?.spec.name ?? watch?.spec['name'] as String?;
    final isSchedulePost =
        post.role == 'watch' ||
        (post.role == 'failure' &&
            (post.scheduleId != null || post.watchId != null));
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
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: user
                ? (constraints.maxWidth * AppSpacing.maxBubbleWidthFraction)
                      .clamp(0.0, 560.0)
                : 740,
          ),
          padding: EdgeInsets.fromLTRB(
            AppSpacing.bubblePaddingH,
            AppSpacing.bubblePaddingV,
            AppSpacing.bubblePaddingH,
            op != null || post.remembered.isNotEmpty || post.sources.isNotEmpty
                ? 2
                : AppSpacing.bubblePaddingV,
          ),
          decoration: BoxDecoration(
            color: user
                ? appColors?.userBubble ?? colors.surfaceContainerHighest
                : colors.surfaceContainerHigh,
            borderRadius: user
                ? AppSpacing.userBubbleBorderRadius
                : AppSpacing.assistantBubbleBorderRadius,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!user)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          [
                            thread.bot.name,
                            if (isSchedulePost) (scheduleName ?? l.botWatches),
                            if (op != null) op.target?.name ?? l.botReply,
                            botTime(post.at, date: false),
                          ].join(' · '),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: botSecondaryText(context),
                          ),
                        ),
                      ),
                      if (showSpeakButton)
                        BotPostSpeakButton(
                          botId: thread.bot.id,
                          postId: post.id,
                        ),
                    ],
                  ),
                ),
              if (post.imageCount > 0 || post.fileNames.isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final image in images)
                      InkWell(
                        key: ValueKey(
                          'bot_image_${post.id}_${images.indexOf(image)}',
                        ),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => FullScreenImageViewer(bytes: image),
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(
                            image,
                            width: 96,
                            height: 80,
                            fit: BoxFit.cover,
                            cacheWidth: 288,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.broken_image),
                          ),
                        ),
                      ),
                    if (images.isEmpty && post.imageCount > 0) ...[
                      const Icon(Icons.image_outlined, size: 16),
                      Text('×${post.imageCount}'),
                    ],
                    for (final name in post.fileNames)
                      Text(name, overflow: TextOverflow.ellipsis),
                  ],
                ),
              if (post.role == 'failure')
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2, right: 7),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: colors.error,
                      ),
                    ),
                    Flexible(
                      child: SelectableText(
                        post.text == 'interrupted'
                            ? botInterruption(l, post.interruptedReason)
                            : botError(l, post.text),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                )
              else if (user)
                SelectableText(
                  post.text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: appColors?.userBubbleText ?? colors.onSurface,
                  ),
                )
              else
                BotMarkdown(
                  botId: thread.bot.id,
                  text: post.text,
                  operation: op,
                ),
              if (post.rememberedPersona || post.rememberedMemory)
                Wrap(
                  spacing: 4,
                  children: [
                    if (post.rememberedPersona)
                      BotLink(
                        key: ValueKey('bot_remembered_persona_${post.id}'),
                        onPressed: () => editBot(
                          context,
                          existing: thread.bot,
                          showPersona: true,
                        ),
                        icon: Icons.face_retouching_natural_outlined,
                        label: l.botPersonaUpdated,
                      ),
                    if (post.rememberedMemory)
                      BotLink(
                        key: ValueKey('bot_remembered_${post.id}'),
                        onPressed: () => editBot(
                          context,
                          existing: thread.bot,
                          showMemory: true,
                        ),
                        icon: Icons.auto_stories_outlined,
                        label: l.botRemembered,
                      ),
                  ],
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
                    BotLink(
                      icon: Icons.arrow_upward_rounded,
                      onPressed: () => jump(op.id),
                      label: l.botViewRequest,
                    ),
                    if (op.reply != null)
                      BotLink(
                        key: ValueKey('bot_report_original_${op.id}'),
                        icon: Icons.article_outlined,
                        onPressed: () =>
                            viewOriginal(context, thread.bot.id, op),
                        label: l.botViewOriginal,
                      ),
                    if (worker != null && thread.canInstruct(worker))
                      BotWorkerInstructionLink(
                        key: ValueKey('bot_report_follow_up_${op.id}'),
                        worker: worker,
                        onInstruct: onInstruct,
                        followUp: true,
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
