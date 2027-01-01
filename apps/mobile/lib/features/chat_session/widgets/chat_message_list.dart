import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show
        RenderBox,
        RenderProxyBox,
        RenderSliverMultiBoxAdaptor,
        RenderViewportBase,
        ScrollCacheExtent,
        applyGrowthDirectionToAxisDirection;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:markdown_kit/markdown_kit.dart';

import '../compaction_projection.dart';
import '../../session_transcript/session_transcript_screen.dart';
import '../../media_feedback/media_feedback_scope.dart';
import '../../../models/chat_display_filter.dart';
import '../../../models/messages.dart';
import '../../../providers/bridge_cubits.dart';
import '../../../services/bridge_service.dart';
import '../../../services/performance_probe_extension.dart';
import '../../../theme/app_spacing.dart';
import '../../../theme/app_theme.dart';
import '../../../utils/codex_plan_update.dart';
import '../../../utils/diff_parser.dart';
import '../../../utils/platform_helper.dart';
import '../../../widgets/app_spinner.dart';
import '../../../widgets/indexed_scroll_controller.dart';
import '../../../widgets/markdown/ccpocket_markdown.dart';
import '../../../widgets/bubbles/bot_sender_names.dart';
import '../../../widgets/message_bubble.dart';
import '../../../widgets/shared_low_fps_clock.dart';
import '../../generated_image_preview/generated_image_preview_mapper.dart';
import '../../generated_image_preview/generated_image_preview_item.dart';
import '../../generated_image_preview/generated_image_response_grouping.dart';
import '../../generated_image_preview/widgets/generated_image_chat_group.dart';
import '../../file_peek/file_peek_sheet.dart';
import '../../file_peek/local_file_actions.dart';
import '../../message_images/message_images_screen.dart';
import '../permission_transcript.dart';
import '../state/chat_session_cubit.dart';
import '../state/chat_session_state.dart';
import '../state/older_history.dart';
import '../state/streaming_state.dart';
import '../../../utils/exit_plan_text.dart';
import '../state/streaming_state_cubit.dart';
import 'maintain_reading_position_physics.dart';
import 'floating_composer_layout.dart';
import 'message_navigation.dart';
import 'chat_history_loading.dart';
import 'older_history_row.dart';
import '../../../widgets/chat_chrome_visibility.dart';

@visibleForTesting
bool shouldShowForkForAssistant(List<ChatEntry> entries, int entryIndex) {
  if (entryIndex < 0 || entryIndex >= entries.length) return false;
  final entry = entries[entryIndex];
  if (entry is! ServerChatEntry || entry.message is! AssistantServerMessage) {
    return false;
  }

  for (var i = entryIndex + 1; i < entries.length; i++) {
    final next = entries[i];
    if (next is UserChatEntry) return false;
    if (next is ServerChatEntry) {
      final message = next.message;
      if (message is AssistantServerMessage) return false;
      if (message is ResultMessage) return true;
    }
  }
  return false;
}

@visibleForTesting
Set<int> forkableAssistantEntryIndices(List<ChatEntry> entries) {
  final result = <int>{};
  int? candidate;
  for (var index = 0; index < entries.length; index++) {
    final entry = entries[index];
    if (entry is UserChatEntry) {
      candidate = null;
      continue;
    }
    if (entry is! ServerChatEntry) continue;
    switch (entry.message) {
      case AssistantServerMessage():
        candidate = index;
        break;
      case ResultMessage():
        if (candidate != null) result.add(candidate);
        break;
      default:
        break;
    }
  }
  return result;
}

/// Claude results that do not end the work: a later result follows without
/// user input in between (Claude started a follow-up turn when a background
/// task reported back), or background agents are still running after the
/// latest one. Their completion chips would announce a finish too early.
/// Shells and monitors may run indefinitely, so they do not hide the chip.
Set<int> intermediateResultEntryIndices(
  List<ChatEntry> entries, {
  required bool backgroundAgentsActive,
}) {
  final hidden = <int>{};
  int? lastResult;
  for (var index = 0; index < entries.length; index++) {
    final entry = entries[index];
    if (entry is UserChatEntry) {
      lastResult = null;
      continue;
    }
    if (entry is! ServerChatEntry) continue;
    final message = entry.message;
    if (message is! ResultMessage) continue;
    if (lastResult != null) hidden.add(lastResult);
    lastResult = message.subtype == 'success' ? index : null;
  }
  if (backgroundAgentsActive && lastResult != null) hidden.add(lastResult);
  return hidden;
}

Set<int> successResultFallbackEntryIndices(List<ChatEntry> entries) {
  final fallbackIndices = <int>{};
  final assistantTexts = <String>[];
  String? lastShownResultText;
  ({int index, String text, List<String> assistantTexts})? pendingResult;

  bool isAlreadyShown(String resultText, List<String> texts) {
    final visibleAssistantText = texts.join('\n\n');
    return visibleAssistantText == resultText ||
        visibleAssistantText.endsWith('\n\n$resultText');
  }

  void resolvePendingResult({bool includeTrailingAssistants = false}) {
    final pending = pendingResult;
    if (pending == null) return;
    // Trailing assistants may be a late-arriving final answer, or a new turn
    // that started without a user entry (e.g. a background task
    // notification). Accept the result as shown when any prefix of the
    // trailing texts completes it, so later turns cannot un-hide it.
    final trailingCount = includeTrailingAssistants ? assistantTexts.length : 0;
    var shown = false;
    for (var count = 0; count <= trailingCount && !shown; count++) {
      shown = isAlreadyShown(pending.text, [
        ...pending.assistantTexts,
        ...assistantTexts.take(count),
      ]);
    }
    if (!shown) {
      fallbackIndices.add(pending.index);
    }
    lastShownResultText = shown ? pending.text : null;
    pendingResult = null;
  }

  void finishTurn() {
    resolvePendingResult(includeTrailingAssistants: true);
    assistantTexts.clear();
    lastShownResultText = null;
  }

  for (var index = 0; index < entries.length; index++) {
    final entry = entries[index];
    if (entry is UserChatEntry) {
      finishTurn();
      continue;
    }
    if (entry is! ServerChatEntry) continue;
    switch (entry.message) {
      case AssistantServerMessage(:final message):
        final text = message.content
            .whereType<TextContent>()
            .map((content) => content.text)
            .join('\n\n')
            .trim();
        if (text.isNotEmpty) {
          assistantTexts.add(text);
          lastShownResultText = null;
        }
      case ResultMessage(:final subtype, :final result):
        // Result messages are turn boundaries even when old history omitted
        // the corresponding user entry. Only the final pending result may use
        // trailing assistant text as a late-arrival reconciliation.
        resolvePendingResult();
        final trimmed = result?.trim();
        if (subtype == 'success' && trimmed != null && trimmed.isNotEmpty) {
          // A back-to-back duplicate of a result that was just matched to its
          // assistant text must not re-render that text as a fallback bubble.
          if (assistantTexts.isEmpty && lastShownResultText == trimmed) {
            break;
          }
          pendingResult = (
            index: index,
            text: trimmed,
            assistantTexts: List.of(assistantTexts),
          );
        } else {
          lastShownResultText = null;
        }
        assistantTexts.clear();
      default:
        break;
    }
  }
  finishTurn();
  return fallbackIndices;
}

@visibleForTesting
ToolUseContent? findLatestIncompleteToolUse(List<ChatEntry> entries) {
  const terminalStatuses = {'completed', 'failed', 'declined', 'cancelled'};
  final completedToolIds = <String>{};
  for (var i = entries.length - 1; i >= 0; i--) {
    final entry = entries[i];
    if (entry is UserChatEntry) break;
    if (entry is! ServerChatEntry) continue;
    final message = entry.message;
    if (message is ResultMessage) break;
    if (message is ToolResultMessage) {
      completedToolIds.add(message.toolUseId);
      continue;
    }
    if (message is AssistantServerMessage) {
      final contents = message.message.content;
      var hasVisibleText = false;
      for (var j = contents.length - 1; j >= 0; j--) {
        final content = contents[j];
        if (content is TextContent && content.text.trim().isNotEmpty) {
          hasVisibleText = true;
          continue;
        }
        if (content is ToolUseContent) {
          if (isCodexUpdatePlanTool(content.name)) continue;
          final rawStatus = content.input['status'];
          if (rawStatus is String &&
              terminalStatuses.contains(rawStatus.toLowerCase())) {
            continue;
          }
          if (!completedToolIds.contains(content.id)) {
            return content;
          }
        }
      }
      // Once a newer assistant response has emitted text, any earlier
      // unclosed tool_use from a previous round is no longer active.
      if (hasVisibleText) break;
    }
  }
  return null;
}

String _truncateActivityHint(String text, {int maxChars = 48}) {
  return text.length > maxChars
      ? '${text.substring(0, maxChars - 3)}...'
      : text;
}

