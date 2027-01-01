import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

import '../../github/state/github_selection_state.dart';
import '../../github/widgets/github_selection_cards.dart';
import '../../media_feedback/media_feedback_scope.dart';
import '../../media_feedback/media_feedback_send.dart';
import '../../media_feedback/state/media_feedback_state.dart';
import '../../media_feedback/widgets/media_feedback_cards.dart';
import '../../../l10n/app_localizations.dart';
import '../../../utils/composer_tokens.dart';
import '../../../utils/skill_invocation.dart';
import '../../../models/image_paste_shortcut.dart';
import '../../../models/skill_trigger_style.dart';
import '../../../utils/command_completion_matcher.dart';
import '../../../utils/file_mention_matcher.dart';
import '../../../utils/session_mentions.dart';
import '../../../utils/ordered_list_editing.dart';
import '../../../utils/platform_helper.dart';
import '../../../hooks/use_list_auto_complete.dart';
import '../../../hooks/use_voice_input.dart';
import '../../../models/messages.dart';
import '../../../providers/bridge_cubits.dart';
import '../../../services/bridge_service.dart';
import '../../../services/prompt_history_service.dart';
import '../../../utils/diff_parser.dart';
import '../../../widgets/chat_input_bar.dart';
import '../../../widgets/file_mention_overlay.dart';
import '../../../widgets/slash_command_overlay.dart';
import '../../settings/state/settings_cubit.dart';
import '../../../services/desktop_image_drop_service.dart';
import '../../../services/completion_usage_store.dart';
import '../../../services/draft_service.dart';
import '../../../services/file_index_cache_service.dart';
import '../../../widgets/desktop_palette.dart';
import '../../prompt_history/prompt_history_recall.dart';
import '../../../utils/keyboard_shortcut_matchers.dart';
import '../../prompt_history/widgets/prompt_history_sheet.dart';
import '../../../widgets/slash_command_sheet.dart'
    show
        SlashCommand,
        SlashCommandCategory,
        fallbackCodexSlashCommands,
        fallbackSlashCommands;
import '../chat_file_uploads.dart';
import '../state/chat_session_cubit.dart';
import 'composer_attachments.dart';
import 'queued_input_panel.dart';
import 'floating_composer_layout.dart';
import 'session_file_list_scope.dart';
import '../../../widgets/app_toast.dart';

enum _CompletionOverlay { slash, dollar, file }

/// Manages the chat input bar together with slash-command and @-mention
/// overlays using [OverlayPortal].
///
/// [inputController] is managed by the parent widget to preserve text across
/// rebuilds (e.g., when approval bar appears/disappears).
/// Overlay controllers and voice input are managed via hooks.
class ChatInputWithOverlays extends HookWidget {
  final String sessionId;
  final SessionWorkspaceInfo? workspace;
  final ProcessStatus status;
  final VoidCallback onGoToLatest;
  final TextEditingController inputController;

  /// Diff selection to attach (set by parent when returning from GitScreen).
  final DiffSelection? initialDiffSelection;

  /// Called after the diff selection is consumed into local state.
  final VoidCallback? onDiffSelectionConsumed;

  /// Called when the diff selection is cleared (sent or manually removed).
  final VoidCallback? onDiffSelectionCleared;

  /// Opens the diff screen with current selection state.
  final void Function(DiffSelection? currentSelection)? onOpenGitScreen;

  /// Custom hint text for the input field (e.g. provider-specific).
  final String? hintText;

  /// When true, composing remains available but sending is disabled.
  final bool inputBlocked;

  const ChatInputWithOverlays({
    super.key,
    required this.sessionId,
    this.workspace,
    required this.status,
    required this.onGoToLatest,
    required this.inputController,
    this.initialDiffSelection,
    this.onDiffSelectionConsumed,
    this.onDiffSelectionCleared,
    this.onOpenGitScreen,
    this.hintText,
    this.inputBlocked = false,
  });

