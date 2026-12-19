import 'dart:async';
import 'dart:convert';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/image_paste_shortcut.dart';
import '../../models/messages.dart' show ProcessStatus;
import '../../services/desktop_image_drop_service.dart';
import '../../widgets/chat_input_bar.dart';
import '../../widgets/frosted_composer.dart';
import '../chat_session/widgets/composer_attachments.dart';
import '../chat_session/widgets/floating_composer_layout.dart';
import '../../hooks/use_list_auto_complete.dart';
import '../../hooks/use_voice_input.dart';
import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../../services/file_index_cache_service.dart';
import '../../services/prompt_history_service.dart';
import '../../theme/provider_style.dart';
import '../../utils/composer_tokens.dart';
import '../../utils/file_mention_matcher.dart';
import '../../utils/keyboard_shortcut_matchers.dart';
import '../../utils/ordered_list_editing.dart';
import '../../utils/platform_helper.dart';
import '../../utils/session_mentions.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/desktop_palette.dart';
import '../../widgets/file_mention_overlay.dart';
import '../../widgets/slash_command_sheet.dart' show SlashCommand;
import '../prompt_history/prompt_history_recall.dart';
import '../prompt_history/widgets/prompt_history_sheet.dart';
import '../settings/state/settings_cubit.dart';
import 'bot_client.dart';
import 'bot_device_settings.dart';
import 'bot_editor.dart';
import 'bot_project_picker.dart';
import 'bot_models.dart';
import 'bot_requests.dart';
import 'bot_schedules.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

/// Persistent draft state for [BotChatScreen] that survives reconnects.
class BotChatDraft {
  // The cubit owns the lifetime. Keep one live draft across route transitions
  // so even an acknowledgement after leaving clears exactly the sent draft.
  static final _stores = Expando<Map<(String?, String), BotChatDraft>>();
  static BotChatDraft acquire(BotCubit cubit, String id) {
    final store = _stores[cubit] ??= {};
    final key = (cubit.bridgeId, id);
    final draft = store.putIfAbsent(
      key,
      () => BotChatDraft._(() => store.remove(key)),
    );
    draft._views++;
    return draft;
  }

  BotChatDraft._(this._remove);
  final VoidCallback _remove;
  int _views = 0;
  final sending = ValueNotifier(false);
  final projects = ValueNotifier<List<BotProject>>(const []);

  void release() {
    _views--;
    _prune();
  }

  void finishSending() {
    sending.value = false;
    _prune();
  }

  void _prune() {
    if (_views != 0 || sending.value) return;
    sentImages.clear();
    if (text.text.isNotEmpty ||
        images.value.isNotEmpty ||
        media.value.isNotEmpty) {
      return;
    }
    _remove();
    dispose();
  }

  final text = ComposerTextEditingController();
  final focusRequests = ValueNotifier<int>(0);
  final images = ValueNotifier<List<ComposerImage>>([]);
  final media = ValueNotifier<List<ComposerMedia>>([]);
  final sketches = ValueNotifier<Map<int, String>>({});
  // Keep recent previews local to this screen, outside Bot thread snapshots.
  final sentImages = <String, List<Uint8List>>{};

  void rememberImages(String id, List<ComposerImage> images) {
    sentImages[id] = [for (final image in images) image.bytes];
    var bytes = sentImages.values
        .expand((group) => group)
        .fold<int>(0, (n, image) => n + image.length);
    while (bytes > 32 * 1024 * 1024 || sentImages.length > 32) {
      for (final image in sentImages.remove(sentImages.keys.first)!) {
        bytes -= image.length;
      }
    }
  }

  String? messageId;
  String? shared;
  BotInstructionTarget? instruction;
  BotScheduleTarget? schedule;
  final instructionIds = <String, String>{};

  void requestFocus() {
    focusRequests.value++;
  }

  void dispose() {
    sending.dispose();
    projects.dispose();
    images.dispose();
    media.dispose();
    sketches.dispose();
    text.dispose();
    focusRequests.dispose();
  }
}

/// Builds `@` completion candidates for a Bot's visible sessions/workers,
/// sorting `owned == true` workers first and disambiguating duplicate names.
List<SlashCommand> botTargetMentionCandidates(
  List<BotSource> targets,
  AppLocalizations l,
) {
  if (targets.isEmpty) return const [];
  final ordered = [
    ...targets.where((t) => t.owned),
    ...targets.where((t) => !t.owned),
  ];
  String labelFor(BotSource source) {
    final trimmed = source.name.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return '${providerFromRaw(source.provider).value}-${source.id}';
  }

  final counts = <String, int>{};
  for (final target in ordered) {
    final key = labelFor(target).toLowerCase();
    counts[key] = (counts[key] ?? 0) + 1;
  }

  String? statusLabel(String? status) => switch (status) {
    'idle' => l.liteModeIdle,
    'running' => l.liteModeRunning,
    'starting' => l.liteModeStarting,
    'waiting_approval' => l.liteModeWaiting,
    'compacting' => l.liteModeCompacting,
    final raw? when raw.isNotEmpty => raw,
    _ => null,
  };

  return [
    for (final target in ordered)
      SlashCommand(
        command: counts[labelFor(target).toLowerCase()]! > 1
            ? '@${labelFor(target)} (${target.id})'
            : '@${labelFor(target)}',
        description: [
          botProviderName(target.provider),
          if (target.project.isNotEmpty) target.project,
          ?statusLabel(target.status),
        ].join(' · '),
        icon: Icons.forum_outlined,
      ),
  ];
}

/// Unified 2-row composer for Bot chat and worker instruction mode.
class BotComposer extends HookWidget {
  const BotComposer({
    super.key,
    required this.thread,
    required this.draft,
    required this.onSent,
    required this.onEditTarget,
    required this.onClearTarget,
    this.onEditSchedule,
    this.onClearSchedule,
  });

  final BotThread thread;
  final BotChatDraft draft;
  final VoidCallback onSent;
  final VoidCallback onEditTarget;
  final VoidCallback onClearTarget;
  final VoidCallback? onEditSchedule;
  final VoidCallback? onClearSchedule;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final cubit = context.read<BotCubit>();
    final botState = context.watch<BotCubit>().state;
    final settings = context.watch<SettingsCubit?>()?.state;
    final bridge = context.read<BridgeService?>();
    final promptHistory = context.read<PromptHistoryService?>();

    final controller = draft.text;
    final bot = thread.bot;
    final instruction = draft.instruction;
    final schedule = instruction == null && botState.canSchedule
        ? draft.schedule
        : null;
    final inInstructionMode = instruction != null;
    final inScheduleMode = schedule != null;
    final validationError = instruction == null || botState.restoring
        ? null
        : validateBotInstructionTarget(instruction, thread, botState);
    // The cached file index may belong to an earlier connection at this
    // address. Resubscribe only after confirming the draft's destination.
    final instructionProjectPath =
        instruction == null || !botState.ready || validationError != null
        ? null
        : resolveBotInstructionProjectPath(
            instruction,
            bot.id,
            botState,
            bridge,
          );