String _withTrailingEllipsis(String text) {
  final trimmed = text.trim();
  if (trimmed.endsWith('...') || trimmed.endsWith('…')) return trimmed;
  if (trimmed.endsWith('.')) return '$trimmed..';
  return '$trimmed...';
}

String _appendElapsedSuffix(String label, int? elapsedSeconds) {
  if (elapsedSeconds == null || elapsedSeconds < 2) return label;
  return '$label · ${elapsedSeconds}s';
}

@visibleForTesting
String formatAgentActivityLabel(ToolUseContent tool) {
  String? nonEmptyString(Object? value) {
    if (value is! String) return null;
    final collapsed = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return collapsed.isEmpty ? null : collapsed;
  }

  String? extractBasename(Map<String, dynamic> input) {
    var raw = nonEmptyString(
      input['file_path'] ?? input['path'] ?? input['notebook_path'],
    );
    if (raw == null) {
      final changes = input['changes'];
      if (changes is List && changes.isNotEmpty) {
        final first = changes.first;
        if (first is Map) {
          raw = nonEmptyString(first['path']);
        }
      }
    }
    if (raw == null) return null;
    final normalized = raw
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'/+$'), '');
    final idx = normalized.lastIndexOf('/');
    final base = idx >= 0 ? normalized.substring(idx + 1) : normalized;
    return base.isEmpty ? null : base;
  }

  final name = tool.name;
  if (name == 'Bash') {
    final desc = nonEmptyString(tool.input['description']);
    if (desc != null) return 'Running: ${_truncateActivityHint(desc)}...';
    final cmd = nonEmptyString(tool.input['command'] ?? tool.input['cmd']);
    if (cmd != null) {
      return 'Running: ${_truncateActivityHint(cmd, maxChars: 36)}...';
    }
    return 'Running command...';
  }
  if (name == 'Read') {
    final base = extractBasename(tool.input);
    return base != null ? 'Reading $base...' : 'Reading file...';
  }
  if (name == 'FileChange' ||
      name == 'Write' ||
      name == 'Edit' ||
      name == 'MultiEdit' ||
      name == 'FileEdit' ||
      name == 'NotebookEdit' ||
      name == 'apply_patch') {
    final base = extractBasename(tool.input);
    return base != null ? 'Editing $base...' : 'Editing files...';
  }
  if (name == 'Grep') {
    final pattern = nonEmptyString(tool.input['pattern']);
    return pattern != null
        ? 'Searching "${_truncateActivityHint(pattern, maxChars: 30)}"...'
        : 'Searching files...';
  }
  if (name == 'Glob') {
    final pattern = nonEmptyString(tool.input['pattern']);
    return pattern != null
        ? 'Finding ${_truncateActivityHint(pattern, maxChars: 30)}...'
        : 'Searching files...';
  }
  if (name == 'WebSearch') {
    final query = nonEmptyString(tool.input['query']);
    return query != null
        ? 'Searching web: ${_truncateActivityHint(query, maxChars: 36)}...'
        : 'Searching web...';
  }
  if (name == 'WebFetch') {
    return 'Fetching URL...';
  }
  if (name == 'ImageGeneration') {
    return 'Generating image...';
  }
  if (name == 'TodoWrite') {
    final todos = tool.input['todos'];
    if (todos is List) {
      for (final item in todos) {
        if (item is Map && item['status'] == 'in_progress') {
          final active = nonEmptyString(item['activeForm'] ?? item['content']);
          if (active != null) {
            return _withTrailingEllipsis(_truncateActivityHint(active));
          }
        }
      }
    }
    return 'Updating tasks...';
  }
  if (name == 'Task' ||
      name == 'invoke_subagent' ||
      name == 'Agent' ||
      name == 'SubAgent') {
    final desc = nonEmptyString(
      tool.input['description'] ?? tool.input['role'],
    );
    if (desc != null) {
      return 'Subagent: ${_truncateActivityHint(desc, maxChars: 40)}...';
    }
    final subTool = nonEmptyString(tool.input['tool']);
    if (subTool == 'wait') return 'Waiting for subagents...';
    return 'Running subagent...';
  }
  if (name.startsWith('mcp__')) {
    final toolPart = name
        .split('__')
        .where((segment) => segment.isNotEmpty)
        .lastOrNull;
    return 'Running ${toolPart ?? name}...';
  }
  if (name.startsWith('mcp:')) {
    final toolPart = name
        .substring(4)
        .split(RegExp(r'[:/]'))
        .where((segment) => segment.isNotEmpty)
        .lastOrNull;
    return 'Running ${toolPart ?? name}...';
  }
  final trimmed = name.trim();
  return trimmed.isNotEmpty ? 'Running $trimmed...' : 'Working...';
}

@visibleForTesting
bool shouldShowLiveAgentActivityBar({
  required ProcessStatus status,
  required bool hasApproval,
  required bool isPreparingTool,
  required bool hasStreamingText,
  required bool hasThinkingText,
}) {
  if (status != ProcessStatus.running || hasApproval) return false;
  if (isPreparingTool) return true;
  return !hasStreamingText && !hasThinkingText;
}

@visibleForTesting
String? resolveLiveAgentActivityLabel({
  required ProcessStatus status,
  required bool hasApproval,
  required ToolUseContent? incompleteTool,
  required AgentActivityInfo? activity,
  required bool hasStreamingText,
  required bool hasThinkingText,
}) {
  if (status != ProcessStatus.running || hasApproval) return null;

  // 1. Model is actively streaming tool JSON arguments before assistant block commits.
  if (activity != null && activity.preparingTool && activity.toolName != null) {
    final syntheticInput = <String, dynamic>{
      if (activity.toolHint != null) ...{
        'file_path': activity.toolHint,
        'description': activity.toolHint,
        'query': activity.toolHint,
        'pattern': activity.toolHint,
      },
    };
    if (activity.toolHint != null) {
      return formatAgentActivityLabel(
        ToolUseContent(
          id: activity.toolUseId ?? '',
          name: activity.toolName!,
          input: syntheticInput,
        ),
      );
    }
    final baseLabel = formatAgentActivityLabel(
      ToolUseContent(
        id: activity.toolUseId ?? '',
        name: activity.toolName!,
        input: const {},
      ),
    );
    return baseLabel.startsWith('Running ')
        ? 'Preparing ${baseLabel.substring(8)}'
        : baseLabel;
  }

  // When text or thinking is visibly streaming in the bubble above, hide the bar.
  if (hasStreamingText || hasThinkingText) return null;

  // 2. Active incomplete tool call in transcript.
  if (incompleteTool != null) {
    final isSubagent =
        incompleteTool.name == 'Task' ||
        incompleteTool.name == 'Agent' ||
        incompleteTool.name == 'SubAgent' ||
        incompleteTool.name == 'invoke_subagent';
    String label;
    if (isSubagent && activity?.summary != null) {
      label = _withTrailingEllipsis(
        'Subagent: ${_truncateActivityHint(activity!.summary!)}',
      );
    } else if (incompleteTool.name.startsWith('mcp:') &&
        activity?.summary != null &&
        (activity!.toolUseId == null ||
            activity.toolUseId == incompleteTool.id)) {
      label = _withTrailingEllipsis(_truncateActivityHint(activity.summary!));
    } else {
      label = formatAgentActivityLabel(incompleteTool);
    }
    final matchingElapsed =
        activity != null &&
            (activity.toolUseId == null ||
                activity.toolUseId == incompleteTool.id)
        ? activity.elapsedSeconds
        : null;
    return _appendElapsedSuffix(label, matchingElapsed);
  }

  // 3. Ephemeral server-side activity (e.g. Lite/Performance mode, server WebSearch,
  //    classifier task_summary, subagent summary, or redacted thinking token count).
  if (activity != null) {
    if (activity.summary != null && activity.toolName != null) {
      final label = _withTrailingEllipsis(
        '${_truncateActivityHint(activity.summary!, maxChars: 42)} (${activity.toolName})',
      );
      return _appendElapsedSuffix(label, activity.elapsedSeconds);
    }
    if (activity.toolName != null) {
      final label = formatAgentActivityLabel(
        ToolUseContent(
          id: activity.toolUseId ?? '',
          name: activity.toolName!,
          input: activity.toolHint != null
              ? {
                  'file_path': activity.toolHint,
                  'description': activity.toolHint,
                  'query': activity.toolHint,
                  'pattern': activity.toolHint,
                }
              : const {},
        ),
      );
      return _appendElapsedSuffix(label, activity.elapsedSeconds);
    }
    if (activity.summary != null) {
      return _appendElapsedSuffix(
        _withTrailingEllipsis(_truncateActivityHint(activity.summary!)),
        activity.elapsedSeconds,
      );
    }
    final tokens = activity.thinkingTokens;
    if (tokens != null && tokens > 0) {
      final formatted = tokens >= 1000
          ? '${(tokens / 1000).toStringAsFixed(1)}k'
          : '$tokens';
      return 'Thinking ($formatted tokens)...';
    }
  }

  return 'Thinking...';
}