  @override
  Widget build(BuildContext context) {
    // Track if input has text (initialize from controller's current value)
    final hasInputText = useState(inputController.text.trim().isNotEmpty);
    final isSending = useState(false);
    final feedbackCubit = context.read<DraftService>().mediaFeedback;
    useStream(feedbackCubit.stream, initialData: feedbackCubit.state);
    final feedbackEntries = feedbackCubit.items(sessionId);
    final feedbackBinding = MediaFeedbackBinding(feedbackCubit, sessionId);
    final githubSelection = context.read<DraftService>().githubSelection;
    useStream(githubSelection.stream, initialData: githubSelection.state);
    final githubItems = githubSelection.items(sessionId);

    // Track if input is completely empty (for slash command button swap)
    final isInputEmpty = useState(inputController.text.isEmpty);
    final isInMentionContext = useState(false);

    // List auto-complete (Google Keep-style)
    useListAutoComplete(inputController);

    // Voice input
    final voice = useVoiceInput(inputController);

    final composerSettings = context
        .select<
          SettingsCubit,
          ({
            int indentSize,
            InputDelivery defaultInputDelivery,
            SkillTriggerStyle skillTriggerStyle,
            bool hideVoiceInput,
            bool openGalleryDirectly,
            ImagePasteShortcut imagePasteShortcut,
          })
        >(
          (cubit) => (
            indentSize: cubit.state.indentSize,
            defaultInputDelivery: cubit.state.defaultInputDelivery,
            skillTriggerStyle: cubit.state.skillTriggerStyle,
            hideVoiceInput: cubit.state.hideVoiceInput,
            openGalleryDirectly: cubit.state.openGalleryDirectly,
            imagePasteShortcut: cubit.state.imagePasteShortcut,
          ),
        );

    // Indent settings
    final indentSize = composerSettings.indentSize;
    final canDedent = useState(_currentLineHasLeadingSpaces(inputController));

    // OverlayPortal controllers
    final slashPortalController = useMemoized(() => OverlayPortalController());
    final dollarPortalController = useMemoized(() => OverlayPortalController());
    final filePortalController = useMemoized(() => OverlayPortalController());

    // LayerLink for CompositedTransformFollower positioning
    final layerLink = useMemoized(() => LayerLink());

    // Filtered overlay items
    final filteredSlash = useState<List<SlashCommand>>(const []);
    final filteredDollar = useState<List<SlashCommand>>(const []);
    final filteredPlugins = useState<List<SlashCommand>>(const []);
    final filteredFileMatches = useState<List<FileMentionMatch>>(const []);
    final activeCompletion = useState<_CompletionOverlay?>(null);
    final selectedCompletionIndex = useState(0);
    // Track text edits vs pure cursor/selection movement so clicking or
    // drag-selecting across existing `/skill`, `$skill`, or `@file` tokens does
    // not pop up completion overlays.
    final previousTextRef = useRef(inputController.text);
    final allowCompletionRef = useRef(false);
    final hadImeComposingEditRef = useRef(false);
    // Set by the skill button so the `/` it inserts lists skills only.
    final skillOnlySlashRef = useRef(false);

    // Let a floating composer keep room for the completion options.
    final composerScope = FloatingComposerScope.maybeOf(context);
    final completionVisible = activeCompletion.value != null;
    useEffect(() {
      composerScope?.onCompletionVisibilityChanged(completionVisible);
      return null;
    }, [composerScope, completionVisible]);

    // Image attachment state (multiple images)
    final attachedImages = useState<List<({Uint8List bytes, String mimeType})>>(
      [],
    );
    final attachedMediaFiles =
        useState<List<({Uint8List bytes, String mimeType, String name})>>([]);
    final attachedFiles = useState<List<ComposerFile>>([]);
    final fileUploads = useMemoized(
      () => ChatFileUploads(context.read<BridgeService>(), attachedFiles),
      [sessionId],
    );
    useEffect(() => fileUploads.dispose, [fileUploads]);
    final uploadProgress = useValueListenable(fileUploads.progress);
    final attachedSketchDocuments = useState<Map<int, String>>({});
    final activeSessionId = useRef(sessionId);
    activeSessionId.value = sessionId;
    final isSketchOpen = useRef(false);

    // Restore image draft on mount
    useEffect(() {
      final draftService = context.read<DraftService>();
      final imageDrafts = draftService.getImageDraft(sessionId);
      attachedImages.value = imageDrafts ?? [];
      attachedMediaFiles.value = [];
      attachedFiles.value = [];
      attachedSketchDocuments.value = draftService.getSketchDocuments(
        sessionId,
      );
      return null;
    }, [sessionId]);

    // Diff selection attachment state
    final attachedDiffSelection = useState<DiffSelection?>(null);

    // Put a prompt retracted by the stop button back into the composer.
    final retractCubit = context.read<ChatSessionCubit>();
    final retractDrafts = context.read<DraftService>();
    useEffect(() {
      final sub = retractCubit.retractedInputs.listen((prompt) {
        attachedFiles.value = [
          for (final file in prompt.files)
            if (!file.isExpired) (source: null, info: file),
          ...attachedFiles.value,
        ];
        final text = prompt.text;
        if (text.isEmpty) return;
        final current = inputController.text;
        final restored = current.trim().isEmpty ? text : '$text\n$current';
        inputController.value = TextEditingValue(
          text: restored,
          selection: TextSelection.collapsed(offset: text.length),
        );
        retractDrafts.saveDraft(activeSessionId.value, restored);
      });
      return sub.cancel;
    }, [retractCubit]);

    // Prompt history: the sheet (button or shortcut) and ↑ / ↓ recall.
    final historySheetOpen = useRef(false);
    final composerFocusRequests = useMemoized(() => ValueNotifier<int>(0));
    useEffect(() => composerFocusRequests.dispose, [composerFocusRequests]);
    final showPromptHistoryRef = useRef<VoidCallback?>(null);
    useEffect(() {
      final sub = retractCubit.promptHistoryRequests.listen((_) {
        if (context.mounted) showPromptHistoryRef.value?.call();
      });
      return sub.cancel;
    }, [retractCubit]);
    final historyProjectPath = context.select<ChatSessionCubit, String?>(
      (cubit) => cubit.state.projectPath,
    );
    final historyProjectId = workspace?.projectId;
    final historyRecall = useMemoized(
      () => PromptHistoryRecall(
        loadEntries: () async {
          final hasProject =
              historyProjectPath?.trim().isNotEmpty == true ||
              historyProjectId?.trim().isNotEmpty == true;
          if (!context.mounted) return const <String>[];
          // Read on use: the service is only needed once a key asks for it.
          final entries = await context.read<PromptHistoryService>().getPrompts(
            sort: PromptSortOrder.recency,
            filters: PromptHistoryFilters(currentProjectOnly: hasProject),
            currentProjectPath: historyProjectPath,
            currentProjectId: historyProjectId,
            limit: 200,
          );
          return [for (final entry in entries) entry.text];
        },
      ),
      [sessionId, historyProjectPath, historyProjectId],
    );

    // Consume initialDiffSelection from parent
    useEffect(() {
      if (initialDiffSelection != null && !initialDiffSelection!.isEmpty) {
        attachedDiffSelection.value = initialDiffSelection;
        onDiffSelectionConsumed?.call();
      }
      return null;
    }, [initialDiffSelection]);

    // Project files for @-mention
    final projectFiles = context.watch<FileListCubit>().state;
    final fileListTruncated = context.select<FileListMetaCubit?, bool>(
      (cubit) => cubit?.state.truncated ?? false,
    );
    final fileMentionSet = useMemoized(() => projectFiles.toSet(), [
      projectFiles,
    ]);
    final fileSearchRunner = useMemoized(FileMentionSearchRunner.new);
    useEffect(() => fileSearchRunner.dispose, [fileSearchRunner]);
    useEffect(() {
      fileSearchRunner.updatePaths(projectFiles);
      return null;
    }, [fileSearchRunner, projectFiles]);

    // Slash commands from cubit (select only slashCommands & media support so
    // streaming/tool/entry updates do not rebuild the composer subtree).
    final chatCubit = context.read<ChatSessionCubit>();
    final isCodex = chatCubit.isCodex;
    final isAcp = chatCubit.isAcp;
    final canAttachMedia = context.select<ChatSessionCubit, bool>(
      (cubit) => cubit.supportsMediaAttachments,
    );
    final canAttachFiles = context.select<ChatSessionCubit, bool>(
      (cubit) => cubit.supportsFileAttachments,
    );
    // Steer/queue choice is only meaningful while a turn is running and the
    // Bridge understands per-message delivery.
    final busyDelivery =
        chatCubit.supportsInputDeliveryChoice &&
            status != ProcessStatus.idle &&
            status != ProcessStatus.starting
        ? composerSettings.defaultInputDelivery
        : null;
    final completionItems = context
        .select<ChatSessionCubit, List<SlashCommand>>(
          (cubit) => cubit.state.slashCommands,
        );
    final commands = useMemoized(() {
      final sessionSlashCommands = completionItems
          .where((c) => c.command.startsWith('/'))
          .toList();
      // ACP CLIs report their own commands; the Claude built-ins do not apply.
      final fallbackCommands = isCodex
          ? fallbackCodexSlashCommands
          : isAcp
          ? const <SlashCommand>[]
          : fallbackSlashCommands;
      return List<SlashCommand>.unmodifiable([
        ...fallbackCommands,
        ...sessionSlashCommands.where(
          (item) => !fallbackCommands.any(
            (fallback) => fallback.command == item.command,
          ),
        ),
      ]);
    }, [completionItems, isCodex, isAcp]);
    final provider = chatCubit.effectiveProvider;
    final skillTriggerStyle = composerSettings.skillTriggerStyle;
    // Codex always needs `$` for apps; Claude only when skills may be typed
    // with `$` (converted back to `/` on send). ACP CLIs have no `$` form.
    final dollarEnabled =
        isCodex || (!isAcp && skillTriggerStyle != SkillTriggerStyle.slash);
    final dollarEntities = useMemoized(() {
      if (isCodex) {
        return List<SlashCommand>.unmodifiable(
          completionItems.where((c) => c.command.startsWith(r'$')),
        );
      }
      if (!dollarEnabled) return const <SlashCommand>[];
      return List<SlashCommand>.unmodifiable([
        for (final command in commands)
          if (isClaudeSkillCommand(command)) _dollarAlias(command),
      ]);
    }, [completionItems, commands, isCodex, dollarEnabled]);
    final pluginEntities = useMemoized(
      () => List<SlashCommand>.unmodifiable(
        completionItems.where((c) => c.category == SlashCommandCategory.plugin),
      ),
      [completionItems],
    );
    // Other running sessions, when the Bridge lets agents message each
    // other (only those of this project on a Bridge that limits it to one).
    // Shown above plugins and files after `@`.
    // Always subscribe to ActiveSessionsCubit so reconnecting / receiving the
    // first `session_list` with `session_messaging_v1` immediately updates
    // candidates, while still rebuilding only when a name or its agent changes.
    final sessionMentionsKey = context.select<ActiveSessionsCubit?, String>(
      (cubit) => chatCubit.supportsSessionMessaging
          ? sessionMentionCandidates(
                  sessions: cubit?.state ?? const <SessionInfo>[],
                  currentSessionId: sessionId,
                  currentProjectPath: historyProjectPath,
                  currentWorkspace: workspace,
                  anyProject: chatCubit.supportsSessionMessagingAnyProject,
                )
                .map((c) => '${c.command}\u0002${c.sessionProvider?.value}')
                .join('\u0001')
          : '',
    );
    final sessionMentions = useMemoized(
      () => sessionMentionsKey.isEmpty
          ? const <SlashCommand>[]
          : List<SlashCommand>.unmodifiable(
              sessionMentionCandidates(
                sessions:
                    context.read<ActiveSessionsCubit?>()?.state ??
                    const <SessionInfo>[],
                currentSessionId: sessionId,
                currentProjectPath: historyProjectPath,
                currentWorkspace: workspace,
                anyProject: chatCubit.supportsSessionMessagingAnyProject,
              ),
            ),
      [
        sessionMentionsKey,
        sessionId,
        historyProjectPath,
        workspace,
        chatCubit.supportsSessionMessagingAnyProject,
      ],
    );
    final composerTokenConfig = useMemoized(
      () => ComposerTokenConfig(
        provider: provider,
        dollarTrigger: dollarEnabled,
        slashCommands: commands.map((c) => c.command).toSet(),
        skillTokens: dollarEntities
            .where((c) => c.category == SlashCommandCategory.skill)
            .map((c) => c.command)
            .toSet(),
        appTokens: dollarEntities
            .where((c) => c.category == SlashCommandCategory.app)
            .map((c) => c.command)
            .toSet(),
        pluginTokens: pluginEntities.map((c) => c.command).toSet(),
        fileMentions: fileMentionSet,
        sessionMentions: sessionMentionProviders(sessionMentions),
      ),
      [
        provider,
        dollarEnabled,
        commands,
        dollarEntities,
        pluginEntities,
        fileMentionSet,
        sessionMentions,
      ],
    );
    final composerTokenPalette = ComposerTokenPalette.fromTheme(
      Theme.of(context),
    );

    if (inputController case final ComposerTextEditingController controller) {
      controller.updateTokenState(
        config: composerTokenConfig,
        palette: composerTokenPalette,
      );
    }

    void showCompletion(
      _CompletionOverlay overlay,
      int itemCount,
      OverlayPortalController controller,
    ) {
      if (itemCount <= 0) {
        _setPortalVisibility(controller, visible: false);
        if (activeCompletion.value == overlay) {
          activeCompletion.value = null;
          selectedCompletionIndex.value = 0;
        }
        return;
      }
      activeCompletion.value = overlay;
      selectedCompletionIndex.value = 0;
      _setPortalVisibility(controller, visible: true);
    }

    void hideCompletion(
      _CompletionOverlay overlay,
      OverlayPortalController controller,
    ) {
      _setPortalVisibility(controller, visible: false);
      if (activeCompletion.value == overlay) {
        activeCompletion.value = null;
        selectedCompletionIndex.value = 0;
      }
    }

    void hideAllCompletions() {
      allowCompletionRef.value = false;
      fileSearchRunner.cancelPending();
      _setPortalVisibility(slashPortalController, visible: false);
      _setPortalVisibility(dollarPortalController, visible: false);
      _setPortalVisibility(filePortalController, visible: false);
      activeCompletion.value = null;
      selectedCompletionIndex.value = 0;
    }

    // Input change listener
    useEffect(
      () {
        var effectActive = true;

        void onChange() {
          final value = inputController.value;
          final text = value.text;
          final selection = value.selection;
          final rawTextChanged = text != previousTextRef.value;
          previousTextRef.value = text;

          final trimHasText = text.trim().isNotEmpty;
          if (trimHasText != hasInputText.value) {
            hasInputText.value = trimHasText;
          }
          final empty = text.isEmpty;
          if (empty != isInputEmpty.value) {
            isInputEmpty.value = empty;
          }
          // Sending clears the text without a selection, which returns early
          // below; drop the skill button's filter here so it cannot linger.
          if (empty) {
            skillOnlySlashRef.value = false;
            hadImeComposingEditRef.value = false;
          }

          final isImeComposing =
              value.composing.isValid && !value.composing.isCollapsed;
          if (!isImeComposing) {
            final nextCanDedent = _currentLineHasLeadingSpaces(inputController);
            if (nextCanDedent != canDedent.value) {
              canDedent.value = nextCanDedent;
            }
          }

          // Remember suppressed edits until the first eligible evaluation,
          // even if the IME commits without changing the text.
          if (isImeComposing && rawTextChanged) {
            hadImeComposingEditRef.value = true;
          }

          // Never keep or open completions while the user has a range
          // selection (e.g. partial copy/paste across `/skill` or `@file`).
          if (!selection.isValid || !selection.isCollapsed) {
            if (!isImeComposing) hadImeComposingEditRef.value = false;
            if (isInMentionContext.value) {
              isInMentionContext.value = false;
            }
            hideAllCompletions();
            return;
          }

          final cursorPos = selection.baseOffset;
          final slashQuery = _extractTriggerQuery(
            text,
            cursorPos,
            trigger: '/',
          );
          // The skill button's filter lasts until its `/` query closes.
          if (slashQuery == null) skillOnlySlashRef.value = false;
          final dollarQuery = slashQuery == null && dollarEnabled
              ? _extractTriggerQuery(text, cursorPos, trigger: r'$')
              : null;
          final mentionQuery = slashQuery == null && dollarQuery == null
              ? extractFileMentionQuery(text, cursorPos)
              : null;

          // Android keyboards may compose an English word after a committed
          // trigger. Keep conversion and mid-composition edits out of search.
          if (isImeComposing) {
            final query = slashQuery ?? dollarQuery ?? mentionQuery;
            if (value.composing.end != cursorPos ||
                query == null ||
                cursorPos - query.length - 1 >= value.composing.start ||
                !RegExp(r'^[\x21-\x7E]+$').hasMatch(query)) {
              hideAllCompletions();
              return;
            }
          }

          final textChanged = rawTextChanged || hadImeComposingEditRef.value;
          hadImeComposingEditRef.value = false;

          // Keep @-mention button state accurate even during cursor movement.
          final inMention = mentionQuery != null;
          if (inMention != isInMentionContext.value) {
            isInMentionContext.value = inMention;
          }

          if (textChanged) {
            allowCompletionRef.value =
                slashQuery != null ||
                dollarQuery != null ||
                mentionQuery != null;
          } else if (!allowCompletionRef.value &&
              activeCompletion.value == null) {
            return;
          }

          if (slashQuery != null) {
            fileSearchRunner.cancelPending();
            final query = '/${slashQuery.toLowerCase()}';
            // Before the session reports its skills, keep the full list so
            // the button still opens something.
            final skillCommands = skillOnlySlashRef.value
                ? commands.where(isClaudeSkillCommand).toList()
                : const <SlashCommand>[];
            final filtered = rankCommandCompletions(
              skillCommands.isEmpty ? commands : skillCommands,
              query,
              (command) => command.command,
              usageOf: CompletionUsageStore.instance?.usageOf,
            );
            if (filtered.isNotEmpty) {
              filteredSlash.value = filtered;
              showCompletion(
                _CompletionOverlay.slash,
                filtered.length,
                slashPortalController,
              );
            } else {
              hideCompletion(_CompletionOverlay.slash, slashPortalController);
            }
            hideCompletion(_CompletionOverlay.dollar, dollarPortalController);
            hideCompletion(_CompletionOverlay.file, filePortalController);
          } else if (dollarQuery != null) {
            fileSearchRunner.cancelPending();
            hideCompletion(_CompletionOverlay.slash, slashPortalController);
            final q = '${r'$'}${dollarQuery.toLowerCase()}';
            final filtered = rankCommandCompletions(
              dollarEntities,
              q,
              (command) => command.command,
              usageOf: CompletionUsageStore.instance?.usageOf,
            );
            if (filtered.isNotEmpty) {
              filteredDollar.value = filtered;
              showCompletion(
                _CompletionOverlay.dollar,
                filtered.length,
                dollarPortalController,
              );
            } else {
              hideCompletion(_CompletionOverlay.dollar, dollarPortalController);
            }
            hideCompletion(_CompletionOverlay.file, filePortalController);
          } else if (mentionQuery != null) {
            hideCompletion(_CompletionOverlay.slash, slashPortalController);
            hideCompletion(_CompletionOverlay.dollar, dollarPortalController);
            if (projectFiles.isEmpty &&
                pluginEntities.isEmpty &&
                sessionMentions.isEmpty) {
              // Keep allowCompletionRef armed while waiting for async
              // projectFiles / sessionMentions so the overlay opens as soon as
              // candidates arrive.
              fileSearchRunner.cancelPending();
              filteredPlugins.value = const [];
              filteredFileMatches.value = const [];
              hideCompletion(_CompletionOverlay.file, filePortalController);
            } else {
              final q = mentionQuery.toLowerCase();
              final filteredPluginItems = [
                ...filterSessionMentions(sessionMentions, q),
                ...rankCommandCompletions(
                  pluginEntities,
                  '@$q',
                  (command) => command.command,
                  usageOf: CompletionUsageStore.instance?.usageOf,
                ),
              ];
              if (projectFiles.isEmpty) {
                fileSearchRunner.cancelPending();
                filteredFileMatches.value = const [];
                if (filteredPluginItems.isNotEmpty) {
                  filteredPlugins.value = filteredPluginItems;
                  showCompletion(
                    _CompletionOverlay.file,
                    filteredPluginItems.length,
                    filePortalController,
                  );
                } else {
                  filteredPlugins.value = const [];
                  hideCompletion(_CompletionOverlay.file, filePortalController);
                }
              } else {
                final cache = context.read<FileIndexCacheService?>();
                final bridge = context.read<BridgeService?>();
                final bridgeId = bridge?.currentBridgeCacheId;
                final frecencyScores =
                    cache != null &&
                        bridgeId != null &&
                        historyProjectPath != null &&
                        historyProjectPath.isNotEmpty
                    ? cache.getFrecencyScoresSync(bridgeId, historyProjectPath)
                    : const <String, double>{};
                fileSearchRunner.search(
                  query: mentionQuery,
                  frecencyScores: frecencyScores,
                  limit: 15,
                  onResults: (matches) {
                    if (!effectActive || !context.mounted) return;
                    if (filteredPluginItems.isNotEmpty || matches.isNotEmpty) {
                      filteredPlugins.value = filteredPluginItems;
                      filteredFileMatches.value = matches;
                      showCompletion(
                        _CompletionOverlay.file,
                        filteredPluginItems.length + matches.length,
                        filePortalController,
                      );
                    } else {
                      filteredPlugins.value = const [];
                      filteredFileMatches.value = const [];
                      hideCompletion(
                        _CompletionOverlay.file,
                        filePortalController,
                      );
                    }
                  },
                );
              }
            }
          } else {
            fileSearchRunner.cancelPending();
            filteredPlugins.value = const [];
            filteredFileMatches.value = const [];
            hideAllCompletions();
          }
        }

        inputController.addListener(onChange);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (effectActive && context.mounted) onChange();
        });
        return () {
          effectActive = false;
          inputController.removeListener(onChange);
        };
      },
      [
        commands,
        dollarEntities,
        pluginEntities,
        isCodex,
        dollarEnabled,
        projectFiles,
        inputController,
        sessionMentions,
        fileSearchRunner,
        historyProjectPath,
      ],
    );

    void indent() {
      final spaces = ' ' * indentSize;
      _applyIndent(inputController, spaces, isIndent: true);
      canDedent.value = _currentLineHasLeadingSpaces(inputController);
    }

    void dedent() {
      final spaces = ' ' * indentSize;
      _applyIndent(inputController, spaces, isIndent: false);
      canDedent.value = _currentLineHasLeadingSpaces(inputController);
    }

    void insertSlashPrefix() {
      // One update: setting the text first would notify with no cursor, and
      // the listener would close completion before the cursor arrives.
      inputController.value = const TextEditingValue(
        text: '/',
        selection: TextSelection.collapsed(offset: 1),
      );
    }

    void insertMention() {
      _insertTrigger(inputController, '@');
    }

    // Codex completes skills and apps with `$`. Claude follows the trigger
    // chosen in settings, and ACP CLIs only have `/`.
    final skillButton = isCodex
        ? const ComposerSkillButton(
            trigger: r'$',
            target: ComposerSkillButtonTarget.skillOrApp,
          )
        : isAcp
        ? const ComposerSkillButton(
            trigger: '/',
            target: ComposerSkillButtonTarget.commandOrSkill,
          )
        : ComposerSkillButton(
            trigger: composerSkillTrigger(provider, skillTriggerStyle),
            target: ComposerSkillButtonTarget.skill,
          );

    void insertSkillTrigger() {
      // ACP CLIs report commands and skills as one untyped list.
      skillOnlySlashRef.value = skillButton.trigger == '/' && !isAcp;
      _insertTrigger(inputController, skillButton.trigger);
    }

    // Callbacks
    /// Skills are inserted with the trigger the user chose in settings; the
    /// cubit converts them to the agent's native form when sending.
    String? skillInsertText(SlashCommand command) {
      // Commands of ACP CLIs are inserted exactly as reported.
      if (isAcp) return null;
      final isSkill = isCodex
          ? command.skillInfo != null
          : command.command.startsWith(r'$') || isClaudeSkillCommand(command);
      if (!isSkill) return null;
      final name = command.command.substring(1);
      return '${composerSkillTrigger(provider, skillTriggerStyle)}$name ';
    }

    void onSlashCommandSelected(SlashCommand command) {
      CompletionUsageStore.instance?.record(command);
      hideCompletion(_CompletionOverlay.slash, slashPortalController);
      _replaceActiveTriggerQuery(
        inputController,
        trigger: '/',
        replacement: skillInsertText(command) ?? command.insertText,
      );
    }

    void onDollarEntitySelected(SlashCommand command) {
      CompletionUsageStore.instance?.record(command);
      hideCompletion(_CompletionOverlay.dollar, dollarPortalController);
      _replaceActiveTriggerQuery(
        inputController,
        trigger: r'$',
        replacement: skillInsertText(command) ?? '${command.command} ',
      );
    }

    void onPluginMentionSelected(SlashCommand command) {
      CompletionUsageStore.instance?.record(command);
      hideCompletion(_CompletionOverlay.file, filePortalController);
      _replaceActiveTriggerQuery(
        inputController,
        trigger: '@',
        replacement: '${command.command} ',
      );
    }

    void onFileMentionSelected(String filePath) {
      hideCompletion(_CompletionOverlay.file, filePortalController);
      fileSearchRunner.cancelPending();
      final cache = context.read<FileIndexCacheService?>();
      final bridge = context.read<BridgeService?>();
      final bridgeId = bridge?.currentBridgeCacheId;
      if (cache != null &&
          bridgeId != null &&
          historyProjectPath != null &&
          historyProjectPath.isNotEmpty) {
        unawaited(cache.recordMention(bridgeId, historyProjectPath, filePath));
      }
      _replaceActiveTriggerQuery(
        inputController,
        trigger: '@',
        replacement: '@$filePath ',
      );
    }

    int activeCompletionCount() {
      return switch (activeCompletion.value) {
        _CompletionOverlay.slash => filteredSlash.value.length,
        _CompletionOverlay.dollar => filteredDollar.value.length,
        _CompletionOverlay.file =>
          filteredPlugins.value.length + filteredFileMatches.value.length,
        null => 0,
      };
    }

    int boundedCompletionIndex(int count) {
      if (count <= 0) return 0;
      return selectedCompletionIndex.value.clamp(0, count - 1).toInt();
    }

    void moveCompletionSelection(int delta) {
      final count = activeCompletionCount();
      if (count <= 0) return;
      final current = boundedCompletionIndex(count);
      selectedCompletionIndex.value = (current + delta + count) % count;
    }

    void moveCompletionSelectionToStart() {
      if (activeCompletionCount() <= 0) return;
      selectedCompletionIndex.value = 0;
    }

    void moveCompletionSelectionToEnd() {
      final count = activeCompletionCount();
      if (count <= 0) return;
      selectedCompletionIndex.value = count - 1;
    }

    bool selectActiveCompletion() {
      final active = activeCompletion.value;
      if (active == null) return false;
      final count = activeCompletionCount();
      if (count <= 0) {
        hideAllCompletions();
        return false;
      }
      final index = boundedCompletionIndex(count);
      switch (active) {
        case _CompletionOverlay.slash:
          onSlashCommandSelected(filteredSlash.value[index]);
        case _CompletionOverlay.dollar:
          onDollarEntitySelected(filteredDollar.value[index]);
        case _CompletionOverlay.file:
          final pluginCount = filteredPlugins.value.length;
          if (index < pluginCount) {
            onPluginMentionSelected(filteredPlugins.value[index]);
          } else {
            onFileMentionSelected(
              filteredFileMatches.value[index - pluginCount].path,
            );
          }
      }
      return true;
    }

    KeyEventResult handleCompletionKeyEvent(KeyEvent event) {
      if (activeCompletion.value == null) return KeyEventResult.ignored;
      if (!inputController.selection.isValid ||
          !inputController.selection.isCollapsed) {
        hideAllCompletions();
        return KeyEventResult.ignored;
      }
      final key = event.logicalKey;
      final hardware = HardwareKeyboard.instance;
      if (_isCompletionNextShortcut(event)) {
        moveCompletionSelection(1);
        return KeyEventResult.handled;
      }
      if (_isCompletionPreviousShortcut(event)) {
        moveCompletionSelection(-1);
        return KeyEventResult.handled;
      }
      if (_isCompletionStartShortcut(event)) {
        moveCompletionSelectionToStart();
        return KeyEventResult.handled;
      }
      if (_isCompletionEndShortcut(event)) {
        moveCompletionSelectionToEnd();
        return KeyEventResult.handled;
      }
      final hasArrowModifier =
          hardware.isShiftPressed ||
          hardware.isMetaPressed ||
          hardware.isAltPressed ||
          hardware.isControlPressed;
      if (!hasArrowModifier && key == LogicalKeyboardKey.arrowDown) {
        moveCompletionSelection(1);
        return KeyEventResult.handled;
      }
      if (!hasArrowModifier && key == LogicalKeyboardKey.arrowUp) {
        moveCompletionSelection(-1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.tab ||
          (key == LogicalKeyboardKey.enter && !hardware.isShiftPressed)) {
        selectActiveCompletion();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        hideAllCompletions();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    void saveAttachments() {
      context.read<DraftService>().saveImageDraft(
        sessionId,
        attachedImages.value,
        sketchDocuments: attachedSketchDocuments.value,
      );
    }

    final attachments = ComposerAttachments(
      context: context,
      attachedImages: attachedImages,
      attachedMediaFiles: attachedMediaFiles,
      attachedSketchDocuments: attachedSketchDocuments,
      isSketchOpen: isSketchOpen,
      hideAllCompletions: hideAllCompletions,
      saveAttachments: saveAttachments,
      isActive: () => activeSessionId.value == sessionId,
      canAttachMedia: canAttachMedia,
      attachedFiles: canAttachFiles ? attachedFiles : null,
    );

    Future<void> sendMessage({InputDelivery? delivery}) async {
      if (inputBlocked || status == ProcessStatus.starting || isSending.value) {
        return;
      }
      final inputSnapshot = inputController.text;
      final text = inputSnapshot.trim();
      if (text.isEmpty &&
          attachedImages.value.isEmpty &&
          attachedMediaFiles.value.isEmpty &&
          attachedFiles.value.isEmpty &&
          attachedDiffSelection.value == null &&
          feedbackEntries.isEmpty &&
          githubItems.isEmpty) {
        return;
      }
      HapticFeedback.lightImpact();
      isSending.value = true;

      final cubit = context.read<ChatSessionCubit>();
      final draftService = context.read<DraftService>();
      final images = List.of(attachedImages.value);
      final mediaFiles = List.of(attachedMediaFiles.value);
      final imageDraftRevision = draftService.imageDraftRevision(sessionId);
      final selection = attachedDiffSelection.value;

      // Build final message text with the requested diff prepended.
      final feedbackSnapshot = List<MediaFeedback>.of(feedbackEntries);
      // A command the app handles itself (Codex `/goal ...`) is passed through
      // as typed; the selection stays for the next real message.
      final githubSnapshot =
          cubit.handlesLocally(text, hasImages: images.isNotEmpty)
          ? const <GitHubSelectedItem>[]
          : List<GitHubSelectedItem>.of(githubItems);
      // The URLs follow the user's text, so a skill trigger typed first stays
      // ahead of them. An attached diff is still prepended before the text
      // below, as it was before selections existed.
      var finalText = appendGitHubSelection(text, githubSnapshot);
      if (selection != null) {
        if (selection.diffText.isNotEmpty) {
          final prefix = '```diff\n${selection.diffText}\n```';
          finalText = finalText.isEmpty ? prefix : '$prefix\n\n$finalText';
        }
      }

      try {
        final ({List<FeedbackImage> images, Map<String, int> indices}) prepared;
        final bridge = context.read<BridgeService>();
        if (feedbackSnapshot.any((entry) {
          final media = entry.media;
          final latest = media.projectPath == null || media.path == null
              ? null
              : bridge.fileModificationTimesForProject(
                  media.projectPath!,
                )[media.path];
          return media.modifiedAt != null &&
              latest != null &&
              media.modifiedAt != latest;
        })) {
          AppToast.of(context)
              .show(AppLocalizations.of(context).mediaFeedbackSourceChanged);
          return;
        }
        try {
          prepared = await feedbackImages(feedbackSnapshot, images);
        } catch (_) {
          if (context.mounted) {
            AppToast.of(context)
                .show(AppLocalizations.of(context).mediaFeedbackSendError);
          }
          return;
        }
        // A preview may finish loading after the originating session was closed.
        if (!context.mounted || activeSessionId.value != sessionId) return;
        // A command the app handles itself leaves the files where they are.
        final sendsFiles =
            attachedFiles.value.isNotEmpty &&
            !cubit.handlesLocally(text, hasImages: images.isNotEmpty);
        var files = const <MediaAttachmentSummary>[];
        if (sendsFiles) {
          try {
            files = await fileUploads.upload(sessionId);
          } on FileUploadException catch (error) {
            if (context.mounted && error.code != 'cancelled') {
              AppToast.of(context).show(
                chatFileUploadError(AppLocalizations.of(context), error.code),
              );
            }
            return;
          }
          if (!context.mounted || activeSessionId.value != sessionId) return;
        }
        finalText = appendMediaFeedback(
          finalText,
          feedbackSnapshot,
          attachmentIndices: prepared.indices,
        );
        final messageToSend =
            finalText.isEmpty && !bridge.supportsInputWithoutText
            ? (prepared.images.isNotEmpty
                  ? 'What is in this image?'
                  : 'Please check the attached file.')
            : finalText;
        final accepted = await cubit.sendMessage(
          messageToSend,
          images: prepared.images.isEmpty ? null : prepared.images,
          attachments: mediaFiles.isEmpty ? null : mediaFiles,
          files: files,
          mentionablePaths: projectFiles,
          delivery: delivery ?? busyDelivery,
        );
        if (!accepted) return;
        feedbackCubit.removeSent(sessionId, feedbackSnapshot);
        githubSelection.removeSent(sessionId, githubSnapshot);
        if (!context.mounted) {
          if (draftService.getDraft(sessionId) == inputSnapshot) {
            draftService.deleteDraft(sessionId);
          }
          draftService.removeSentImagesFromDraft(
            sessionId,
            images,
            expectedRevision: imageDraftRevision,
          );
          return;
        }

        if (inputController.text == inputSnapshot) {
          inputController.clear();
          draftService.deleteDraft(sessionId);
        }

        if (images.isNotEmpty) {
          final currentImages = attachedImages.value;
          final currentSketchDocuments = attachedSketchDocuments.value;
          final remainingImages = <({Uint8List bytes, String mimeType})>[];
          final remainingSketchDocuments = <int, String>{};
          for (var index = 0; index < currentImages.length; index++) {
            final image = currentImages[index];
            if (images.any((sent) => identical(sent.bytes, image.bytes))) {
              continue;
            }
            final nextIndex = remainingImages.length;
            remainingImages.add(image);
            final sketchDocument = currentSketchDocuments[index];
            if (sketchDocument != null) {
              remainingSketchDocuments[nextIndex] = sketchDocument;
            }
          }
          attachedImages.value = remainingImages;
          attachedSketchDocuments.value = remainingSketchDocuments;
          saveAttachments();
        }

        if (mediaFiles.isNotEmpty) {
          attachedMediaFiles.value = attachedMediaFiles.value
              .where(
                (item) => !mediaFiles.any(
                  (sent) => identical(sent.bytes, item.bytes),
                ),
              )
              .toList();
        }

        if (files.isNotEmpty) {
          final sent = {for (final file in files) file.id};
          attachedFiles.value = [
            for (final file in attachedFiles.value)
              if (!sent.contains(file.info.id)) file,
          ];
        }

        if (selection != null &&
            identical(attachedDiffSelection.value, selection)) {
          attachedDiffSelection.value = null;
          onDiffSelectionCleared?.call();
        }

        onGoToLatest();

        // Record only what the user typed: attached Issue / PR URLs, diffs and
        // media feedback belong to this message, not to a reusable prompt.
        if (text.isNotEmpty) {
          final projectPath = cubit.state.projectPath ?? '';
          context.read<PromptHistoryService>().recordPrompt(
            text,
            projectPath: projectPath,
            workspace: workspace,
            bridgeService: context.read<BridgeService>(),
            sessionId: sessionId,
          );
        }
      } finally {
        if (context.mounted) isSending.value = false;
      }
    }

    void clearDiffSelection() {
      attachedDiffSelection.value = null;
      onDiffSelectionCleared?.call();
    }

    void stopSession() {
      HapticFeedback.mediumImpact();
      context.read<ChatSessionCubit>().stop();
    }

    void interruptSession() {
      HapticFeedback.mediumImpact();
      // Like Claude Code's Esc: with an empty composer, an interrupted prompt
      // the agent has not answered yet comes back here for editing.
      final composerEmpty =
          inputController.text.trim().isEmpty &&
          attachedImages.value.isEmpty &&
          attachedMediaFiles.value.isEmpty &&
          attachedDiffSelection.value == null;
      context.read<ChatSessionCubit>().interrupt(
        retract: composerEmpty,
        target: InterruptTarget.turn,
      );
    }

    void showPromptHistory() {
      // The shortcut toggles: a second press closes the open sheet.
      if (historySheetOpen.value) {
        Navigator.of(context).maybePop();
        return;
      }
      final service = context.read<PromptHistoryService>();
      final bridge = context.read<BridgeService>();
      final projectPath = context.read<ChatSessionCubit>().state.projectPath;
      historySheetOpen.value = true;
      Widget history({required bool palette}) => PromptHistorySheet(
        service: service,
        bridgeService: bridge,
        palette: palette,
        currentProjectPath: projectPath,
        currentProjectId: workspace?.projectId,
        currentBridgeId:
            bridge.promptHistoryBridgeId ??
            service.bridgeIdForUrl(bridge.lastUrl),
        onSelect: (text) {
          inputController.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
          // On desktop the prompt is ready to edit or send: focus the field,
          // caret at the end. Elsewhere that would raise the keyboard.
          if (!isDesktopPlatform) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) composerFocusRequests.value++;
          });
        },
      );
      // Desktop: a floating palette driven from the keyboard. Elsewhere: a
      // bottom sheet within thumb reach.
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
                  _PromptHistorySheetFrame(child: history(palette: false)),
            );
      closed.whenComplete(() => historySheetOpen.value = false);
    }

    showPromptHistoryRef.value = showPromptHistory;

    // ↑ / Ctrl+P in an empty composer steps back through this project's
    // prompts; ↓ / Ctrl+N steps forward again.
    KeyEventResult handleHistoryRecallKeyEvent(KeyEvent event) {
      final older = isPreviousItemKey(event);
      if (!older && !isNextItemKey(event)) return KeyEventResult.ignored;
      final text = inputController.text;
      if (!historyRecall.canStep(text, older: older) ||
          !inputController.selection.isCollapsed) {
        return KeyEventResult.ignored;
      }
      unawaited(() async {
        final next = await historyRecall.step(text, older: older);
        if (next == null || !context.mounted) return;
        if (inputController.text != text) return;
        inputController.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
        // A recalled `/command` or `@file` must not open its completion list:
        // the list would take the next arrow key and Enter.
        hideAllCompletions();
      }());
      return KeyEventResult.handled;
    }

    final screenWidth = MediaQuery.sizeOf(context).width;

    return LayoutBuilder(
      builder: (context, constraints) {
        final composerWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : screenWidth;
        final overlayWidth = (composerWidth - 16).clamp(0.0, screenWidth);

        Widget buildFollowerOverlay({required Widget child}) {
          return CompositedTransformFollower(
            link: layerLink,
            targetAnchor: Alignment.topLeft,
            followerAnchor: Alignment.bottomLeft,
            offset: const Offset(8, 0),
            child: SizedBox(
              width: overlayWidth,
              child: TextFieldTapRegion(child: child),
            ),
          );
        }

        return OverlayPortal(
          controller: slashPortalController,
          overlayChildBuilder: (_) => Positioned(
            left: 0,
            top: 0,
            child: buildFollowerOverlay(
              child: SlashCommandOverlay(
                filteredCommands: filteredSlash.value,
                selectedIndex: selectedCompletionIndex.value,
                onSelect: onSlashCommandSelected,
                onDismiss: () => hideCompletion(
                  _CompletionOverlay.slash,
                  slashPortalController,
                ),
              ),
            ),
          ),
          child: OverlayPortal(
            controller: dollarPortalController,
            overlayChildBuilder: (_) => Positioned(
              left: 0,
              top: 0,
              child: buildFollowerOverlay(
                child: SlashCommandOverlay(
                  filteredCommands: filteredDollar.value,
                  selectedIndex: selectedCompletionIndex.value,
                  onSelect: onDollarEntitySelected,
                  onDismiss: () => hideCompletion(
                    _CompletionOverlay.dollar,
                    dollarPortalController,
                  ),
                ),
              ),
            ),
            child: OverlayPortal(
              controller: filePortalController,
              overlayChildBuilder: (_) => Positioned(
                left: 0,
                top: 0,
                child: buildFollowerOverlay(
                  child: FileMentionOverlay(
                    filteredPlugins: filteredPlugins.value,
                    filteredFiles: [
                      for (final m in filteredFileMatches.value) m.path,
                    ],
                    matchIndices: [
                      for (final m in filteredFileMatches.value) m.matchIndices,
                    ],
                    isTruncated: fileListTruncated,
                    selectedIndex: selectedCompletionIndex.value,
                    onSelectPlugin: onPluginMentionSelected,
                    onSelect: onFileMentionSelected,
                    onDismiss: () => hideCompletion(
                      _CompletionOverlay.file,
                      filePortalController,
                    ),
                  ),
                ),
              ),
              child: CompositedTransformTarget(
                link: layerLink,
                child: DesktopImageDropTarget(
                  enabled: isDesktopPlatform,
                  onImagesDropped: attachments.handleDroppedImages,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GitHubSelectionCards(
                        cubit: githubSelection,
                        sessionId: sessionId,
                      ),
                      MediaFeedbackCards(
                        binding: feedbackBinding,
                        entries: feedbackEntries,
                        onOpenCode: onOpenGitScreen == null
                            ? null
                            : () =>
                                  onOpenGitScreen!(attachedDiffSelection.value),
                      ),
                      if (attachedMediaFiles.value.isNotEmpty ||
                          attachedFiles.value.isNotEmpty)
                        AttachedMediaPreviewBar(
                          files: [
                            for (final file in attachedMediaFiles.value)
                              MediaAttachmentSummary(
                                name: file.name,
                                mimeType: file.mimeType,
                                size: file.bytes.length,
                              ),
                            for (final file in attachedFiles.value) file.info,
                          ],
                          progress: {
                            for (final (index, file)
                                in attachedFiles.value.indexed)
                              if (uploadProgress[file.source] case final value?)
                                attachedMediaFiles.value.length + index: value,
                          },
                          onRemove: (index) {
                            final media = attachedMediaFiles.value;
                            if (index < media.length) {
                              attachedMediaFiles.value = [...media]
                                ..removeAt(index);
                              return;
                            }
                            // The message waits for all files, so removing one
                            // during the upload also stops sending it.
                            fileUploads.cancel();
                            attachedFiles.value = [...attachedFiles.value]
                              ..removeAt(index - media.length);
                          },
                        ),
                      ChatInputBar(
                        inputController: inputController,
                        status: status,
                        hasInputText:
                            !inputBlocked &&
                            !isSending.value &&
                            (hasInputText.value ||
                                attachedImages.value.isNotEmpty ||
                                attachedMediaFiles.value.isNotEmpty ||
                                attachedFiles.value.isNotEmpty ||
                                attachedDiffSelection.value != null ||
                                feedbackEntries.isNotEmpty ||
                                githubItems.isNotEmpty),
                        isInputEmpty: isInputEmpty.value,
                        isVoiceAvailable:
                            !composerSettings.hideVoiceInput &&
                            voice.isAvailable,
                        isRecording: voice.isRecording,
                        onSend: sendMessage,
                        busySendDelivery: busyDelivery,
                        onSendLongPress: busyDelivery == null
                            ? null
                            : () async {
                                HapticFeedback.mediumImpact();
                                final chosen = await showInputDeliverySheet(
                                  context,
                                  defaultDelivery: busyDelivery,
                                );
                                if (chosen != null && context.mounted) {
                                  await sendMessage(delivery: chosen);
                                }
                              },
                        onStop: stopSession,
                        onInterrupt: interruptSession,
                        onToggleVoice: voice.toggle,
                        onIndent: indent,
                        onDedent: dedent,
                        canDedent: canDedent.value,
                        onSlashCommand: insertSlashPrefix,
                        onMention: insertMention,
                        onSkillButton: insertSkillTrigger,
                        skillButton: skillButton,
                        isInMentionContext: isInMentionContext.value,
                        onShowPromptHistory: showPromptHistory,
                        onAttachImage: composerSettings.openGalleryDirectly
                            ? attachments.pickImageFromGallery
                            : attachments.showAttachOptions,
                        onShowAttachmentOptions:
                            composerSettings.openGalleryDirectly
                            ? attachments.showAttachOptions
                            : null,
                        attachedImages: attachedImages.value,
                        editableSketchIndices: attachedSketchDocuments
                            .value
                            .keys
                            .toSet(),
                        onEditSketch: (index) =>
                            attachments.openSketch(imageIndex: index),
                        onAnnotateImage: attachments.annotate,
                        onClearImage: attachments.clearAttachment,
                        attachedDiffSelection: attachedDiffSelection.value,
                        onClearDiffSelection: clearDiffSelection,
                        onTapDiffPreview: onOpenGitScreen != null
                            ? () =>
                                  onOpenGitScreen!(attachedDiffSelection.value)
                            : null,
                        hintText: hintText,
                        onPasteImage: isDesktopPlatform
                            ? attachments.tryPasteImage
                            : null,
                        onPasteImageFromContextMenu:
                            attachments.pasteFromClipboard,
                        onNativePasteImage: attachments.addNativePastedImage,
                        hasImageInClipboard:
                            attachments.hasContextMenuClipboardImage,
                        imagePasteShortcut: composerSettings.imagePasteShortcut,
                        focusRequests: composerFocusRequests,
                        onCompletionKeyEvent: (event) {
                          final result = handleCompletionKeyEvent(event);
                          if (result != KeyEventResult.ignored) return result;
                          return handleHistoryRecallKeyEvent(event);
                        },
                        onFocusChanged: (hasFocus) {
                          if (!hasFocus) hideAllCompletions();
                        },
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

bool _isCompletionNextShortcut(KeyEvent event) {
  return _isControlStyleTextShortcut(
    event,
    key: LogicalKeyboardKey.keyN,
    controlCharacter: 0x0e,
  );
}

bool _isCompletionPreviousShortcut(KeyEvent event) {
  return _isControlStyleTextShortcut(
    event,
    key: LogicalKeyboardKey.keyP,
    controlCharacter: 0x10,
  );
}

bool _isCompletionStartShortcut(KeyEvent event) {
  return _isControlStyleTextShortcut(
    event,
    key: LogicalKeyboardKey.keyA,
    controlCharacter: 0x01,
  );
}

bool _isCompletionEndShortcut(KeyEvent event) {
  return _isControlStyleTextShortcut(
    event,
    key: LogicalKeyboardKey.keyE,
    controlCharacter: 0x05,
  );
}

bool _isControlStyleTextShortcut(
  KeyEvent event, {
  required LogicalKeyboardKey key,
  required int controlCharacter,
}) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
  if (event.logicalKey != key) return false;

  final hardware = HardwareKeyboard.instance;
  if (hardware.isMetaPressed ||
      hardware.isAltPressed ||
      hardware.isShiftPressed) {
    return false;
  }
  if (hardware.isControlPressed) return true;

  // macOS can deliver Ctrl+letter text-editing bindings without the control
  // modifier set. Treat non-printing variants as shortcut input, while allowing
  // normal printable letters to keep filtering completion results.
  final character = event.character;
  if (character == null) return true;
  final runes = character.runes.toList(growable: false);
  return runes.length == 1 && runes.single == controlCharacter;
}

/// `$name` alias of a Claude skill so it can be completed with `$`.
SlashCommand _dollarAlias(SlashCommand command) => SlashCommand(
  command: '\$${command.command.substring(1)}',
  description: command.description,
  icon: command.icon,
  category: SlashCommandCategory.skill,
);

String? _extractTriggerQuery(
  String text,
  int cursorPos, {
  required String trigger,
}) {
  if (cursorPos < 0) return null;
  final beforeCursor = text.substring(0, cursorPos);
  final triggerIndex = beforeCursor.lastIndexOf(trigger);
  if (triggerIndex < 0) return null;
  if (triggerIndex > 0 &&
      !RegExp(r'[\s(\[{:,;]').hasMatch(beforeCursor[triggerIndex - 1])) {
    return null;
  }
  final query = beforeCursor.substring(triggerIndex + 1);
  if (query.contains(RegExp(r'\s'))) return null;
  return query;
}

void _insertTrigger(TextEditingController controller, String trigger) {
  final text = controller.text;
  final cursorPos = controller.selection.baseOffset;
  final pos = cursorPos < 0 ? text.length : cursorPos;
  final before = text.substring(0, pos);
  final after = text.substring(pos);
  final needSpace = before.isNotEmpty && !RegExp(r'\s$').hasMatch(before);
  final insertion = needSpace ? ' $trigger' : trigger;
  // One update, so listeners see the new text with its cursor and can open
  // completion even when the field had no selection yet.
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
  final pos = cursorPos < 0 ? text.length : cursorPos;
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
    composing: TextRange.empty,
  );
}

/// Check if the current cursor line has leading spaces without allocating substrings.
bool _currentLineHasLeadingSpaces(TextEditingController controller) {
  final text = controller.text;
  if (text.isEmpty) return false;
  final cursorPos = controller.selection.baseOffset;
  if (cursorPos < 0 || cursorPos > text.length) return false;

  final lineStart = cursorPos == 0
      ? 0
      : text.lastIndexOf('\n', cursorPos - 1) + 1;
  return lineStart < text.length && text.codeUnitAt(lineStart) == 0x20;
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

/// Apply indent or dedent to the current line(s).
void _applyIndent(
  TextEditingController controller,
  String spaces, {
  required bool isIndent,
}) {
  final text = controller.text;
  final selection = controller.selection;

  if (!selection.isValid) return;

  // Determine line range
  final selStart = selection.start;
  final selEnd = selection.end;

  // Find first line start
  final beforeStart = text.substring(0, selStart);
  final firstLineStart = beforeStart.lastIndexOf('\n') + 1;

  // Find last line end
  final effectiveSelectionEnd =
      !selection.isCollapsed &&
          selEnd > selStart &&
          text.codeUnitAt(selEnd - 1) == 10
      ? selEnd - 1
      : selEnd;
  final lastLineEnd = text.indexOf('\n', effectiveSelectionEnd);
  var endPos = lastLineEnd < 0 ? text.length : lastLineEnd;
  endPos = _extendThroughListDescendants(text, endPos, isIndent: isIndent);

  // Extract the block of lines
  final block = text.substring(firstLineStart, endPos);
  final lines = block.split('\n');

  final modifiedLines = <String>[];
  final offsetEdits = <_TextOffsetEdit>[];
  var charsSoFar = firstLineStart;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    String newLine;

    if (isIndent) {
      newLine = '$spaces$line';
      offsetEdits.add(
        _TextOffsetEdit(
          start: charsSoFar,
          end: charsSoFar,
          replacementLength: spaces.length,
        ),
      );
    } else {
      // Remove up to `spaces.length` leading spaces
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
          _TextOffsetEdit(
            start: charsSoFar,
            end: charsSoFar + removeCount,
            replacementLength: 0,
          ),
        );
      }
    }

    modifiedLines.add(newLine);
    charsSoFar += line.length + 1; // +1 for \n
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

int _transformOffset(int offset, List<_TextOffsetEdit> edits) {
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

class _TextOffsetEdit {
  final int start;
  final int end;
  final int replacementLength;

  const _TextOffsetEdit({
    required this.start,
    required this.end,
    required this.replacementLength,
  });
}

/// Keeps the prompt history above the on-screen keyboard.
///
/// The sheet is at most 70% of the screen, plus the keyboard's height while
/// it is up, so the rows stay visible during a search.
class _PromptHistorySheetFrame extends StatelessWidget {
  const _PromptHistorySheetFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    final padded = Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: child,
    );
    final screen = media.size.height;
    final wanted = screen * 0.7 + inset;
    final available = screen - media.viewPadding.top - 16;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: wanted < available ? wanted : available,
      ),
      child: padded,
    );
  }
}