    // Local transient UI state.
    final hasInputText = useState(controller.text.trim().isNotEmpty);
    final canDedent = useState(_currentLineHasLeadingSpaces(controller));
    final isInMentionContext = useState(false);
    final sending = draft.sending;
    useValueListenable(sending);
    final selection = draft.projects;
    useValueListenable(selection);
    final assistantChat =
        bot.sozoroAssistant &&
        !inInstructionMode &&
        !inScheduleMode &&
        draft.shared == null;
    useEffect(() {
      if (assistantChat || selection.value.isEmpty) return null;
      // The welcome message also listens to this draft. Do not invalidate
      // that sibling during the composer's build on a mode change.
      var active = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!active || selection.value.isEmpty) return;
        selection.value = const [];
        draft.messageId = null;
      });
      return () => active = false;
    }, [bot.id, assistantChat, cubit.bridgeId]);
    final sendError = useState<String?>(null);
    final sharedId = useState<String?>(inInstructionMode ? null : draft.shared);

    // Keep sharedId synced when switching modes or re-mounting with a draft.
    useEffect(() {
      if (inInstructionMode) {
        draft.shared = null;
        if (sharedId.value != null) sharedId.value = null;
      } else if (sharedId.value != draft.shared) {
        sharedId.value = draft.shared;
      }
      sendError.value = null;
      return null;
    }, [instruction, schedule]);

    // Input assists: markdown list continuation & voice input.
    useListAutoComplete(controller);
    final voice = useVoiceInput(controller);
    final indentSize = settings?.indentSize ?? 2;

    // File list for the target worker's project in instruction mode.
    final projectFiles = useState<List<String>>(const []);
    final fileListTruncated = useState(false);
    useEffect(() {
      if (bridge == null ||
          instructionProjectPath == null ||
          instructionProjectPath.isEmpty) {
        projectFiles.value = const [];
        fileListTruncated.value = false;
        return null;
      }
      final liveFiles = bridge.currentFileListForProject(
        instructionProjectPath,
      );
      projectFiles.value = liveFiles;
      fileListTruncated.value = liveFiles.isEmpty
          ? false
          : bridge.isFileListTruncatedForProject(instructionProjectPath);
      final sub = bridge
          .fileListMessagesForProject(instructionProjectPath)
          .listen((message) {
            if (bridge.isFileListUnverifiedCacheForProject(
              instructionProjectPath,
            )) {
              return;
            }
            projectFiles.value = message.files;
            fileListTruncated.value = message.truncated;
          });
      final cache = context.read<FileIndexCacheService?>();
      final bridgeId = bridge.currentBridgeCacheId;
      if (cache != null && bridgeId != null) {
        unawaited(cache.loadFrecency(bridgeId, instructionProjectPath));
      }
      bridge.requestProjectFileList(instructionProjectPath, liveOnly: true);
      return sub.cancel;
    }, [bridge, bridge?.connectionEpoch, instructionProjectPath]);
    final fileMentionSet = useMemoized(() => projectFiles.value.toSet(), [
      projectFiles.value,
    ]);
    final fileSearchRunner = useMemoized(FileMentionSearchRunner.new);
    useEffect(() => fileSearchRunner.dispose, [fileSearchRunner]);
    useEffect(() {
      fileSearchRunner.updatePaths(projectFiles.value);
      return null;
    }, [fileSearchRunner, projectFiles.value]);

    // Session mention candidates in normal chat mode.
    final sessionMentions = useMemoized(
      () => inInstructionMode
          ? const <SlashCommand>[]
          : botTargetMentionCandidates(thread.targets, l),
      [
        inInstructionMode,
        for (final t in thread.targets)
          Object.hash(t.id, t.name, t.provider, t.project, t.status, t.owned),
        l.localeName,
      ],
    );

    // Token highlighting config switches between session mentions and files.
    final tokenConfig = inInstructionMode
        ? ComposerTokenConfig(
            provider: providerFromRaw(instruction.provider),
            dollarTrigger: false,
            fileMentions: fileMentionSet,
          )
        : ComposerTokenConfig(
            provider: providerFromRaw(bot.provider),
            dollarTrigger: false,
            sessionMentions: sessionMentions.map((c) => c.command).toSet(),
          );
    controller.updateTokenState(
      config: tokenConfig,
      palette: ComposerTokenPalette.fromTheme(theme),
    );

    // Completion overlay state.
    final mentionPortalController = useMemoized(OverlayPortalController.new);
    final layerLink = useMemoized(LayerLink.new);
    final filteredSessions = useState<List<SlashCommand>>(const []);
    final filteredFileMatches = useState<List<FileMentionMatch>>(const []);
    final completionVisible = useState(false);
    final selectedCompletionIndex = useState(0);
    final previousTextRef = useRef(controller.text);
    final allowCompletionRef = useRef(false);

    void showCompletion(int count) {
      if (count <= 0) {
        _setPortalVisibility(mentionPortalController, visible: false);
        completionVisible.value = false;
        selectedCompletionIndex.value = 0;
        return;
      }
      completionVisible.value = true;
      selectedCompletionIndex.value = 0;
      _setPortalVisibility(mentionPortalController, visible: true);
    }

    void hideCompletion() {
      allowCompletionRef.value = false;
      fileSearchRunner.cancelPending();
      _setPortalVisibility(mentionPortalController, visible: false);
      completionVisible.value = false;
      selectedCompletionIndex.value = 0;
    }

    // Changing the destination cancels completion. Losing its file index
    // during recovery just suspends the active query until fresh files arrive.
    useEffect(() {
      hideCompletion();
      return null;
    }, [instruction, validationError]);

    // Text & completion listener.
    useEffect(
      () {
        var active = true;

        void onChange() {
          final text = controller.text;
          final selection = controller.selection;
          final textChanged = text != previousTextRef.value;
          previousTextRef.value = text;

          if (textChanged) {
            draft.messageId = null;
            if (sendError.value != null) sendError.value = null;
          }

          final trimmed = text.trim().isNotEmpty;
          if (trimmed != hasInputText.value) hasInputText.value = trimmed;

          final dedentable = _currentLineHasLeadingSpaces(controller);
          if (dedentable != canDedent.value) canDedent.value = dedentable;

          if (!selection.isValid || !selection.isCollapsed) {
            if (isInMentionContext.value) isInMentionContext.value = false;
            hideCompletion();
            return;
          }

          final cursorPos = selection.baseOffset;
          final mentionQuery = extractFileMentionQuery(text, cursorPos);
          final inMention = mentionQuery != null;
          if (inMention != isInMentionContext.value) {
            isInMentionContext.value = inMention;
          }

          if (textChanged) {
            allowCompletionRef.value = mentionQuery != null;
          } else if (!allowCompletionRef.value && !completionVisible.value) {
            return;
          }

          if (mentionQuery == null) {
            fileSearchRunner.cancelPending();
            filteredSessions.value = const [];
            filteredFileMatches.value = const [];
            hideCompletion();
            return;
          }

          final q = mentionQuery.toLowerCase();
          if (inInstructionMode) {
            final files = projectFiles.value;
            if (files.isEmpty) {
              fileSearchRunner.cancelPending();
              filteredSessions.value = const [];
              filteredFileMatches.value = const [];
              _setPortalVisibility(mentionPortalController, visible: false);
              completionVisible.value = false;
              return;
            }
            final cache = context.read<FileIndexCacheService?>();
            final bridgeId = bridge?.currentBridgeCacheId;
            final frecencyScores =
                cache != null &&
                    bridgeId != null &&
                    instructionProjectPath != null &&
                    instructionProjectPath.isNotEmpty
                ? cache.getFrecencyScoresSync(bridgeId, instructionProjectPath)
                : const <String, double>{};
            fileSearchRunner.search(
              query: mentionQuery,
              frecencyScores: frecencyScores,
              limit: 15,
              onResults: (matches) {
                if (!active || !context.mounted) return;
                filteredSessions.value = const [];
                filteredFileMatches.value = matches;
                showCompletion(matches.length);
              },
            );
          } else {
            fileSearchRunner.cancelPending();
            if (sessionMentions.isEmpty) {
              filteredSessions.value = const [];
              filteredFileMatches.value = const [];
              _setPortalVisibility(mentionPortalController, visible: false);
              completionVisible.value = false;
              return;
            }
            final matched = filterSessionMentions(sessionMentions, q);
            filteredSessions.value = matched;
            filteredFileMatches.value = const [];
            showCompletion(matched.length);
          }
        }

        controller.addListener(onChange);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (active && context.mounted) onChange();
        });
        return () {
          active = false;
          controller.removeListener(onChange);
        };
      },
      [
        controller,
        inInstructionMode,
        sessionMentions,
        projectFiles.value,
        fileSearchRunner,
        instructionProjectPath,
      ],
    );

    void onSessionMentionSelected(SlashCommand item) {
      hideCompletion();
      _replaceActiveTriggerQuery(
        controller,
        trigger: '@',
        replacement: '${item.command} ',
      );
    }

    void onFileMentionSelected(String filePath) {
      hideCompletion();
      final cache = context.read<FileIndexCacheService?>();
      final bridgeId = bridge?.currentBridgeCacheId;
      if (cache != null &&
          bridgeId != null &&
          instructionProjectPath != null &&
          instructionProjectPath.isNotEmpty) {
        unawaited(
          cache.recordMention(bridgeId, instructionProjectPath, filePath),
        );
      }
      _replaceActiveTriggerQuery(
        controller,
        trigger: '@',
        replacement: '@$filePath ',
      );
    }

    int completionCount() =>
        filteredSessions.value.length + filteredFileMatches.value.length;

    void moveCompletionSelection(int delta) {
      final count = completionCount();
      if (count <= 0) return;
      final current = selectedCompletionIndex.value.clamp(0, count - 1);
      selectedCompletionIndex.value = (current + delta + count) % count;
    }

    bool selectActiveCompletion() {
      if (!completionVisible.value) return false;
      final count = completionCount();
      if (count <= 0) {
        hideCompletion();
        return false;
      }
      final index = selectedCompletionIndex.value.clamp(0, count - 1);
      if (index < filteredSessions.value.length) {
        onSessionMentionSelected(filteredSessions.value[index]);
      } else {
        onFileMentionSelected(
          filteredFileMatches.value[index - filteredSessions.value.length].path,
        );
      }
      return true;
    }

    KeyEventResult handleCompletionKeyEvent(KeyEvent event) {
      if (!completionVisible.value) return KeyEventResult.ignored;
      if (!controller.selection.isValid || !controller.selection.isCollapsed) {
        hideCompletion();
        return KeyEventResult.ignored;
      }
      final key = event.logicalKey;
      final hardware = HardwareKeyboard.instance;
      if (isNextItemKey(event)) {
        moveCompletionSelection(1);
        return KeyEventResult.handled;
      }
      if (isPreviousItemKey(event)) {
        moveCompletionSelection(-1);
        return KeyEventResult.handled;
      }
      if (isControlLetterPress(
        event,
        key: LogicalKeyboardKey.keyA,
        controlCharacter: 0x01,
      )) {
        if (completionCount() > 0) selectedCompletionIndex.value = 0;
        return KeyEventResult.handled;
      }
      if (isControlLetterPress(
        event,
        key: LogicalKeyboardKey.keyE,
        controlCharacter: 0x05,
      )) {
        final count = completionCount();
        if (count > 0) selectedCompletionIndex.value = count - 1;
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.tab ||
          ((key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.numpadEnter) &&
              !hardware.isShiftPressed)) {
        selectActiveCompletion();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        hideCompletion();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // Prompt history recall (↑ / ↓) and sheet.
    final bridgeIdentity = cubit.bridgeId;
    final historySessionId = 'bot:${bot.id}';
    final historyBridgeId =
        bridge?.promptHistoryBridgeId ??
        promptHistory?.bridgeIdForUrl(bridge?.lastUrl);
    final historySheetOpen = useRef(false);
    final historyRecall = useMemoized(
      () => promptHistory == null
          ? null
          : PromptHistoryRecall(
              loadEntries: () async {
                final entries = await promptHistory.getPrompts(
                  sort: PromptSortOrder.recency,
                  filters: const PromptHistoryFilters(currentProjectOnly: true),
                  currentBotSessionId: historySessionId,
                  currentBridgeId: historyBridgeId,
                  limit: 200,
                );
                return [for (final entry in entries) entry.text];
              },
            ),
      [promptHistory, historySessionId, historyBridgeId],
    );

    KeyEventResult handleHistoryRecallKeyEvent(KeyEvent event) {
      final recall = historyRecall;
      if (recall == null) return KeyEventResult.ignored;
      final older = isPreviousItemKey(event);
      if (!older && !isNextItemKey(event)) return KeyEventResult.ignored;
      final text = controller.text;
      if (!recall.canStep(text, older: older) ||
          !controller.selection.isCollapsed) {
        return KeyEventResult.ignored;
      }
      unawaited(() async {
        final next = await recall.step(text, older: older);
        if (next == null || !context.mounted) return;
        if (controller.text != text) return;
        controller.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
        hideCompletion();
      }());
      return KeyEventResult.handled;
    }

    void showPromptHistory() {
      if (promptHistory == null) return;
      if (historySheetOpen.value) {
        Navigator.of(context).maybePop();
        return;
      }
      historySheetOpen.value = true;
      Widget history({required bool palette}) => PromptHistorySheet(
        service: promptHistory,
        bridgeService: bridge,
        palette: palette,
        currentBotSessionId: historySessionId,
        currentBridgeId: historyBridgeId,
        onSelect: (text) {
          if (!context.mounted || sending.value) return;
          controller.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
          hideCompletion();
          if (isDesktopPlatform) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) draft.requestFocus();
            });
          }
        },
      );
      final closed = isDesktopPlatform
          ? showDesktopPalette<void>(
              context: context,
              builder: (_) => history(palette: true),
            )
          : showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              constraints: const BoxConstraints(),
              builder: (_) =>
                  _BotPromptHistorySheetFrame(child: history(palette: false)),
            );
      closed.whenComplete(() => historySheetOpen.value = false);
    }

    void indent() {
      _applyIndent(controller, ' ' * indentSize, isIndent: true);
      canDedent.value = _currentLineHasLeadingSpaces(controller);
    }

    void dedent() {
      _applyIndent(controller, ' ' * indentSize, isIndent: false);
      canDedent.value = _currentLineHasLeadingSpaces(controller);
    }

    void insertMention() {
      if (!inInstructionMode && sessionMentions.isEmpty) {
        AppToast.of(
          context,
        ).show(botState.assigned(bot).isEmpty ? l.botIntro : l.botNoMentions);
        return;
      }
      allowCompletionRef.value = true;
      _insertTrigger(controller, '@');
      draft.requestFocus();
    }

    Future<void> shareClaude(String id) async {
      if (!context.mounted || inInstructionMode) return;
      final source = thread.target(id);
      if (source == null || !source.isClaude) return;
      final ok = await confirmBot(
        context,
        title: l.botClaudeShare,
        body: '${l.botClaudeHint}\n${bot.name}\n\n${source.uniqueLabel}',
        action: l.botShare,
      );
      if (context.mounted && ok) {
        draft.shared = id;
        draft.messageId = null;
        sharedId.value = id;
      }
    }

    final images = useValueListenable(draft.images);
    final media = useValueListenable(draft.media);
    final sketches = useValueListenable(draft.sketches);
    final chatMode = !inInstructionMode && !inScheduleMode;
    final hasFiles = chatMode && (images.isNotEmpty || media.isNotEmpty);
    final enabled = chatMode && thread.supportsChatFiles && !sending.value;
    final active = useRef(enabled);
    active.value = enabled;
    final attachments = ComposerAttachments(
      context: context,
      attachedImages: draft.images,
      attachedMediaFiles: draft.media,
      attachedSketchDocuments: draft.sketches,
      isSketchOpen: useRef(false),
      hideAllCompletions: hideCompletion,
      saveAttachments: () => draft.messageId = null,
      isActive: () => active.value && !sending.value,
      canAttachMedia:
          thread.supportsChatMedia &&
          bot.provider == 'antigravity' &&
          bridge?.supportsAntigravityMedia == true,
    );
    useEffect(() {
      void resetId() => draft.messageId = null;
      draft.media.addListener(resetId);
      return () => draft.media.removeListener(resetId);
    }, [draft]);
    final direct = settings?.openGalleryDirectly ?? false;

    Future<void> send() async {
      if (!cubit.state.ready) return;
      final submittedText = controller.text;
      final content = submittedText.trim();
      if (sending.value || (content.isEmpty && !hasFiles)) return;
      if (hasFiles && !thread.supportsChatFiles) {
        sendError.value = 'unsupported';
        return;
      }

      if (hasFiles && media.isNotEmpty && !attachments.canAttachMedia) {
        sendError.value = 'unsupported_media';
        return;
      }
      if (hasFiles &&
          (images.any((i) => i.bytes.length > 20 * 1024 * 1024) ||
              images.fold<int>(0, (n, i) => n + i.bytes.length) >
                  25 * 1024 * 1024)) {
        sendError.value = 'attachment_too_large';
        return;
      }
      if (instruction != null) {
        final invalid = validateBotInstructionTarget(
          instruction,
          thread,
          cubit.state,
        );
        if (invalid != null) {
          sendError.value = invalid;
          return;
        }
        final action = instruction.buildAction(content);
        final expected = instruction.buildExpected();
        final id = draft.instructionIds.putIfAbsent(
          jsonEncode([action, expected]),
          botId,
        );
        sending.value = true;
        sendError.value = null;
        try {
          await cubit.execute(bot.id, id, action, expected: expected);
          if (context.mounted) hideCompletion();
          if (controller.text == submittedText) controller.clear();
          if (draft.instruction == instruction) {
            draft.instruction = null;
            if (context.mounted) onClearTarget();
          }
          draft.messageId = null;
          draft.shared = null;
          draft.instructionIds.clear();
          if (context.mounted) sharedId.value = null;
          if (promptHistory != null && cubit.bridgeId == bridgeIdentity) {
            unawaited(
              promptHistory.recordPrompt(
                content,
                sessionId: historySessionId,
                projectPath: instructionProjectPath ?? '',
                bridgeService: bridge,
              ),
            );
          }
          if (context.mounted) onSent();
        } catch (e) {
          if (context.mounted) sendError.value = botErrorCode(e);
        } finally {
          draft.finishSending();
        }
        return;
      }

      // Normal Bot chat message.
      final shared = draft.shared;
      if (shared != null && thread.target(shared)?.isClaude != true) {
        sendError.value = 'scope_changed';
        return;
      }
      final id = draft.messageId ??= botId();
      sending.value = true;
      sendError.value = null;
      try {
        final device = assistantChat ? context.read<SettingsCubit?>() : null;
        final selected = assistantChat ? selection.value : const <BotProject>[];
        final command = device != null && selected.isEmpty
            ? BotDeviceCommand.parse(content)
            : null;
        if (command != null) {
          await command.apply(cubit, device!, bot);
        }
        await cubit.send(
          'chat',
          id: bot.id,
          args: {
            'messageId': id,
            'text': content.isNotEmpty
                ? content
                : images.isNotEmpty
                ? 'What is in this image?'
                : 'Please check the attached file.',
            if (hasFiles && images.isNotEmpty)
              'images': [
                for (final image in images)
                  {
                    'mimeType': image.mimeType,
                    'base64': base64Encode(image.bytes),
                  },
              ],
            if (hasFiles && media.isNotEmpty)
              'attachments': [
                for (final file in media)
                  {
                    'name': file.name,
                    'mimeType': file.mimeType,
                    'base64': base64Encode(file.bytes),
                  },
              ],
            if (device != null)
              'device': {
                'theme': device.state.themeMode.name,
                'display': command == BotDeviceCommand.hidden
                    ? 'hidden'
                    : cubit.state.display.name,
                if (command != null)
                  'applied': ThemeMode.values.any((v) => v.name == command.name)
                      ? 'theme'
                      : 'display',
              },
            if (selected.isNotEmpty)
              'selectedProjects': [
                for (final p in selected)
                  {'id': p.id, 'name': p.name, 'roots': p.roots},
              ],
            if (shared != null) 'shareClaude': [shared],
            if (schedule != null)
              'scheduleContext': schedule.toScheduleContext(),
          },
        );
        if (command == BotDeviceCommand.hidden) {
          cubit.setDisplay(BotDisplay.hidden);
        }
        selection.value = const [];
        if (hasFiles) {
          if (images.isNotEmpty) draft.rememberImages(id, images);
          if (identical(draft.images.value, images)) {
            draft.images.value = [];
            draft.sketches.value = {};
          }
          if (identical(draft.media.value, media)) draft.media.value = [];
        }
        if (context.mounted) hideCompletion();
        if (controller.text == submittedText) controller.clear();
        draft.messageId = null;
        draft.shared = null;
        if (context.mounted) sharedId.value = null;
        if (promptHistory != null &&
            content.isNotEmpty &&
            cubit.bridgeId == bridgeIdentity) {
          unawaited(
            promptHistory.recordPrompt(
              content,
              sessionId: historySessionId,
              projectPath: '',
              bridgeService: bridge,
            ),
          );
        }
        if (context.mounted) onSent();
      } catch (e) {
        if (context.mounted) sendError.value = botErrorCode(e);
      } finally {
        draft.finishSending();
      }
    }

    final draftEmpty = !hasInputText.value && !hasFiles;
    final assigned = botState.assigned(bot);
    final canSend =
        botState.ready &&
        !sending.value &&
        !draftEmpty &&
        (!inInstructionMode || validationError == null);
    final claudeSources = inInstructionMode
        ? const <BotSource>[]
        : thread.targets.where((t) => t.isClaude).toList();
    final showVoice =
        !(settings?.hideVoiceInput ?? false) &&
        voice.isAvailable &&
        ((draftEmpty && !bot.busy) || voice.isRecording);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final frosted = FrostedComposer.of(context);
    FloatingComposerScope.maybeOf(context)
        ?.onCompletionVisibilityChanged(completionVisible.value);

    return LayoutBuilder(
      builder: (context, constraints) {
        final composerWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : screenWidth;
        final overlayWidth = (composerWidth - 16).clamp(0.0, screenWidth);

        return OverlayPortal(
          controller: mentionPortalController,
          overlayChildBuilder: (_) => Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: layerLink,
              targetAnchor: Alignment.topLeft,
              followerAnchor: Alignment.bottomLeft,
              offset: const Offset(8, 0),
              child: SizedBox(
                width: overlayWidth,
                child: TextFieldTapRegion(
                  child: FileMentionOverlay(
                    filteredPlugins: filteredSessions.value,
                    filteredFiles: [
                      for (final m in filteredFileMatches.value) m.path,
                    ],
                    matchIndices: [
                      for (final m in filteredFileMatches.value) m.matchIndices,
                    ],
                    isTruncated: inInstructionMode && fileListTruncated.value,
                    selectedIndex: selectedCompletionIndex.value,
                    onSelectPlugin: onSessionMentionSelected,
                    onSelect: onFileMentionSelected,
                    onDismiss: hideCompletion,
                  ),
                ),
              ),
            ),
          ),
          child: CompositedTransformTarget(
            link: layerLink,
            child: DesktopImageDropTarget(
              enabled: enabled && isDesktopPlatform,
              onImagesDropped: attachments.handleDroppedImages,
              child: Material(
                type: frosted ? MaterialType.transparency : MaterialType.canvas,
                color: frosted ? null : colors.surface,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    8,
                    frosted ? 8 : 4,
                    8,
                    (frosted ? MediaQuery.paddingOf(context).bottom : 0) + 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (validationError != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: BotErrorBanner(validationError),
                        )
                      else if (sendError.value != null && !botState.restoring)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: BotErrorBanner(sendError.value!),
                        ),
                      if (instruction != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _BotInstructionBar(
                            target: instruction,
                            thread: thread,
                            invalid: validationError != null,
                            onEdit: onEditTarget,
                            onClear: () {
                              sendError.value = null;
                              onClearTarget();
                            },
                          ),
                        )
                      else if (schedule != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _BotScheduleBar(
                            target: schedule,
                            thread: thread,
                            onEdit: onEditSchedule ?? () {},
                            onClear: () {
                              sendError.value = null;
                              onClearSchedule?.call();
                            },
                          ),
                        ),
                      if (!inInstructionMode && sharedId.value != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: InputChip(
                              label: Text(
                                '${thread.target(sharedId.value!)?.uniqueLabel ?? sharedId.value} → Codex · ${bot.name}',
                                overflow: TextOverflow.ellipsis,
                              ),
                              onDeleted: () {
                                draft.shared = null;
                                draft.messageId = null;
                                sharedId.value = null;
                              },
                            ),
                          ),
                        ),
                      if (bridge != null &&
                          chatMode &&
                          sharedId.value == null &&
                          (assistantChat || assigned.isEmpty))
                        _BotProjectActions(
                          bot: bot,
                          draft: draft,
                          assigned: assigned,
                          enabled: botState.ready && !sending.value,
                        ),
                      if (hasFiles)
                        IgnorePointer(
                          ignoring: sending.value,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (media.isNotEmpty)
                                AttachedMediaPreviewBar(
                                  files: media,
                                  onRemove: (i) =>
                                      draft.media.value = [...media]
                                        ..removeAt(i),
                                ),
                              if (images.isNotEmpty)
                                ComposerImagePreview(
                                  images: images,
                                  editableSketchIndices: sketches.keys.toSet(),
                                  onEditSketch: (i) =>
                                      attachments.openSketch(imageIndex: i),
                                  onAnnotateImage: attachments.annotate,
                                  onClearImage: attachments.clearAttachment,
                                ),
                            ],
                          ),
                        ),
                      _BotInputTextField(
                        attachments: enabled ? attachments : null,
                        shortcut:
                            settings?.imagePasteShortcut ??
                            ImagePasteShortcut.ctrlV,
                        controller: controller,
                        focusRequests: draft.focusRequests,
                        readOnly: sending.value,
                        inInstructionMode: inInstructionMode || inScheduleMode,
                        hasValidationError: validationError != null,
                        hintText: inInstructionMode
                            ? l.botInstructionHint
                            : switch (schedule) {
                                BotNewScheduleTarget() =>
                                  l.botScheduleCreateHint,
                                BotEditScheduleTarget() =>
                                  l.botScheduleEditHint,
                                null =>
                                  assigned.isEmpty
                                      ? l.botUnassignedHint
                                      : l.botAsk,
                              },
                        canSend: canSend,
                        onSend: send,
                        onIndent: indent,
                        onDedent: dedent,
                        onCompletionKeyEvent: (event) {
                          final result = handleCompletionKeyEvent(event);
                          if (result != KeyEventResult.ignored) return result;
                          return handleHistoryRecallKeyEvent(event);
                        },
                        onFocusChanged: (hasFocus) {
                          if (!hasFocus) hideCompletion();
                        },
                      ),
                      const SizedBox(height: 4),
                      IgnorePointer(
                        ignoring: sending.value,
                        child: TextFieldTapRegion(
                          child: _BotComposerToolbar(
                            attachButton: chatMode && thread.supportsChatFiles
                                ? ComposerAttachButton(
                                    hasAttachment: hasFiles,
                                    imageCount: images.length + media.length,
                                    onTap: !enabled
                                        ? null
                                        : direct
                                        ? attachments.pickImageFromGallery
                                        : attachments.showAttachOptions,
                                    onLongPress: enabled && direct
                                        ? attachments.showAttachOptions
                                        : null,
                                  )
                                : null,
                            inInstructionMode: inInstructionMode,
                            inputEmpty: controller.text.isEmpty,
                            bot: bot,
                            draftEmpty: draftEmpty,
                            canSend: canSend,
                            canDedent: canDedent.value,
                            isInMentionContext: isInMentionContext.value,
                            showHistory: promptHistory != null,
                            showVoice: showVoice,
                            isRecording: voice.isRecording,
                            claudeSources: claudeSources,
                            onTrigger: (trigger) {
                              _insertTrigger(controller, trigger);
                              draft.requestFocus();
                            },
                            onDedent: dedent,
                            onIndent: indent,
                            onMention: insertMention,
                            onShowPromptHistory: showPromptHistory,
                            onShareClaude: shareClaude,
                            onToggleVoice: voice.toggle,
                            onSend: send,
                            onInterrupt: !botState.ready
                                ? null
                                : () => botAction(context, () async {
                                    await cubit.send('interrupt', id: bot.id);
                                  }),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BotProjectActions extends StatelessWidget {
  const _BotProjectActions({
    required this.bot,
    required this.draft,
    required this.assigned,
    required this.enabled,
  });

  final BotProfile bot;
  final BotChatDraft draft;
  final List<BotProject> assigned;
  final bool enabled;

  Future<void> _share(BuildContext context) async {
    final cubit = context.read<BotCubit>();
    final ids = await showBotProjectPicker(
      context: context,
      forManagement: true,
      selectedIds: draft.projects.value.map((p) => p.id).toSet(),
    );
    if (!context.mounted || ids == null || !cubit.state.ready) return;
    draft.projects.value = cubit.state.projects
        .where((p) => ids.contains(p.id))
        .toList();
    draft.messageId = null;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final shared = draft.projects.value;
    if (bot.sozoroAssistant && shared.isNotEmpty) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: InputChip(
          key: const ValueKey('bot_shared_projects'),
          label: Text(
            '${l.botShareOnce} · ${shared.map((p) => p.name).join(', ')}',
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: enabled ? () => _share(context) : null,
          onDeleted: draft.sending.value
              ? null
              : () {
                  draft.projects.value = const [];
                  draft.messageId = null;
                },
        ),
      );
    }
    return Row(
      children: [
        Flexible(
          child: TextButton.icon(
            key: const ValueKey('bot_assign_projects'),
            icon: const Icon(Icons.folder_outlined, size: 16),
            label: Text(
              assigned.isEmpty
                  ? l.botAssignProjects
                  : assigned.map((p) => p.name).join(', '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: enabled
                ? () => editBot(context, existing: bot, selectProjects: true)
                : null,
          ),
        ),
        if (bot.sozoroAssistant)
          Flexible(
            child: TextButton.icon(
              key: const ValueKey('bot_share_projects'),
              icon: const Icon(Icons.create_new_folder_outlined, size: 16),
              label: Text(
                l.botShareOnce,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              style: TextButton.styleFrom(
                foregroundColor: botSecondaryText(context),
              ),
              onPressed: enabled ? () => _share(context) : null,
            ),
          ),
      ],
    );
  }
}

class _BotInstructionBar extends StatelessWidget {
  const _BotInstructionBar({
    required this.target,
    required this.thread,
    required this.invalid,
    required this.onEdit,
    required this.onClear,
  });

  final BotInstructionTarget target;
  final BotThread thread;
  final bool invalid;
  final VoidCallback onEdit;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = invalid ? colors.error : colors.primary;
    final logo = providerFromRaw(target.provider);

    final String summary;
    final bool showWorktreeBadge;
    switch (target) {
      case BotStartWorkerTarget(:final projectName, :final useWorktree):
        summary = '${l.botNewWorker} · $projectName';
        showWorktreeBadge = useWorktree;
      case BotSessionTarget(:final label, :final kind, :final targetId):
        final live = thread.target(targetId);
        final queue =
            live?.status == 'running' || live?.status == 'waiting_approval';
        final destination =
            !invalid &&
                live != null &&
                thread.targets.any(
                  (other) => other.id != live.id && other.label == live.label,
                )
            ? live.uniqueLabel
            : label;
        final actionLabel = kind == 'supplement'
            ? l.botSupplementTitle
            : (kind == 'send' && queue ? l.botQueue : l.botSend);
        summary = '$destination · $actionLabel';
        showWorktreeBadge = false;
    }

    return Material(
      key: const ValueKey('bot_instruction_bar'),
      color: accent.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: accent.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onEdit,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
                child: Row(
                  children: [
                    ProviderIcon(
                      logo,
                      color: providerStyleFor(context, logo).foreground,
                      size: 15,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: invalid ? colors.error : colors.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (showWorktreeBadge) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          l.worktree,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 6),
                    Icon(
                      Icons.edit_outlined,
                      size: 14,
                      color: botSecondaryText(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('bot_instruction_clear'),
            tooltip: l.cancel,
            onPressed: onClear,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.close_rounded,
              size: 17,
              color: botSecondaryText(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _BotScheduleBar extends StatelessWidget {
  const _BotScheduleBar({
    required this.target,
    required this.thread,
    required this.onEdit,
    required this.onClear,
  });

  final BotScheduleTarget target;
  final BotThread thread;
  final VoidCallback onEdit;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = colors.primary;

    final String summary = switch (target) {
      BotNewScheduleTarget() => l.botScheduleNew,
      BotEditScheduleTarget(:final scheduleId, :final name) =>
        '${l.botScheduleEditPrefix}: ${thread.schedule(scheduleId)?.spec.name ?? name}',
    };

    return Material(
      key: const ValueKey('bot_schedule_bar'),
      color: accent.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: accent.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onEdit,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
                child: Row(
                  children: [
                    Icon(Icons.event_repeat_rounded, size: 15, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.swap_horiz_rounded,
                      size: 15,
                      color: botSecondaryText(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('bot_schedule_clear'),
            tooltip: l.cancel,
            onPressed: onClear,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.close_rounded,
              size: 17,
              color: botSecondaryText(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _BotInputTextField extends StatelessWidget {
  final ComposerAttachments? attachments;
  final ImagePasteShortcut shortcut;
  const _BotInputTextField({
    required this.attachments,
    required this.shortcut,
    required this.controller,
    required this.focusRequests,
    required this.readOnly,
    required this.inInstructionMode,
    required this.hasValidationError,
    required this.hintText,
    required this.canSend,
    required this.onSend,
    required this.onIndent,
    required this.onDedent,
    required this.onCompletionKeyEvent,
    required this.onFocusChanged,
  });

  final TextEditingController controller;
  final Listenable focusRequests;
  final bool readOnly;
  final bool inInstructionMode;
  final bool hasValidationError;
  final String hintText;
  final bool canSend;
  final VoidCallback onSend;
  final VoidCallback onIndent;
  final VoidCallback onDedent;
  final KeyEventResult Function(KeyEvent event) onCompletionKeyEvent;
  final ValueChanged<bool> onFocusChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = hasValidationError
        ? colors.error.withValues(alpha: 0.7)
        : colors.primary.withValues(alpha: 0.6);
    final enabledBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide(
        color: inInstructionMode ? accent : colors.outlineVariant,
        width: inInstructionMode ? 1.2 : 0.8,
      ),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide(
        color: inInstructionMode
            ? accent
            : colors.primary.withValues(alpha: 0.55),
        width: 1.5,
      ),
    );

    return ComposerInputTextField(
      fieldKey: const ValueKey('bot_chat_input'),
      status: ProcessStatus.idle,
      focusRequests: focusRequests,
      controller: controller,
      readOnly: readOnly,
      maxLength: 12000,
      capitalization: TextCapitalization.sentences,
      hasInputText: canSend,
      onSend: onSend,
      onIndent: onIndent,
      onDedent: onDedent,
      onCompletionKeyEvent: onCompletionKeyEvent,
      onFocusChanged: onFocusChanged,
      imagePasteShortcut: shortcut,
      onPasteImage: isDesktopPlatform ? attachments?.tryPasteImage : null,
      onPasteImageFromContextMenu: attachments?.pasteFromClipboard,
      onNativePasteImage: attachments?.addNativePastedImage,
      hasImageInClipboard: attachments?.hasContextMenuClipboardImage,
      decoration: InputDecoration(
        hintText: hintText,
        counterText: '',
        filled: true,
        fillColor: FrostedComposer.fill(context, colors.surfaceContainerLow),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 10,
        ),
        hintStyle: TextStyle(color: botSecondaryText(context)),
        enabledBorder: enabledBorder,
        focusedBorder: focusedBorder,
      ),
    );
  }
}

class _BotComposerToolbar extends StatelessWidget {
  final Widget? attachButton;
  const _BotComposerToolbar({
    this.attachButton,
    required this.inInstructionMode,
    required this.inputEmpty,
    required this.onTrigger,
    required this.bot,
    required this.draftEmpty,
    required this.canSend,
    required this.canDedent,
    required this.isInMentionContext,
    required this.showHistory,
    required this.showVoice,
    required this.isRecording,
    required this.claudeSources,
    required this.onDedent,
    required this.onIndent,
    required this.onMention,
    required this.onShowPromptHistory,
    required this.onShareClaude,
    required this.onToggleVoice,
    required this.onSend,
    required this.onInterrupt,
  });

  final bool inInstructionMode;
  final bool inputEmpty;
  final ValueChanged<String> onTrigger;
  final BotProfile bot;
  final bool draftEmpty;
  final bool canSend;
  final bool canDedent;
  final bool isInMentionContext;
  final bool showHistory;
  final bool showVoice;
  final bool isRecording;
  final List<BotSource> claudeSources;
  final VoidCallback onDedent;
  final VoidCallback onIndent;
  final VoidCallback onMention;
  final VoidCallback onShowPromptHistory;
  final ValueChanged<String> onShareClaude;
  final VoidCallback onToggleVoice;
  final VoidCallback onSend;
  final VoidCallback? onInterrupt;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final actionStyle = IconButton.styleFrom(
      minimumSize: const Size.square(36),
      fixedSize: const Size.square(36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.padded,
    );

    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: inputEmpty
                      ? ComposerSlashCommandButton(
                          key: const ValueKey('bot_slash_button'),
                          onTap: () => onTrigger('/'),
                        )
                      : ComposerDedentButton(
                          key: const ValueKey('bot_dedent_button'),
                          onTap: onDedent,
                          enabled: canDedent,
                        ),
                ),
                const SizedBox(width: 4),
                ComposerIndentButton(
                  key: const ValueKey('bot_indent_button'),
                  onTap: onIndent,
                ),
                const SizedBox(width: 4),
                ComposerMentionButton(
                  key: const ValueKey('bot_mention_button'),
                  tooltip: inInstructionMode
                      ? l.botMentionFile
                      : l.botMentionSession,
                  onTap: onMention,
                  enabled: !isInMentionContext,
                ),
                const SizedBox(width: 4),
                ComposerSkillTriggerButton(
                  key: const ValueKey('bot_skill_button'),
                  spec: const ComposerSkillButton(
                    trigger: r'$',
                    target: ComposerSkillButtonTarget.skillOrApp,
                  ),
                  onTap: () => onTrigger(r'$'),
                ),
                if (attachButton != null) ...[
                  const SizedBox(width: 4),
                  attachButton!,
                ],
                if (showHistory) ...[
                  const SizedBox(width: 4),
                  ComposerHistoryButton(
                    key: const ValueKey('bot_prompt_history_button'),
                    onTap: onShowPromptHistory,
                  ),
                ],
                if (!inInstructionMode &&
                    bot.isCodex &&
                    claudeSources.isNotEmpty) ...[
                  const SizedBox(width: 2),
                  _BotShareClaudeMenu(
                    sources: claudeSources,
                    onSelect: onShareClaude,
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
        if (showVoice) ...[
          ComposerVoiceButton(
            key: const ValueKey('bot_voice_button'),
            isRecording: isRecording,
            onTap: onToggleVoice,
          ),
          const SizedBox(width: 6),
        ],
        if (!inInstructionMode && bot.busy && draftEmpty)
          IconButton.filledTonal(
            key: const ValueKey('bot_interrupt'),
            tooltip: l.stop,
            style: actionStyle.copyWith(
              backgroundColor: WidgetStatePropertyAll(
                colors.error.withValues(alpha: .12),
              ),
            ),
            icon: Icon(Icons.stop_rounded, color: colors.error),
            onPressed: onInterrupt,
          )
        else
          ComposerSendButton(
            buttonKey: const ValueKey('bot_send'),
            enabled: canSend,
            onSend: onSend,
          ),
      ],
    );
  }
}

class _BotShareClaudeMenu extends StatelessWidget {
  const _BotShareClaudeMenu({required this.sources, required this.onSelect});

  final List<BotSource> sources;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: [
        for (final source in sources)
          MenuItemButton(
            onPressed: () => onSelect(source.id),
            child: Text('Claude · ${source.uniqueLabel}'),
          ),
      ],
      builder: (context, controller, _) => PopScope(
        canPop: !controller.isOpen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && controller.isOpen) controller.close();
        },
        child: IconButton(
          key: const ValueKey('bot_share_claude'),
          tooltip: l.botClaudeShare,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints.tightFor(width: 36, height: 36),
          padding: EdgeInsets.zero,
          icon: Semantics(
            expanded: controller.isOpen,
            child: const Icon(Icons.link, size: 18),
          ),
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
        ),
      ),
    );
  }
}

class _BotPromptHistorySheetFrame extends StatelessWidget {
  const _BotPromptHistorySheetFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    final screen = media.size.height;
    final wanted = screen * 0.7 + inset;
    final available = screen - media.viewPadding.top - 16;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: wanted < available ? wanted : available,
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: inset),
        child: child,
      ),
    );
  }
}

void _insertTrigger(TextEditingController controller, String trigger) {
  final text = controller.text;
  final cursorPos = controller.selection.baseOffset;
  final pos = cursorPos < 0 ? text.length : cursorPos.clamp(0, text.length);
  final before = text.substring(0, pos);
  final after = text.substring(pos);
  final needSpace = before.isNotEmpty && !RegExp(r'\s$').hasMatch(before);
  final insertion = needSpace ? ' $trigger' : trigger;
  controller.value = TextEditingValue(
    text: '$before$insertion$after',
    selection: TextSelection.collapsed(offset: pos + insertion.length),
  );
}

void _replaceActiveTriggerQuery(
  TextEditingController controller, {
  required String trigger,
  required String replacement,
}) {
  final text = controller.text;
  final cursorPos = controller.selection.baseOffset;
  final pos = cursorPos < 0 ? text.length : cursorPos.clamp(0, text.length);
  final before = text.substring(0, pos);
  final triggerIndex = before.lastIndexOf(trigger);
  if (triggerIndex < 0) {
    _insertTrigger(controller, trigger);
    return;
  }
  final after = text.substring(pos);
  final nextText = '${before.substring(0, triggerIndex)}$replacement$after';
  final nextOffset = triggerIndex + replacement.length;
  controller.value = TextEditingValue(
    text: nextText,
    selection: TextSelection.collapsed(offset: nextOffset),
  );
}

void _setPortalVisibility(
  OverlayPortalController controller, {
  required bool visible,
}) {
  void update() {
    if (visible) {
      controller.show();
    } else {
      controller.hide();
    }
  }

  if (WidgetsBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks) {
    WidgetsBinding.instance.addPostFrameCallback((_) => update());
    return;
  }
  update();
}

bool _currentLineHasLeadingSpaces(TextEditingController controller) {
  final text = controller.text;
  if (text.isEmpty) return false;
  final cursorPos = controller.selection.baseOffset;
  if (cursorPos < 0 || cursorPos > text.length) return false;
  final beforeCursor = text.substring(0, cursorPos);
  final lineStart = beforeCursor.lastIndexOf('\n') + 1;
  final lineEnd = text.indexOf('\n', lineStart);
  final line = text.substring(lineStart, lineEnd < 0 ? text.length : lineEnd);
  return line.startsWith(' ');
}

void _applyIndent(
  TextEditingController controller,
  String spaces, {
  required bool isIndent,
}) {
  final text = controller.text;
  final selection = controller.selection;
  if (!selection.isValid) return;

  final selStart = selection.start.clamp(0, text.length);
  final selEnd = selection.end.clamp(0, text.length);
  final firstLineStart = text.substring(0, selStart).lastIndexOf('\n') + 1;
  final effectiveSelectionEnd =
      !selection.isCollapsed &&
          selEnd > selStart &&
          text.codeUnitAt(selEnd - 1) == 10
      ? selEnd - 1
      : selEnd;
  final lastLineEnd = text.indexOf('\n', effectiveSelectionEnd);
  var endPos = lastLineEnd < 0 ? text.length : lastLineEnd;
  endPos = _extendThroughListDescendants(text, endPos, isIndent: isIndent);

  final block = text.substring(firstLineStart, endPos);
  final lines = block.split('\n');
  final modifiedLines = <String>[];
  final offsetEdits = <_BotTextOffsetEdit>[];
  var charsSoFar = firstLineStart;

  for (final line in lines) {
    String newLine;
    if (isIndent) {
      newLine = '$spaces$line';
      offsetEdits.add(
        _BotTextOffsetEdit(
          start: charsSoFar,
          end: charsSoFar,
          replacementLength: spaces.length,
        ),
      );
    } else {
      var removeCount = 0;
      for (var j = 0; j < spaces.length && j < line.length; j++) {
        if (line[j] == ' ') {
          removeCount++;
        } else {
          break;
        }
      }
      newLine = line.substring(removeCount);
      if (removeCount > 0) {
        offsetEdits.add(
          _BotTextOffsetEdit(
            start: charsSoFar,
            end: charsSoFar + removeCount,
            replacementLength: 0,
          ),
        );
      }
    }
    modifiedLines.add(newLine);
    charsSoFar += line.length + 1;
  }

  final newBlock = modifiedLines.join('\n');
  final newText =
      text.substring(0, firstLineStart) + newBlock + text.substring(endPos);
  final newBaseOffset = _transformOffset(
    selection.baseOffset,
    offsetEdits,
  ).clamp(0, newText.length);
  final newExtentOffset = _transformOffset(
    selection.extentOffset,
    offsetEdits,
  ).clamp(0, newText.length);

  var nextValue = TextEditingValue(
    text: newText,
    selection: selection.isCollapsed
        ? TextSelection.collapsed(offset: newBaseOffset)
        : TextSelection(
            baseOffset: newBaseOffset,
            extentOffset: newExtentOffset,
            affinity: selection.affinity,
            isDirectional: selection.isDirectional,
          ),
  );
  if (newBlock != block) {
    nextValue = renumberOrderedListsInRange(
      nextValue,
      startOffset: firstLineStart,
      endOffset: firstLineStart + newBlock.length,
      fenceReferenceText: text,
    );
  }
  controller.value = nextValue;
}

int _extendThroughListDescendants(
  String text,
  int end, {
  required bool isIndent,
}) {
  if (end <= 0) return end;
  final lastLineStart = text.lastIndexOf('\n', end - 1) + 1;
  final parentIndent = _listIndent(text.substring(lastLineStart, end));
  if (parentIndent == null || (!isIndent && parentIndent == 0)) return end;

  var extendedEnd = end;
  while (extendedEnd < text.length) {
    final childStart = extendedEnd + 1;
    final childEnd = text.indexOf('\n', childStart);
    final resolvedEnd = childEnd < 0 ? text.length : childEnd;
    final childLine = text.substring(childStart, resolvedEnd);
    if (childLine.trim().isEmpty) break;
    final childIndent = _listIndent(childLine) ?? _leadingSpaceCount(childLine);
    if (childIndent <= parentIndent) break;
    extendedEnd = resolvedEnd;
  }
  return extendedEnd;
}

int? _listIndent(String line) {
  final match = RegExp(r'^( *)(?:\d+[.)]|[-*+])[ \t]+').firstMatch(line);
  return match?.group(1)!.length;
}

int _leadingSpaceCount(String line) {
  var count = 0;
  while (count < line.length && line.codeUnitAt(count) == 32) {
    count++;
  }
  return count;
}

int _transformOffset(int offset, List<_BotTextOffsetEdit> edits) {
  final descending = [...edits]..sort((a, b) => b.start.compareTo(a.start));
  var transformed = offset;
  for (final edit in descending) {
    if (edit.start == edit.end) {
      if (transformed >= edit.start) transformed += edit.replacementLength;
      continue;
    }
    if (transformed <= edit.start) continue;
    if (transformed >= edit.end) {
      transformed += edit.replacementLength - (edit.end - edit.start);
    } else {
      transformed = edit.start;
    }
  }
  return transformed;
}

class _BotTextOffsetEdit {
  const _BotTextOffsetEdit({
    required this.start,
    required this.end,
    required this.replacementLength,
  });

  final int start;
  final int end;
  final int replacementLength;
}