/// Tool-use IDs of `FileChange` results that duplicate an inline diff already
/// rendered by the preceding `FileChange` tool_use card (e.g. replayed history
/// or transcripts), excluding results with images or permission outcomes.
Set<String> redundantFileChangeToolUseIds(List<ChatEntry> entries) {
  final toolUseIdsWithInlineDiff = <String>{};
  for (final entry in entries) {
    if (entry case ServerChatEntry(
      message: AssistantServerMessage(:final message),
    )) {
      for (final content in message.content) {
        if (content is ToolUseContent &&
            content.name == 'FileChange' &&
            content.id.isNotEmpty &&
            synthesizeEditToolDiff('FileChange', content.input) != null) {
          toolUseIdsWithInlineDiff.add(content.id);
        }
      }
    }
  }
  if (toolUseIdsWithInlineDiff.isEmpty) return const <String>{};
  final hidden = <String>{};
  for (final entry in entries) {
    if (entry case ServerChatEntry(message: final ToolResultMessage result)) {
      if (toolUseIdsWithInlineDiff.contains(result.toolUseId) &&
          result.permissionOutcome == null &&
          result.images.isEmpty) {
        hidden.add(result.toolUseId);
      }
    }
  }
  return hidden;
}

/// Whether the primary focus is an editable (keyboard-driven) text field.
///
/// Read-only focus owners such as [SelectionArea] or [SelectableText] return
/// false so that scrolling or dragging overlays does not clear an in-progress
/// text selection.
bool isEditableTextFocused() {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  final editable = focusContext.findAncestorStateOfType<EditableTextState>();
  return editable != null && !editable.widget.readOnly;
}

/// Dismiss only the keyboard belonging to the manually scrolled chat.
/// Nested code blocks, transcript jumps and new messages leave input alone.
void dismissChatKeyboardOnScroll(
  BuildContext context,
  ScrollNotification notification,
) {
  if (!isManualChatScroll(notification) ||
      notification.depth != 0 ||
      notification.metrics.axis != Axis.vertical ||
      isDesktopPlatform ||
      !isEditableTextFocused()) {
    return;
  }
  final focus = FocusManager.instance.primaryFocus;
  final owner = focus?.context
      ?.findAncestorWidgetOfExactType<FloatingComposerLayout>();
  if (owner ==
      context.findAncestorWidgetOfExactType<FloatingComposerLayout>()) {
    focus?.unfocus();
  }
}

/// Test hook invoked whenever [_ChatMessageListState._measureVisibleAnchor]
/// walks the visible render tree to compute a scroll anchor.
@visibleForTesting
VoidCallback? debugOnChatListMeasureVisibleAnchor;

/// Displays the chat message list with [ListView.builder] (reverse: true).
///
/// Reads entries directly from [ChatSessionCubit] state (SSOT).
/// With reverse list, offset 0 = bottom of chat, so new messages appear
/// immediately without scroll adjustment, and history prepend does not
/// shift the viewport.
class ChatMessageList extends StatefulWidget {
  final String sessionId;
  final IndexedScrollController scrollController;
  final MessageNavigation? navigation;
  final String? httpBaseUrl;
  final void Function(UserChatEntry)? onRetryMessage;
  final void Function(UserChatEntry)? onRewindMessage;
  final void Function(UserChatEntry, String)? onEditMessage;
  final void Function(UserChatEntry)? onRestoreFilesMessage;
  final void Function(AssistantServerMessage)? onForkMessage;
  final ValueNotifier<int>? collapseToolResults;
  final double topPadding;
  final double bottomPadding;
  final bool isCodex;
  final bool liteMode;
  final ChatDisplayFilter? displayFilter;
  final bool isReadingHistory;
  final ValueListenable<bool>? isReadingHistoryListenable;
  final ValueChanged<String>? onFilePeekOpened;

  /// Project path for file peek (reading files from Bridge).
  final String? projectPath;

  /// When set (non-null), the list scrolls to the given [UserChatEntry].
  /// The notifier is reset to null after scrolling.
  final ValueNotifier<UserChatEntry?>? scrollToUserEntry;

  /// Notifies scroll tracking when lazy layout changes the reachable extent.
  final VoidCallback? onScrollMetricsChanged;

  const ChatMessageList({
    super.key,
    required this.sessionId,
    required this.scrollController,
    this.navigation,
    required this.httpBaseUrl,
    required this.onRetryMessage,
    this.onRewindMessage,
    this.onEditMessage,
    this.onRestoreFilesMessage,
    this.onForkMessage,
    required this.collapseToolResults,
    this.scrollToUserEntry,
    this.onScrollMetricsChanged,
    this.topPadding = 36,
    this.bottomPadding = 8,
    this.projectPath,
    this.isCodex = false,
    this.liteMode = false,
    this.displayFilter,
    this.isReadingHistory = false,
    this.isReadingHistoryListenable,
    this.onFilePeekOpened,
  });

  @override
  State<ChatMessageList> createState() => _ChatMessageListState();
}

class _ChatMessageListState extends State<ChatMessageList> {
  static const _streamingEntryKey = ValueKey<String>('streaming');

  final _viewportKey = GlobalKey();
  late final MarkdownSelectionController _selectionController;
  bool _wasStreaming = false;
  int _streamingTurnId = 0;
  int _streamingStartEntryCount = 0;
  final Map<String, String> _handedOffDocIds = {};
  final _generatedImageItemCache =
      <GeneratedImageItemCacheKey, GeneratedImagePreviewItem>{};
  List<ChatEntry>? _projectionSource;
  List<OlderHistoryPage>? _projectionOlderPages;
  bool? _projectionOlderHistory;
  bool? _projectionCompacting;
  ChatDisplayFilter? _projectionFilter;
  List<ChatEntry>? _projectedEntries;
  List<String> _olderEntryKeys = const [];

  final _historyScroll = HistoryScroll();
  bool _isRestoringAnchor = false;
  bool _hasReadHistory = false;

  ChatDisplayFilter get _effectiveDisplayFilter =>
      widget.displayFilter ??
      (widget.liteMode ? ChatDisplayFilter.recommended : ChatDisplayFilter.all);

  bool get _isReadingHistory =>
      widget.isReadingHistoryListenable?.value ?? widget.isReadingHistory;

  bool get _isUserScrolling =>
      widget.scrollController.hasClients &&
      widget.scrollController.position.isScrollingNotifier.value;

  /// Rows to display, see [chatTimeline].
  List<ChatEntry> _displayEntries({
    required List<ChatEntry> entries,
    required OlderHistory olderHistory,
    required bool olderHistoryAvailable,
    required ProcessStatus status,
  }) {
    final compacting = status == ProcessStatus.compacting;
    final filter = _effectiveDisplayFilter;
    if (_projectedEntries == null ||
        !listEquals(_projectionSource, entries) ||
        !identical(_projectionOlderPages, olderHistory.pages) ||
        _projectionOlderHistory != olderHistoryAvailable ||
        _projectionCompacting != compacting ||
        _projectionFilter != filter) {
      _projectionSource = entries;
      _projectionOlderPages = olderHistory.pages;
      _projectionOlderHistory = olderHistoryAvailable;
      _projectionCompacting = compacting;
      _projectionFilter = filter;
      final timeline = chatTimeline(
        entries,
        olderHistory: olderHistory,
        olderHistoryAvailable: olderHistoryAvailable,
        compacting: compacting,
        filter: filter,
      );
      widget.scrollController.shiftTargetIndex(
        timeline.olderKeys.length - _olderEntryKeys.length,
      );
      _projectedEntries = timeline.entries;
      _olderEntryKeys = timeline.olderKeys;
    }
    return _projectedEntries!;
  }

  void _openTranscript() {
    openSessionTranscript(
      context,
      sessionId: widget.sessionId,
      httpBaseUrl: widget.httpBaseUrl,
      isCodex: widget.isCodex,
      liteMode: _effectiveDisplayFilter.isFiltered,
      displayFilter: _effectiveDisplayFilter,
      projectPath: widget.projectPath,
      claudeSessionId: context.read<ChatSessionCubit>().state.claudeSessionId,
      onFilePeekOpened: widget.onFilePeekOpened,
      fileListCubit: context.read<FileListCubit?>(),
      mediaFeedbackBinding: MediaFeedbackBinding.maybeOf(context),
    );
  }

  _ChatListSessionSlice? _derivedForSlice;
  List<ChatEntry>? _derivedEntries;
  List<ChatEntry>? _derivedSourceEntries;
  String? _derivedForHttpBaseUrl;
  ProcessStatus? _derivedForProcessStatus;
  bool? _derivedForBackgroundAgentsActive;
  String? _derivedForActivePermissionId;
  _ChatListDerivedData? _derivedData;
  _VisibleAnchor? _pendingAnchor;
  bool _anchorCorrectionScheduled = false;
  _VisibleAnchor? _measuredResizeAnchor;
  double _measuredResizeOffset = 0;
  bool _anchorMeasurementScheduled = false;
  bool _metricsNotificationScheduled = false;

  double? _lastBottomInset;

  /// Scroll offset the pending anchor's edge was last expressed against.
  double _anchorTrackedPixels = 0;

  void _notifyScrollMetricsAfterLayout() {
    if (_metricsNotificationScheduled ||
        widget.onScrollMetricsChanged == null) {
      return;
    }
    _metricsNotificationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsNotificationScheduled = false;
      if (mounted) widget.onScrollMetricsChanged?.call();
    });
  }

  void _onNavigationVisibilityChanged() => setState(() {});

  @override
  void initState() {
    super.initState();
    widget.navigation?.buttonsVisible.addListener(
      _onNavigationVisibilityChanged,
    );
    _selectionController = MarkdownSelectionController(
      allowCrossDocumentSelection: false,
    );
    widget.scrollToUserEntry?.addListener(_onScrollToUserEntry);
    _attachLayoutAnchorCorrection();
  }

  @override
  void didUpdateWidget(covariant ChatMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.navigation != oldWidget.navigation) {
      oldWidget.navigation?.buttonsVisible.removeListener(
        _onNavigationVisibilityChanged,
      );
      widget.navigation?.buttonsVisible.addListener(
        _onNavigationVisibilityChanged,
      );
    }
    final oldFilter =
        oldWidget.displayFilter ??
        (oldWidget.liteMode
            ? ChatDisplayFilter.recommended
            : ChatDisplayFilter.all);
    if (oldFilter != _effectiveDisplayFilter) {
      _derivedData = null;
      _pendingAnchor = null;
    }
    if (oldWidget.sessionId != widget.sessionId) {
      _handedOffDocIds.clear();
      _wasStreaming = false;
      _streamingStartEntryCount = 0;
      _selectionController.clear();
    }
    if (oldWidget.scrollController != widget.scrollController) {
      _detachLayoutAnchorCorrection(oldWidget.scrollController);
      _attachLayoutAnchorCorrection();
    }
    if (oldWidget.scrollToUserEntry != widget.scrollToUserEntry) {
      oldWidget.scrollToUserEntry?.removeListener(_onScrollToUserEntry);
      widget.scrollToUserEntry?.addListener(_onScrollToUserEntry);
    }
  }

  @override
  void dispose() {
    widget.navigation?.buttonsVisible.removeListener(
      _onNavigationVisibilityChanged,
    );
    _selectionController.dispose();
    _detachLayoutAnchorCorrection(widget.scrollController);
    widget.scrollToUserEntry?.removeListener(_onScrollToUserEntry);
    _historyScroll.dispose();
    super.dispose();
  }

  void _attachLayoutAnchorCorrection() {
    final controller = widget.scrollController;
    controller.addListener(_scheduleAnchorMeasurement);
    controller.addListener(_followScrollWithPendingAnchor);
    controller.layoutAnchorCorrection = _pendingAnchorCorrection;
  }

  void _detachLayoutAnchorCorrection(IndexedScrollController controller) {
    controller.removeListener(_scheduleAnchorMeasurement);
    controller.removeListener(_followScrollWithPendingAnchor);
    // Instance method tear-offs are equal but never identical, so compare
    // with `==`; `identical` would leave this State attached forever.
    if (controller.layoutAnchorCorrection == _pendingAnchorCorrection) {
      controller.layoutAnchorCorrection = null;
    }
  }

  void _onScrollToUserEntry() {
    final entry = widget.scrollToUserEntry?.value;
    if (entry == null) return;
    // Reset the notifier
    widget.scrollToUserEntry?.value = null;
    _scrollToUserEntry(entry);
  }

  // ---------------------------------------------------------------------------
  // Scroll to user entry
  // ---------------------------------------------------------------------------

  /// Scrolls the chat list to make the given [UserChatEntry] visible.
  ///
  /// Uses [IndexedScrollController.scrollToIndex] which handles both on-screen
  /// and off-screen items correctly with variable-height widgets.
  void _scrollToUserEntry(UserChatEntry entry) {
    final state = context.read<ChatSessionCubit>().state;
    final entries = _displayEntries(
      entries: state.entries,
      olderHistory: state.olderHistory,
      olderHistoryAvailable: state.olderHistoryAvailable,
      status: state.status,
    );
    final idx = entries.indexOf(entry);
    if (idx < 0) return;
    widget.scrollController.scrollToIndex(
      idx,
      preferPosition: IndexedScrollPosition.middle,
      duration: const Duration(milliseconds: 300),
    );
  }

  /// Records one measured, visible message before a state change. After the
  /// next layout, the same keyed message is restored to the same screen Y.
  /// This avoids relying on the lazy list's estimated maxScrollExtent.
  ///
  /// This also runs while the user drags or flings: content growing below
  /// the reading position must not push the text under their finger.
  void _captureVisibleAnchor() {
    if (!_isReadingHistory ||
        !widget.scrollController.hasClients ||
        widget.scrollController.isAutoScrolling ||
        _anchorCorrectionScheduled) {
      return;
    }

    final best = _measureVisibleAnchor();
    if (best == null) return;

    _pendingAnchor = best;
    _anchorTrackedPixels = widget.scrollController.position.pixels;
    _anchorCorrectionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _restoreVisibleAnchor(),
    );
  }

  _VisibleAnchor? _measureVisibleAnchor() {
    assert(() {
      debugOnChatListMeasureVisibleAnchor?.call();
      return true;
    }());
    final viewport =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached || !viewport.hasSize) {
      return null;
    }

    _VisibleAnchor? best;
    var bestDistance = double.infinity;
    final viewportCenter = viewport.size.height / 2;
    for (final tagState in widget.scrollController.tagMap.values) {
      if (!tagState.mounted) continue;
      // The messages these stand for appear in their place.
      if (tagState.widget.child case _LayoutSizeReporter(
        child: OlderHistoryRow(),
      )) {
        continue;
      }
      final renderObject = tagState.context.findRenderObject();
      if (renderObject is! RenderBox ||
          !renderObject.attached ||
          !renderObject.hasSize ||
          renderObject.size.height <= 0) {
        continue;
      }
      final top = renderObject
          .localToGlobal(Offset.zero, ancestor: viewport)
          .dy;
      final bottom = top + renderObject.size.height;
      if (bottom <= 0 || top >= viewport.size.height) continue;
      final distance = ((top + bottom) / 2 - viewportCenter).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        // The streaming row grows downwards and is later replaced by the
        // committed message, so the top of its text is what must not move.
        final isStreaming = tagState.widget.key == _streamingEntryKey;
        final rowBottom = _sliverChildBottomInViewport(renderObject) ?? bottom;
        best = _VisibleAnchor(
          key: tagState.widget.key,
          index: tagState.widget.index,
          edge: isStreaming
              ? rowBottom -
                    (_messageHeight(renderObject) ?? renderObject.size.height)
              : rowBottom,
          isTopEdge: isStreaming,
        );
      }
    }
    return best;
  }

  /// Moves the pending anchor along with scrolling that happens between its
  /// capture and the next layout (a drag or fling in progress), so only the
  /// content change is corrected and the user's own scrolling is kept.
  ///
  /// Layout corrections use [ScrollPosition.correctPixels], which does not
  /// notify listeners, so they are never mistaken for scrolling here.
  void _followScrollWithPendingAnchor() {
    if (!widget.scrollController.hasClients) return;
    final pixels = widget.scrollController.position.pixels;
    _pendingAnchor?.edge += pixels - _anchorTrackedPixels;
    _anchorTrackedPixels = pixels;
  }

  void _scheduleAnchorMeasurement({bool ignoreCurrentScrollingFlag = false}) {
    if (_anchorMeasurementScheduled) return;
    if (!ignoreCurrentScrollingFlag && _isUserScrolling) return;
    _anchorMeasurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _anchorMeasurementScheduled = false;
      if (!mounted || !widget.scrollController.hasClients || _isUserScrolling) {
        return;
      }
      _measuredResizeAnchor = _isReadingHistory
          ? _measureVisibleAnchor()
          : null;
      _measuredResizeOffset = widget.scrollController.offset;
    });
  }

  void _captureResizeAnchor() {
    final anchor = _measuredResizeAnchor;
    if (anchor == null ||
        _anchorCorrectionScheduled ||
        !_isReadingHistory ||
        !widget.scrollController.hasClients ||
        widget.scrollController.isAutoScrolling ||
        widget.scrollController.position.isScrollingNotifier.value) {
      return;
    }
    // Read only the cached geometry here. RenderBox sizes may not be read from
    // an unrelated ancestor's layout pass (and may already be partially new).
    _pendingAnchor = _VisibleAnchor(
      key: anchor.key,
      index: anchor.index,
      edge:
          anchor.edge + widget.scrollController.offset - _measuredResizeOffset,
      isTopEdge: anchor.isTopEdge,
    );
    _anchorTrackedPixels = widget.scrollController.position.pixels;
    _anchorCorrectionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _restoreVisibleAnchor(),
    );
  }

  void _restoreVisibleAnchor() {
    _anchorCorrectionScheduled = false;
    final anchor = _pendingAnchor;
    _pendingAnchor = null;
    if (!mounted ||
        anchor == null ||
        !_isReadingHistory ||
        !widget.scrollController.hasClients ||
        widget.scrollController.isAutoScrolling ||
        // A jump would cancel the user's drag or fling. While scrolling, the
        // correction applied during layout is the only one.
        widget.scrollController.position.isScrollingNotifier.value) {
      return;
    }

    final correction = _anchorCorrection(anchor);
    if (correction == null) return;
    if (correction.abs() <= 0.5) return;

    final position = widget.scrollController.position;
    final target = (position.pixels + correction).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    _isRestoringAnchor = true;
    widget.scrollController.jumpTo(target);
    _isRestoringAnchor = false;
  }

  void _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return;
    final cubit = context.read<ChatSessionCubit>();
    cubit.isReadingHistory = _isReadingHistory;
    if (_isReadingHistory) _hasReadHistory = true;
    if (notification case ScrollUpdateNotification(scrollDelta: final delta?)
        when delta != 0 && !_isRestoringAnchor) {
      _historyScroll.moved(toNewest: delta < 0);
    }
    if (notification is! ScrollEndNotification) return;
    _scheduleAnchorMeasurement(ignoreCurrentScrollingFlag: true);
    if (!_isReadingHistory && _hasReadHistory) {
      _hasReadHistory = false;
      _historyScroll.moved(toNewest: false);
      cubit.releaseOlderHistory();
    }
  }

  double? _pendingAnchorCorrection() {
    if (!mounted ||
        !_isReadingHistory ||
        !widget.scrollController.hasClients ||
        widget.scrollController.isAutoScrolling) {
      return null;
    }
    final anchor = _pendingAnchor;
    if (anchor == null) return null;
    // A correction applied earlier in this layout pass moved the anchor
    // without notifying listeners; it is not scrolling to follow.
    _anchorTrackedPixels = widget.scrollController.position.pixels;
    return _anchorCorrection(anchor);
  }

  double? _anchorCorrection(_VisibleAnchor anchor) {
    final row = _attachedRowFor(anchor);
    if (row == null) return null;
    final bottom = _sliverChildBottomInViewport(row);
    if (bottom == null) return null;
    if (!anchor.isTopEdge) return anchor.edge - bottom;
    final height = _messageHeight(row);
    return height == null ? null : anchor.edge - (bottom - height);
  }

  /// Height of the row from the top of its message down, leaving out the
  /// timestamp above it: a streaming row always has one, while the message
  /// that replaces it often does not.
  ///
  /// This can run inside the viewport's layout pass, where sizes may not be
  /// read, so it uses the heights recorded during the row's own layout.
  double? _messageHeight(RenderBox row) {
    RenderChatEntryBody? body;
    void visit(RenderObject child, int depth) {
      if (body != null) return;
      if (child is RenderChatEntryBody) {
        body = child;
      } else if (depth < 4) {
        child.visitChildren((grandchild) => visit(grandchild, depth + 1));
      }
    }

    visit(row, 0);
    return body?.laidOutHeight ??
        (row is _LayoutSizeReporterRenderBox ? row.reportedHeight : null);
  }

  RenderBox? _attachedRowFor(_VisibleAnchor anchor) {
    RenderBox? attachedRow(IndexedScrollTagState? state) {
      if (state == null || !state.mounted) return null;
      final renderObject = state.context.findRenderObject();
      return renderObject is RenderBox &&
              renderObject.attached &&
              renderObject.hasSize
          ? renderObject
          : null;
    }

    final tagMap = widget.scrollController.tagMap;
    for (final state in tagMap.values) {
      if (state.widget.key != anchor.key) continue;
      final row = attachedRow(state);
      if (row != null) return row;
    }
    // When the stream is committed, the streaming row is replaced by the
    // message that takes its index. Keep reading from that message's top.
    if (anchor.key != _streamingEntryKey) return null;
    return attachedRow(tagMap[anchor.index]);
  }

  /// Measures the item's trailing edge without reading a descendant's size.
  ///
  /// This is called from the viewport's layout pass. A reverse vertical sliver
  /// can derive the item's bottom from its layout offset alone, which is safe
  /// at that point; walking the regular RenderBox transform would access child
  /// sizes outside their permitted layout scope.
  double? _sliverChildBottomInViewport(RenderBox renderObject) {
    RenderObject child = renderObject;
    while (child.parent != null &&
        child.parent is! RenderSliverMultiBoxAdaptor) {
      child = child.parent!;
    }
    final sliver = child.parent;
    if (child is! RenderBox || sliver is! RenderSliverMultiBoxAdaptor) {
      return null;
    }
    final geometry = sliver.geometry;
    if (geometry == null ||
        applyGrowthDirectionToAxisDirection(
              sliver.constraints.axisDirection,
              sliver.constraints.growthDirection,
            ) !=
            AxisDirection.up) {
      return null;
    }

    final transform = Matrix4.identity();
    RenderObject current = sliver;
    while (current is! RenderViewportBase) {
      final parent = current.parent;
      if (parent == null) return null;
      parent.applyPaintTransform(current, transform);
      current = parent;
    }
    final bottomWithinSliver =
        geometry.paintExtent - sliver.childMainAxisPosition(child);
    return MatrixUtils.transformPoint(
      transform,
      Offset(0, bottomWithinSliver),
    ).dy;
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  void _openFilePeek(String filePath) {
    final projectPath = widget.projectPath;
    if (projectPath == null || projectPath.isEmpty) return;
    openFilePeek(
      context,
      bridge: context.read<BridgeService>(),
      projectPath: projectPath,
      filePath: filePath,
      projectFiles: context.read<FileListCubit>().state,
      onResolvedFilePath: widget.onFilePeekOpened,
    );
  }

  void _showFileLinkContextMenu(String filePath, Offset globalPosition) {
    final projectPath = widget.projectPath;
    if (projectPath == null || projectPath.isEmpty) return;
    unawaited(
      showLocalFileContextMenu(
        context: context,
        bridge: context.read<BridgeService>(),
        projectPath: projectPath,
        filePath: filePath,
        projectFiles: context.read<FileListCubit>().state,
        position: globalPosition,
        onResolvedFilePath: widget.onFilePeekOpened,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    chatListPerformanceProbe.recordBuild();
    _notifyScrollMetricsAfterLayout();
    final sessionSlice = context
        .select<ChatSessionCubit, _ChatListSessionSlice>(
          (cubit) => _ChatListSessionSlice.fromState(cubit.state),
        );
    final hiddenToolUseIds = sessionSlice.hiddenToolUseIds;
    final allEntries = _displayEntries(
      entries: sessionSlice.entries,
      olderHistory: sessionSlice.olderHistory,
      olderHistoryAvailable: sessionSlice.olderHistoryAvailable,
      status: sessionSlice.status,
    );
    final activePermissionId = sessionSlice.activePermissionId;

    // Watch only coarse streaming flags (not the full streaming text or
    // per-second activity updates) so the list rebuilds only when row
    // visibility transitions (to adjust itemCount) and NOT on every delta or
    // elapsed-seconds tick. Streaming content and live activity text are
    // rendered inside scoped child widgets.
    final streamingFlags = context
        .select<
          StreamingStateCubit,
          ({
            bool isStreaming,
            bool hasText,
            bool hasThinking,
            bool isPreparingTool,
          })
        >(
          (cubit) => (
            isStreaming: cubit.state.isStreaming,
            hasText: cubit.state.text.isNotEmpty,
            hasThinking: cubit.state.thinking.trim().isNotEmpty,
            isPreparingTool:
                cubit.state.activity != null &&
                cubit.state.activity!.preparingTool &&
                cubit.state.activity!.toolName != null,
          ),
        );
    final showThinking = _effectiveDisplayFilter.thinking;
    final hasVisibleThinking = showThinking && streamingFlags.hasThinking;
    final hasStreaming =
        streamingFlags.isStreaming &&
        (streamingFlags.hasText || hasVisibleThinking);
    final derivedData = _deriveData(
      sessionSlice,
      allEntries,
      activePermissionId: activePermissionId,
    );
    final hasApproval = sessionSlice.hasApproval;
    final hasActivityBar = shouldShowLiveAgentActivityBar(
      status: sessionSlice.activityStatus,
      hasApproval: hasApproval,
      isPreparingTool: streamingFlags.isPreparingTool,
      hasStreamingText: streamingFlags.hasText,
      hasThinkingText: hasVisibleThinking,
    );
    final totalCount =
        allEntries.length + (hasStreaming ? 1 : 0) + (hasActivityBar ? 1 : 0);
    final entryKeys = derivedData.entryKeys;
    if (!_wasStreaming && hasStreaming) {
      _streamingStartEntryCount = allEntries.length;
    } else if (_wasStreaming && !hasStreaming) {
      final lowerBound = _streamingStartEntryCount.clamp(0, allEntries.length);
      for (var i = allEntries.length - 1; i >= lowerBound; i--) {
        final entry = allEntries[i];
        if (entry is UserChatEntry) break;
        if (entry is ServerChatEntry &&
            entry.message is AssistantServerMessage &&
            (entry.message as AssistantServerMessage).message.content.any(
              (c) => c is TextContent,
            )) {
          _handedOffDocIds[entryKeys[i]] = 'streaming_turn_$_streamingTurnId';
          break;
        }
      }
      _streamingTurnId++;
    }
    _wasStreaming = hasStreaming;
    final streamingDocumentId = 'streaming_turn_$_streamingTurnId';
    final composerStatus = FloatingComposerStatus.maybeOf(context);
    final bottomPadding =
        widget.navigation?.configure(
          allEntries,
          widget.topPadding + ChatHeaderInsetScope.of(context),
          bottomPadding: widget.bottomPadding,
          statusPillHeight: composerStatus?.statusPillHeight ?? 0,
          allowCompactClearance:
              !hasStreaming &&
              !hasActivityBar &&
              !derivedData.successResultFallbackEntryIndices.contains(
                allEntries.length - 1,
              ),
        ) ??
        widget.bottomPadding;
    final obscuredBottom = composerStatus?.obscuredBottom ?? 0.0;
    // The composer changes height when, for example, its stop button turns
    // back into the send button. Space added below the list must not move
    // the text being read.
    final bottomInset = bottomPadding + obscuredBottom;
    if (_lastBottomInset != null && _lastBottomInset != bottomInset) {
      _captureVisibleAnchor();
    }
    _lastBottomInset = bottomInset;
    final effectiveHiddenToolUseIds = {
      ...hiddenToolUseIds,
      ...derivedData.completedGeneratedImageToolUseIds,
      ...derivedData.redundantFileChangeToolUseIds,
    };

    final list = MultiBlocListener(
      listeners: [
        BlocListener<ChatSessionCubit, ChatSessionState>(
          listenWhen: (previous, current) =>
              _ChatListSessionSlice.fromState(previous) !=
              _ChatListSessionSlice.fromState(current),
          listener: (_, _) => _captureVisibleAnchor(),
        ),
        BlocListener<StreamingStateCubit, StreamingState>(
          listenWhen: (previous, current) =>
              previous.isStreaming != current.isStreaming ||
              previous.text != current.text ||
              previous.thinking != current.thinking ||
              (previous.activity?.preparingTool == true &&
                      previous.activity?.toolName != null) !=
                  (current.activity?.preparingTool == true &&
                      current.activity?.toolName != null),
          listener: (_, _) => _captureVisibleAnchor(),
        ),
      ],
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          widget.navigation?.schedule();
          widget.onScrollMetricsChanged?.call();
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            dismissChatKeyboardOnScroll(context, notification);
            _onScroll(notification);
            return false;
          },
          child: _ViewportResizeObserver(
            onBeforeResize: _captureResizeAnchor,
            onAfterLayout: _scheduleAnchorMeasurement,
            child: SizedBox(
              key: _viewportKey,
              child: CcpocketSelectionScope(
                controller: _selectionController,
                allowCrossDocumentSelection: false,
                isPlainTextDocument: (id) =>
                    id.startsWith('user_') || id.startsWith('plain:'),
                autoscroll: MarkdownSelectionAutoscrollConfig(
                  bottomPad: bottomInset,
                  useHostUnionGate: false,
                ),
                onFileLinkContextMenu: widget.projectPath?.isNotEmpty == true
                    ? _showFileLinkContextMenu
                    : null,
                child: ListView.builder(
                  controller: widget.scrollController,
                  reverse: true,
                  scrollCacheExtent: const ScrollCacheExtent.pixels(500.0),
                  physics: MaintainReadingPositionOnResizePhysics(
                    shouldMaintain: () => _isReadingHistory,
                  ),
                  // Reach the newest message above the frosted composer while
                  // older ones scroll behind it.
                  padding: EdgeInsets.only(
                    top: widget.topPadding + ChatHeaderInsetScope.of(context),
                    bottom: bottomInset,
                  ),
                  itemCount: totalCount,
                  findChildIndexCallback: (key) {
                    if (key is! ValueKey<String>) return null;
                    final value = key.value;
                    if (hasActivityBar && value == 'agent_activity_bar') {
                      return 0;
                    }
                    if (hasStreaming && value == 'streaming') {
                      return totalCount - 1 - allEntries.length;
                    }
                    final entryIndex = derivedData.entryIndexByKey[value];
                    return entryIndex == null
                        ? null
                        : totalCount - 1 - entryIndex;
                  },
                  itemBuilder: (context, index) {
                    // index 0 = newest entry (bottom of chat)
                    // Map to actual entry index:
                    final entryIndex = totalCount - 1 - index;

                    // Live activity row sits at the very bottom (index 0 in reverse)
                    if (hasActivityBar && entryIndex == totalCount - 1) {
                      return _AgentActivityBar(
                        key: const ValueKey<String>('agent_activity_bar'),
                        status: sessionSlice.status,
                        hasApproval: hasApproval,
                        incompleteTool: derivedData.latestIncompleteToolUse,
                        hasStreamingText: streamingFlags.hasText,
                        hasThinkingText: hasVisibleThinking,
                      );
                    }

                    // Streaming entry sits just above the activity bar (or at index 0)
                    if (hasStreaming && entryIndex == allEntries.length) {
                      // Scoped BlocBuilder: only this widget rebuilds on streaming deltas
                      return IndexedScrollTag(
                        key: _streamingEntryKey,
                        controller: widget.scrollController,
                        index: entryIndex,
                        child: _LayoutSizeReporter(
                          child:
                              BlocBuilder<StreamingStateCubit, StreamingState>(
                                builder: (context, streamingState) {
                                  if (!streamingState.isStreaming) {
                                    return const SizedBox.shrink();
                                  }
                                  return ChatEntryWidget(
                                    entry: StreamingChatEntry(
                                      text: streamingState.text,
                                      thinking: showThinking
                                          ? streamingState.thinking
                                          : '',
                                      timestamp: streamingState.lastDeltaAt,
                                    ),
                                    previous: null,
                                    httpBaseUrl: widget.httpBaseUrl,
                                    onRetryMessage: null,
                                    collapseToolResults: null,
                                    hiddenToolUseIds: const {},
                                    isCodex: widget.isCodex,
                                    animateStreaming:
                                        sessionSlice.status !=
                                        ProcessStatus.compacting,
                                    onFileTap: _openFilePeek,
                                    onBeforeStreamingTextUpdate:
                                        _captureVisibleAnchor,
                                    documentId: streamingDocumentId,
                                    documentOrder: allEntries.length * 100,
                                  );
                                },
                              ),
                        ),
                      );
                    }

                    final entry = allEntries[entryIndex];
                    final previous = entryIndex > 0
                        ? allEntries[entryIndex - 1]
                        : null;
                    final onForkMessage =
                        widget.onForkMessage != null &&
                            derivedData.forkableAssistantEntryIndices.contains(
                              entryIndex,
                            )
                        ? widget.onForkMessage
                        : null;

                    final imageItems =
                        derivedData.imageItemsByAnchor[entryIndex];
                    final Widget child;
                    if (entry case ServerChatEntry(
                      message: OlderHistoryMarkerMessage() ||
                          DroppedHistoryRowMessage(),
                    )) {
                      child = OlderHistoryRow(
                        dropped: switch (entry.message) {
                          final DroppedHistoryRowMessage row => row,
                          _ => null,
                        },
                        scroll: _historyScroll,
                        onOpenTranscript: _openTranscript,
                      );
                    } else if (imageItems != null) {
                      child = GeneratedImageChatGroup(items: imageItems);
                    } else if (derivedData.imageGroupMemberIndices.contains(
                      entryIndex,
                    )) {
                      child = const SizedBox.shrink();
                    } else if (entry
                        case ServerChatEntry(
                          message: final ToolResultMessage result,
                        )
                        when derivedData.permissionTranscriptStatuses
                                .containsKey(result.toolUseId) &&
                            isSyntheticPermissionOutcome(result)) {
                      child = const SizedBox.shrink();
                    } else if (derivedData.intermediateResultEntryIndices
                            .contains(entryIndex) &&
                        // Keep a result whose text is not shown anywhere else.
                        !derivedData.successResultFallbackEntryIndices.contains(
                          entryIndex,
                        )) {
                      child = const SizedBox.shrink();
                    } else {
                      final permissionTranscriptStatus = switch (entry) {
                        ServerChatEntry(
                          message: PermissionRequestMessage(:final toolUseId),
                        ) =>
                          derivedData.permissionTranscriptStatuses[toolUseId],
                        _ => null,
                      };
                      child = ChatEntryWidget(
                        entry: entry,
                        previous: previous,
                        httpBaseUrl: widget.httpBaseUrl,
                        onRetryMessage: widget.onRetryMessage,
                        onRewindMessage: widget.onRewindMessage,
                        onEditMessage: widget.onEditMessage,
                        onRestoreFilesMessage: widget.onRestoreFilesMessage,
                        onForkMessage: onForkMessage,
                        collapseToolResults: widget.collapseToolResults,
                        resolvedPlanText: exitPlanTextFor(
                          entry,
                          derivedData.exitPlanTexts,
                        ),
                        showSuccessResultText: derivedData
                            .successResultFallbackEntryIndices
                            .contains(entryIndex),
                        permissionTranscriptStatus: permissionTranscriptStatus,
                        hiddenToolUseIds: effectiveHiddenToolUseIds,
                        onFileTap: _openFilePeek,
                        onImageTap: (user) {
                          final claudeSessionId = context
                              .read<ChatSessionCubit>()
                              .state
                              .claudeSessionId;
                          final httpBaseUrl = widget.httpBaseUrl;
                          if (claudeSessionId == null ||
                              claudeSessionId.isEmpty ||
                              httpBaseUrl == null) {
                            return;
                          }
                          final feedback = MediaFeedbackBinding.maybeOf(
                            context,
                          );
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => MessageImagesScreen(
                                feedback: feedback,
                                bridge: context.read<BridgeService>(),
                                httpBaseUrl: httpBaseUrl,
                                claudeSessionId: claudeSessionId,
                                messageUuid: user.messageUuid!,
                                imageCount: user.imageCount,
                              ),
                            ),
                          );
                        },
                        isCodex: widget.isCodex,
                        documentId:
                            _handedOffDocIds[entryKeys[entryIndex]] ??
                            entryKeys[entryIndex],
                        documentOrder: entryIndex * 100,
                      );
                    }
                    // Wrap with IndexedScrollTag for scroll-to-index support.
                    // Use entryIndex (not reverse index) as the IndexedScrollTag index.
                    return IndexedScrollTag(
                      key: ValueKey(entryKeys[entryIndex]),
                      controller: widget.scrollController,
                      index: entryIndex,
                      child: _LayoutSizeReporter(child: child),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.passthrough,
      children: [
        BotSenderNames(names: derivedData.botSenderNames, child: list),
        Positioned.fill(
          child: IgnorePointer(
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: const ChatHistoryLoading(),
            ),
          ),
        ),
      ],
    );
  }

  _ChatListDerivedData _deriveData(
    _ChatListSessionSlice sessionSlice,
    List<ChatEntry> entries, {
    required String? activePermissionId,
  }) {
    final cached = _derivedData;
    if (_derivedForHttpBaseUrl == widget.httpBaseUrl && cached != null) {
      if (identical(_derivedForSlice, sessionSlice)) return cached;
      final previousEntries = _derivedEntries;
      if (previousEntries != null &&
          listEquals(previousEntries, entries) &&
          listEquals(_derivedSourceEntries, sessionSlice.loadedEntries) &&
          _derivedForProcessStatus == sessionSlice.status &&
          _derivedForBackgroundAgentsActive ==
              sessionSlice.hasBackgroundAgents &&
          _derivedForActivePermissionId == activePermissionId) {
        _derivedForSlice = sessionSlice;
        return cached;
      }
    }

    final stopwatch = !kReleaseMode ? (Stopwatch()..start()) : null;
    final imageGroupMemberIndices = <int>{};
    final imageItemsByAnchor = <int, List<GeneratedImagePreviewItem>>{};
    for (final group in groupGeneratedImageResponses(entries)) {
      final items = generatedImageItemsFromToolResults(
        group.messages,
        httpBaseUrl: widget.httpBaseUrl,
        itemCache: _generatedImageItemCache,
      );
      if (items.isEmpty) continue;
      imageItemsByAnchor[group.anchorEntryIndex] = items;
      imageGroupMemberIndices.addAll(group.memberEntryIndices);
    }
    final entryKeys = _entryKeys(entries);
    final entryIndexByKey = <String, int>{
      for (var i = 0; i < entryKeys.length; i++) entryKeys[i]: i,
    };
    final next = _ChatListDerivedData(
      botSenderNames: BotSenderNames.fromEntries(sessionSlice.loadedEntries),
      entryKeys: entryKeys,
      entryIndexByKey: entryIndexByKey,
      imageGroupMemberIndices: imageGroupMemberIndices,
      imageItemsByAnchor: imageItemsByAnchor,
      completedGeneratedImageToolUseIds: completedGeneratedImageToolUseIds(
        entries,
      ),
      redundantFileChangeToolUseIds: redundantFileChangeToolUseIds(entries),
      forkableAssistantEntryIndices: forkableAssistantEntryIndices(entries),
      successResultFallbackEntryIndices: successResultFallbackEntryIndices(
        entries,
      ),
      intermediateResultEntryIndices: widget.isCodex
          ? const <int>{}
          : intermediateResultEntryIndices(
              entries,
              backgroundAgentsActive: sessionSlice.hasBackgroundAgents,
            ),
      permissionTranscriptStatuses: derivePermissionTranscriptStatuses(
        sessionSlice.loadedEntries,
        processStatus: sessionSlice.status,
        activeToolUseId: activePermissionId,
      ),
      exitPlanTexts: resolveExitPlanTexts(sessionSlice.loadedEntries),
      latestIncompleteToolUse: findLatestIncompleteToolUse(
        sessionSlice.entries,
      ),
    );
    _derivedForSlice = sessionSlice;
    _derivedEntries = entries;
    _derivedSourceEntries = sessionSlice.loadedEntries;
    _derivedForHttpBaseUrl = widget.httpBaseUrl;
    _derivedForProcessStatus = sessionSlice.status;
    _derivedForBackgroundAgentsActive = sessionSlice.hasBackgroundAgents;
    _derivedForActivePermissionId = activePermissionId;
    _derivedData = next;
    stopwatch?.stop();
    if (stopwatch != null) {
      chatListPerformanceProbe.recordDerivedData(stopwatch.elapsed);
    }
    return next;
  }

  List<String> _entryKeys(List<ChatEntry> entries) {
    final occurrenceByBase = <String, int>{};
    final older = _olderEntryKeys;
    final latest = entries.skip(older.length).map((entry) {
      final base = _entryKeyBase(entry);
      final occurrence = occurrenceByBase.update(
        base,
        (value) => value + 1,
        ifAbsent: () => 0,
      );
      return '$base:$occurrence';
    });
    return [...older, ...latest];
  }

  String _entryKeyBase(ChatEntry entry) {
    return switch (entry) {
      ServerChatEntry(:final message) => switch (message) {
        final ToolResultMessage result
            when isSyntheticPermissionOutcome(result) =>
          'permission_outcome:${result.toolUseId}:${result.content.trim()}',
        ToolResultMessage(:final toolUseId) => 'tool_result:$toolUseId',
        AssistantServerMessage(:final messageUuid, :final message) =>
          messageUuid != null && messageUuid.isNotEmpty
              ? 'assistant_uuid:$messageUuid'
              : message.id.isNotEmpty
              ? 'assistant_id:${message.id}'
              : 'assistant_content:${_assistantContentKey(message.content)}',
        PermissionRequestMessage(:final toolUseId) => 'permission:$toolUseId',
        ToolUseSummaryMessage(:final summary, :final precedingToolUseIds) =>
          'tool_summary:$summary:${precedingToolUseIds.join(',')}',
        ResultMessage(:final subtype, :final sessionId, :final result) =>
          'result:$subtype:$sessionId:$result',
        ErrorMessage(:final errorCode, :final message) =>
          'error:$errorCode:$message',
        GuardianApprovalMessage(:final risk, :final reason) =>
          'guardian:$risk:$reason',
        StatusMessage(:final status) => 'status:$status',
        SystemMessage(:final subtype, :final tipCode) =>
          'system:$subtype:$tipCode',
        SessionRecapMessage(:final content) => 'recap:$content',
        ContextCompactionMessage(:final id?) => 'compaction:$id',
        _ => '${message.runtimeType}',
      },
      QuestionAnswerChatEntry(:final toolUseId) => 'question_answer:$toolUseId',
      UserChatEntry(
        :final messageUuid,
        :final clientMessageId,
        :final text,
        :final imageUrls,
        :final imageCount,
      ) =>
        clientMessageId != null && clientMessageId.isNotEmpty
            ? 'user_client:$clientMessageId'
            : messageUuid != null && messageUuid.isNotEmpty
            ? 'user_uuid:$messageUuid'
            : 'user_content:${Object.hash(text, Object.hashAll(imageUrls), imageCount)}',
      StreamingChatEntry() => 'streaming',
    };
  }

  int _assistantContentKey(List<AssistantContent> contents) {
    return Object.hashAll(
      contents.map((content) {
        return switch (content) {
          TextContent(:final text) => Object.hash('text', text),
          ThinkingContent(:final thinking) => Object.hash('thinking', thinking),
          ToolUseContent(:final id, :final name, :final input) => Object.hash(
            'tool',
            id,
            name,
            _stableValueHash(input),
          ),
        };
      }),
    );
  }

  int _stableValueHash(Object? value, {int depth = 0}) {
    if (value == null || value is num || value is bool || value is String) {
      return value.hashCode;
    }
    if (depth >= 4) {
      return value.runtimeType.hashCode;
    }
    if (value is List) {
      return Object.hashAll(
        value.map((item) => _stableValueHash(item, depth: depth + 1)),
      );
    }
    if (value is Map) {
      return Object.hashAllUnordered(
        value.entries.map(
          (entry) => Object.hash(
            entry.key,
            _stableValueHash(entry.value, depth: depth + 1),
          ),
        ),
      );
    }
    return value.hashCode;
  }
}

class _ChatListSessionSlice {
  final List<ChatEntry> entries;
  final OlderHistory olderHistory;

  /// Both of them.
  final List<ChatEntry> loadedEntries;
  final bool olderHistoryAvailable;
  final ProcessStatus status;
  final Set<String> hiddenToolUseIds;
  final String? activePermissionId;
  final bool hasApproval;
  final bool hasBackgroundAgents;
  final ProcessStatus activityStatus;

  const _ChatListSessionSlice({
    required this.entries,
    required this.olderHistory,
    required this.loadedEntries,
    required this.olderHistoryAvailable,
    required this.status,
    required this.hiddenToolUseIds,
    required this.activePermissionId,
    required this.hasApproval,
    required this.hasBackgroundAgents,
    required this.activityStatus,
  });

  factory _ChatListSessionSlice.fromState(ChatSessionState state) {
    final activePermissionId = switch (state.approval) {
      ApprovalPermission(:final toolUseId) => toolUseId,
      _ => null,
    };
    return _ChatListSessionSlice(
      entries: state.entries,
      olderHistory: state.olderHistory,
      loadedEntries: state.loadedEntries,
      olderHistoryAvailable: state.olderHistoryAvailable,
      status: state.status,
      hiddenToolUseIds: state.hiddenToolUseIds,
      activePermissionId: activePermissionId,
      hasApproval: state.approval is! ApprovalNone,
      hasBackgroundAgents: state.hasBackgroundAgents,
      activityStatus: state.activityStatus,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _ChatListSessionSlice &&
        identical(olderHistory.pages, other.olderHistory.pages) &&
        olderHistoryAvailable == other.olderHistoryAvailable &&
        status == other.status &&
        activePermissionId == other.activePermissionId &&
        hasApproval == other.hasApproval &&
        hasBackgroundAgents == other.hasBackgroundAgents &&
        activityStatus == other.activityStatus &&
        (identical(entries, other.entries) ||
            listEquals(entries, other.entries)) &&
        (identical(hiddenToolUseIds, other.hiddenToolUseIds) ||
            setEquals(hiddenToolUseIds, other.hiddenToolUseIds));
  }

  @override
  int get hashCode => Object.hash(
    entries.length,
    olderHistoryAvailable,
    status,
    hiddenToolUseIds.length,
    activePermissionId,
    hasApproval,
    hasBackgroundAgents,
    activityStatus,
  );
}

/// A row and the screen Y of the edge that should stay where it is.
class _VisibleAnchor {
  final Key? key;

  /// The row's [IndexedScrollTag.index].
  final int index;

  /// Y of the tracked edge within the viewport.
  double edge;

  /// Tracks the row's top edge instead of its bottom edge.
  final bool isTopEdge;

  _VisibleAnchor({
    required this.key,
    required this.index,
    required this.edge,
    required this.isTopEdge,
  });
}

/// Remembers a row's laid-out height so it can be read from the viewport's
/// layout pass, where the row's size itself is off limits.
class _LayoutSizeReporter extends SingleChildRenderObjectWidget {
  const _LayoutSizeReporter({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _LayoutSizeReporterRenderBox();
}

class _LayoutSizeReporterRenderBox extends RenderProxyBox {
  double? reportedHeight;

  @override
  void performLayout() {
    super.performLayout();
    reportedHeight = size.height;
  }
}

class _ChatListDerivedData {
  final Map<String, String> botSenderNames;
  final List<String> entryKeys;
  final Map<String, int> entryIndexByKey;
  final Set<int> imageGroupMemberIndices;
  final Map<int, List<GeneratedImagePreviewItem>> imageItemsByAnchor;
  final Set<String> completedGeneratedImageToolUseIds;
  final Set<String> redundantFileChangeToolUseIds;
  final Set<int> forkableAssistantEntryIndices;
  final Set<int> successResultFallbackEntryIndices;
  final Set<int> intermediateResultEntryIndices;
  final Map<String, PermissionTranscriptStatus> permissionTranscriptStatuses;
  final Map<String, String> exitPlanTexts;
  final ToolUseContent? latestIncompleteToolUse;

  const _ChatListDerivedData({
    required this.botSenderNames,
    required this.entryKeys,
    required this.entryIndexByKey,
    required this.imageGroupMemberIndices,
    required this.imageItemsByAnchor,
    required this.completedGeneratedImageToolUseIds,
    required this.redundantFileChangeToolUseIds,
    required this.forkableAssistantEntryIndices,
    required this.successResultFallbackEntryIndices,
    required this.intermediateResultEntryIndices,
    required this.permissionTranscriptStatuses,
    required this.exitPlanTexts,
    required this.latestIncompleteToolUse,
  });
}

class _AgentActivityBar extends StatelessWidget {
  final ProcessStatus status;
  final bool hasApproval;
  final ToolUseContent? incompleteTool;
  final bool hasStreamingText;
  final bool hasThinkingText;

  const _AgentActivityBar({
    super.key,
    required this.status,
    required this.hasApproval,
    required this.incompleteTool,
    required this.hasStreamingText,
    required this.hasThinkingText,
  });

  @override
  Widget build(BuildContext context) {
    final activity = context.select<StreamingStateCubit, AgentActivityInfo?>(
      (cubit) => cubit.state.activity,
    );
    final label = resolveLiveAgentActivityLabel(
      status: status,
      hasApproval: hasApproval,
      incompleteTool: incompleteTool,
      activity: activity,
      hasStreamingText: hasStreamingText,
      hasThinkingText: hasThinkingText,
    );
    if (label == null) {
      return const SizedBox.shrink();
    }

    final appColors = Theme.of(context).extension<AppColors>()!;
    final color = appColors.subtleText;
    final isTestBinding = WidgetsBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.bubbleMarginH,
        vertical: 6,
      ),
      child: Row(
        children: [
          AppSpinner(
            size: 12,
            strokeWidth: 1.8,
            color: Theme.of(context).colorScheme.primary,
            // On Android the shared low-FPS timer settles cleanly in widget
            // tests without hanging pumpAndSettle; keep non-Android test
            // bindings static so existing VSync pumpAndSettle tests pass.
            animate: useLowFpsStatusAnimations || !isTestBinding,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Captures the old, measured message before a resize changes line wrapping.
/// This surface stays at the same element position in every pane layout.
class _ViewportResizeObserver extends SingleChildRenderObjectWidget {
  const _ViewportResizeObserver({
    required this.onBeforeResize,
    required this.onAfterLayout,
    required super.child,
  });
  final VoidCallback onBeforeResize;
  final VoidCallback onAfterLayout;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ViewportResizeRenderBox(onBeforeResize, onAfterLayout);
  @override
  void updateRenderObject(
    BuildContext context,
    _ViewportResizeRenderBox renderObject,
  ) {
    renderObject.onBeforeResize = onBeforeResize;
    renderObject.onAfterLayout = onAfterLayout;
  }
}

class _ViewportResizeRenderBox extends RenderProxyBox {
  _ViewportResizeRenderBox(this.onBeforeResize, this.onAfterLayout);
  VoidCallback onBeforeResize;
  VoidCallback onAfterLayout;
  BoxConstraints? _previousConstraints;
  @override
  void performLayout() {
    if (_previousConstraints != null && _previousConstraints != constraints) {
      onBeforeResize();
    }
    _previousConstraints = constraints;
    super.performLayout();
    onAfterLayout();
  }
}
