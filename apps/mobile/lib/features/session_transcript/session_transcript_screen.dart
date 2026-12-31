import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:markdown_kit/markdown_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/chat_display_filter.dart';
import '../../models/messages.dart';
import '../../models/subagent_ref.dart';
import '../../providers/bridge_cubits.dart';
import '../../services/bridge_service.dart';
import '../../widgets/indexed_scroll_controller.dart';
import '../../widgets/markdown/ccpocket_markdown.dart';
import '../../widgets/bubbles/bot_sender_names.dart';
import '../../widgets/message_bubble.dart';
import '../../widgets/workspace_pane_chrome.dart';
import '../chat_session/lite_mode_projection.dart';
import '../chat_session/permission_transcript.dart';
import '../chat_session/state/chat_session_cubit.dart';
import '../chat_session/widgets/chat_message_list.dart'
    show
        intermediateResultEntryIndices,
        redundantFileChangeToolUseIds,
        successResultFallbackEntryIndices;
import '../chat_session/widgets/message_navigation.dart';
import '../file_peek/file_path_syntax.dart';
import '../file_peek/file_peek_sheet.dart';
import '../file_peek/local_file_actions.dart';
import '../generated_image_preview/generated_image_preview_item.dart';
import '../generated_image_preview/generated_image_preview_mapper.dart';
import '../generated_image_preview/generated_image_response_grouping.dart';
import '../generated_image_preview/widgets/generated_image_chat_group.dart';
import '../media_feedback/media_feedback_scope.dart';
import '../message_images/message_images_screen.dart';
import 'state/session_transcript_cubit.dart';
import 'state/session_transcript_state.dart';
import '../../utils/exit_plan_text.dart';

/// Opens the read-only full transcript of [sessionId].
void openSessionTranscript(
  BuildContext context, {
  required String sessionId,
  required bool untilLatestCompaction,
  required String? httpBaseUrl,
  required bool isCodex,
  required bool liteMode,
  ChatDisplayFilter? displayFilter,
  String? projectPath,
  String? claudeSessionId,
  ValueChanged<String>? onFilePeekOpened,
  FileListCubit? fileListCubit,
  MediaFeedbackBinding? mediaFeedbackBinding,
}) {
  final bridge = context.read<BridgeService>();
  final effectiveFileListCubit =
      fileListCubit ?? context.read<FileListCubit?>();
  final chat = context.read<ChatSessionCubit?>();
  final effectiveMediaFeedback =
      mediaFeedbackBinding ?? MediaFeedbackBinding.maybeOf(context);
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) {
        Widget screen = SessionTranscriptScreen(
          httpBaseUrl: httpBaseUrl,
          isCodex: isCodex,
          liteMode: liteMode,
          displayFilter: displayFilter,
          projectPath: projectPath,
          claudeSessionId: claudeSessionId,
          onFilePeekOpened: onFilePeekOpened,
        );
        if (effectiveMediaFeedback != null) {
          screen = MediaFeedbackScope(
            binding: effectiveMediaFeedback,
            child: screen,
          );
        }
        return MultiBlocProvider(
          providers: [
            BlocProvider(
              create: (_) => SessionTranscriptCubit(
                messages: bridge.messages,
                send: bridge.send,
                sessionId: sessionId,
                untilLatestCompaction: untilLatestCompaction,
                chat: chat,
              )..load(),
            ),
            if (effectiveFileListCubit != null)
              BlocProvider<FileListCubit>.value(value: effectiveFileListCubit),
          ],
          child: screen,
        );
      },
    ),
  );
}

/// Opens the read-only conversation of a sub-agent of [session].
void openSubagentTranscript(
  BuildContext context, {
  required ChatSessionCubit session,
  required SubagentRef subagent,
}) {
  final bridge = context.read<BridgeService>();
  final fileListCubit = context.read<FileListCubit?>();
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => MultiBlocProvider(
        providers: [
          BlocProvider(
            create: (_) => SessionTranscriptCubit(
              messages: bridge.messages,
              send: bridge.send,
              sessionId: session.sessionId,
              untilLatestCompaction: false,
              chat: session,
              subagent: subagent,
              isWorking: () => session.mayRunSubagents,
            )..load(),
          ),
          if (fileListCubit != null)
            BlocProvider<FileListCubit>.value(value: fileListCubit),
        ],
        child: SessionTranscriptScreen(
          httpBaseUrl: bridge.httpBaseUrl,
          isCodex: session.isCodex,
          liteMode: false,
          projectPath: session.state.projectPath,
        ),
      ),
    ),
  );
}

/// Earlier messages of a session, including those summarized by context
/// compaction or dropped from the live history window.
class SessionTranscriptScreen extends StatelessWidget {
  const SessionTranscriptScreen({
    super.key,
    required this.httpBaseUrl,
    required this.isCodex,
    required this.liteMode,
    this.displayFilter,
    this.projectPath,
    this.claudeSessionId,
    this.onFilePeekOpened,
    this.onFileTap,
  });

  final String? httpBaseUrl;
  final bool isCodex;
  final bool liteMode;
  final ChatDisplayFilter? displayFilter;
  final String? projectPath;
  final String? claudeSessionId;
  final ValueChanged<String>? onFilePeekOpened;
  final FilePathTapCallback? onFileTap;

  @override
  Widget build(BuildContext context) {
    final chrome = resolveStandalonePaneChrome(context);
    final l = AppLocalizations.of(context);
    final cubit = context.read<SessionTranscriptCubit>();
    final subagent = cubit.subagent;
    return Scaffold(
      appBar: chrome.wrapAppBar(
        AppBar(
          title: Text(
            subagent == null
                ? l.transcriptTitle
                : subagent.title ?? l.subagentTitle,
          ),
          actions: [
            if (subagent != null)
              IconButton(
                key: const ValueKey('subagent_refresh_button'),
                icon: const Icon(Icons.refresh),
                tooltip: l.refresh,
                onPressed: cubit.refresh,
              ),
          ],
        ),
      ),
      body: BlocBuilder<SessionTranscriptCubit, SessionTranscriptState>(
        builder: (context, state) => switch (state.status) {
          SessionTranscriptStatus.loading => const Center(
            child: CircularProgressIndicator(),
          ),
          SessionTranscriptStatus.failed => _TranscriptMessage(
            text: AppLocalizations.of(context).transcriptLoadFailed,
            task: subagent?.task,
            onRetry: context.read<SessionTranscriptCubit>().load,
          ),
          SessionTranscriptStatus.bridgeUpdateRequired => _TranscriptMessage(
            text: subagent == null
                ? l.transcriptBridgeUpdate
                : l.subagentBridgeUpdate,
          ),
          SessionTranscriptStatus.subagentNotFound => _TranscriptMessage(
            text: l.subagentNotFound,
            task: subagent?.task,
          ),
          SessionTranscriptStatus.loaded => _TranscriptList(
            state: state,
            httpBaseUrl: httpBaseUrl,
            isCodex: isCodex,
            displayFilter:
                displayFilter ??
                (liteMode
                    ? ChatDisplayFilter.recommended
                    : ChatDisplayFilter.all),
            projectPath: projectPath,
            claudeSessionId: claudeSessionId,
            onFilePeekOpened: onFilePeekOpened,
            onFileTap: onFileTap,
          ),
        },
      ),
    );
  }
}

class _TranscriptList extends StatefulWidget {
  const _TranscriptList({
    required this.state,
    required this.httpBaseUrl,
    required this.isCodex,
    required this.displayFilter,
    this.projectPath,
    this.claudeSessionId,
    this.onFilePeekOpened,
    this.onFileTap,
  });

  final SessionTranscriptState state;
  final String? httpBaseUrl;
  final bool isCodex;
  final ChatDisplayFilter displayFilter;
  final String? projectPath;
  final String? claudeSessionId;
  final ValueChanged<String>? onFilePeekOpened;
  final FilePathTapCallback? onFileTap;

  @override
  State<_TranscriptList> createState() => _TranscriptListState();
}

class _TranscriptListState extends State<_TranscriptList> {
  final _generatedImageItemCache =
      <GeneratedImageItemCacheKey, GeneratedImagePreviewItem>{};
  final _controller = IndexedScrollController();
  late final _navigation = MessageNavigation(_controller)
    ..buttonsVisible.addListener(_onNavigationVisibilityChanged);

  void _onNavigationVisibilityChanged() => setState(() {});

  @override
  void initState() {
    super.initState();
    final cubit = context.read<SessionTranscriptCubit>();
    if (cubit.subagent == null) return;
    _controller.addListener(() => cubit.holdRefresh = _controller.offset > 80);
  }

  @override
  void dispose() {
    _navigation.dispose();
    _controller.dispose();
    super.dispose();
  }

  List<ChatEntry>? _cachedSourceEntries;
  ChatDisplayFilter? _cachedFilter;
  String? _cachedHttpBaseUrl;
  bool? _cachedIsCodex;
  _TranscriptDerivedData? _derivedData;

  _TranscriptDerivedData _deriveData() {
    final source = widget.state.entries;
    final cached = _derivedData;
    if (cached != null &&
        _cachedFilter == widget.displayFilter &&
        _cachedHttpBaseUrl == widget.httpBaseUrl &&
        _cachedIsCodex == widget.isCodex &&
        (identical(_cachedSourceEntries, source) ||
            listEquals(_cachedSourceEntries, source))) {
      return cached;
    }

    final rawEntries = widget.displayFilter.isFiltered
        ? liteModeEntries(source, filter: widget.displayFilter)
        : source;
    final imageGroupMemberIndices = <int>{};
    final imageItemsByAnchor = <int, List<GeneratedImagePreviewItem>>{};
    for (final group in groupGeneratedImageResponses(rawEntries)) {
      final items = generatedImageItemsFromToolResults(
        group.messages,
        httpBaseUrl: widget.httpBaseUrl,
        itemCache: _generatedImageItemCache,
      );
      if (items.isEmpty) continue;
      imageItemsByAnchor[group.anchorEntryIndex] = items;
      imageGroupMemberIndices.addAll(group.memberEntryIndices);
    }

    final hiddenToolUseIds = {
      ...redundantFileChangeToolUseIds(rawEntries),
      ...completedGeneratedImageToolUseIds(rawEntries),
    };
    final successFallbackIndices = successResultFallbackEntryIndices(
      rawEntries,
    );
    final intermediateResultIndices = widget.isCodex
        ? const <int>{}
        : intermediateResultEntryIndices(
            rawEntries,
            backgroundAgentsActive: false,
          );
    final permissionStatuses = derivePermissionTranscriptStatuses(
      source,
      processStatus: ProcessStatus.idle,
      activeToolUseId: null,
    );
    final exitPlanTexts = resolveExitPlanTexts(source);

    final rows = <_TranscriptRow>[];
    ChatEntry? previousEntry;
    for (var i = 0; i < rawEntries.length; i++) {
      final imageItems = imageItemsByAnchor[i];
      if (imageItems != null) {
        rows.add(_TranscriptGeneratedImagesRow(items: imageItems));
        continue;
      }
      if (imageGroupMemberIndices.contains(i)) continue;

      final entry = rawEntries[i];
      if (entry case ServerChatEntry(message: final ToolResultMessage result)
          when permissionStatuses.containsKey(result.toolUseId) &&
              isSyntheticPermissionOutcome(result)) {
        continue;
      }
      if (intermediateResultIndices.contains(i) &&
          !successFallbackIndices.contains(i)) {
        continue;
      }
      if (entry case ServerChatEntry(:final message)
          when !ServerMessageWidget.isVisible(
            message,
            hiddenToolUseIds: hiddenToolUseIds,
          )) {
        continue;
      }

      final permissionStatus = switch (entry) {
        ServerChatEntry(message: PermissionRequestMessage(:final toolUseId)) =>
          permissionStatuses[toolUseId],
        _ => null,
      };
      rows.add(
        _TranscriptEntryRow(
          entry: entry,
          previous: previousEntry,
          resolvedPlanText: exitPlanTextFor(entry, exitPlanTexts),
          showSuccessResultText: successFallbackIndices.contains(i),
          permissionTranscriptStatus: permissionStatus,
        ),
      );
      previousEntry = entry;
    }

    final next = _TranscriptDerivedData(
      botSenderNames: BotSenderNames.fromEntries(source),
      rows: List.unmodifiable(rows),
      hiddenToolUseIds: Set.unmodifiable(hiddenToolUseIds),
    );
    _cachedSourceEntries = source;
    _cachedFilter = widget.displayFilter;
    _cachedHttpBaseUrl = widget.httpBaseUrl;
    _cachedIsCodex = widget.isCodex;
    _derivedData = next;
    return next;
  }

  FilePathTapCallback? _effectiveFileTap() {
    if (widget.onFileTap != null) return widget.onFileTap;
    final projectPath = widget.projectPath;
    if (projectPath == null || projectPath.isEmpty) return null;
    return _openFilePeek;
  }

  void _openFilePeek(String filePath) {
    final projectPath = widget.projectPath;
    if (projectPath == null || projectPath.isEmpty) return;
    final bridge = context.read<BridgeService?>();
    if (bridge == null) return;
    openFilePeek(
      context,
      bridge: bridge,
      projectPath: projectPath,
      filePath: filePath,
      projectFiles: context.read<FileListCubit?>()?.state ?? const [],
      onResolvedFilePath: widget.onFilePeekOpened,
    );
  }

  void _showFileLinkContextMenu(String filePath, Offset globalPosition) {
    final projectPath = widget.projectPath;
    if (projectPath == null ||
        projectPath.isEmpty ||
        widget.onFileTap != null) {
      return;
    }
    final bridge = context.read<BridgeService?>();
    if (bridge == null) return;
    unawaited(
      showLocalFileContextMenu(
        context: context,
        bridge: bridge,
        projectPath: projectPath,
        filePath: filePath,
        projectFiles: context.read<FileListCubit?>()?.state ?? const [],
        position: globalPosition,
        onResolvedFilePath: widget.onFilePeekOpened,
      ),
    );
  }

  void Function(UserChatEntry)? _effectiveImageTap() {
    final claudeSessionId = widget.claudeSessionId;
    final httpBaseUrl = widget.httpBaseUrl;
    if (claudeSessionId == null ||
        claudeSessionId.isEmpty ||
        httpBaseUrl == null) {
      return null;
    }
    return (user) => _openMessageImages(
      user,
      claudeSessionId: claudeSessionId,
      httpBaseUrl: httpBaseUrl,
    );
  }

  void _openMessageImages(
    UserChatEntry user, {
    required String claudeSessionId,
    required String httpBaseUrl,
  }) {
    final messageUuid = user.messageUuid;
    if (messageUuid == null || messageUuid.isEmpty) return;
    final bridge = context.read<BridgeService?>();
    if (bridge == null) return;
    final feedback = MediaFeedbackBinding.maybeOf(context);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MessageImagesScreen(
          feedback: feedback,
          bridge: bridge,
          httpBaseUrl: httpBaseUrl,
          claudeSessionId: claudeSessionId,
          messageUuid: messageUuid,
          imageCount: user.imageCount,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final derived = _deriveData();
    final rows = derived.rows;
    if (rows.isEmpty && !widget.state.hasOlder) {
      return _TranscriptMessage(
        text: AppLocalizations.of(context).transcriptEmpty,
      );
    }
    final onFileTap = _effectiveFileTap();
    final onImageTap = _effectiveImageTap();
    final headerCount = widget.state.hasOlder ? 1 : 0;
    final count = rows.length + headerCount;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottomPadding = _navigation.configure(
      [
        if (headerCount > 0) null,
        for (final row in rows) row is _TranscriptEntryRow ? row.entry : null,
      ],
      8,
      safeBottom: safeBottom,
      allowCompactClearance: switch (rows.lastOrNull) {
        _TranscriptEntryRow(showSuccessResultText: false) => true,
        _ => false,
      },
    );
    // Open at the newest loaded row and keep it in place as older pages arrive.
    final list = CcpocketSelectionScope(
      allowCrossDocumentSelection: false,
      isPlainTextDocument: (id) =>
          id.startsWith('user_') || id.startsWith('plain:'),
      autoscroll: MarkdownSelectionAutoscrollConfig(
        bottomPad: bottomPadding,
        useHostUnionGate: false,
      ),
      onFileLinkContextMenu:
          widget.onFileTap == null && (widget.projectPath?.isNotEmpty ?? false)
          ? _showFileLinkContextMenu
          : null,
      child: ListView.builder(
        key: const ValueKey('session_transcript_list'),
        controller: _controller,
        reverse: true,
        padding: EdgeInsets.only(top: 8, bottom: bottomPadding),
        itemCount: count,
        itemBuilder: (context, index) {
          final rowIndex = count - 1 - index - headerCount;
          return IndexedScrollTag(
            controller: _controller,
            index: count - 1 - index,
            child: rowIndex < 0
                ? _LoadOlderButton(state: widget.state)
                : switch (rows[rowIndex]) {
                    _TranscriptGeneratedImagesRow(:final items) =>
                      GeneratedImageChatGroup(items: items),
                    _TranscriptEntryRow(
                      :final entry,
                      :final previous,
                      :final resolvedPlanText,
                      :final showSuccessResultText,
                      :final permissionTranscriptStatus,
                    ) =>
                      ChatEntryWidget(
                        entry: entry,
                        previous: previous,
                        httpBaseUrl: widget.httpBaseUrl,
                        resolvedPlanText: resolvedPlanText,
                        showSuccessResultText: showSuccessResultText,
                        permissionTranscriptStatus: permissionTranscriptStatus,
                        hiddenToolUseIds: derived.hiddenToolUseIds,
                        onFileTap: onFileTap,
                        onImageTap: onImageTap,
                        isCodex: widget.isCodex,
                        documentId:
                            '${entry is UserChatEntry ? 'user_' : 'transcript_'}$rowIndex',
                        documentOrder: rowIndex * 100,
                      ),
                  },
          );
        },
      ),
    );
    return BotSenderNames(
      names: derived.botSenderNames,
      child: Stack(
        fit: StackFit.expand,
        children: [
          NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _navigation.schedule();
              return false;
            },
            child: list,
          ),
          Positioned(
            right: 12,
            bottom: messageNavigationBottomMargin + safeBottom,
            child: MessageNavigationButtons(navigation: _navigation),
          ),
        ],
      ),
    );
  }
}

class _TranscriptDerivedData {
  final Map<String, String> botSenderNames;
  const _TranscriptDerivedData({
    required this.botSenderNames,
    required this.rows,
    required this.hiddenToolUseIds,
  });

  final List<_TranscriptRow> rows;
  final Set<String> hiddenToolUseIds;
}

sealed class _TranscriptRow {
  const _TranscriptRow();
}

class _TranscriptEntryRow extends _TranscriptRow {
  const _TranscriptEntryRow({
    required this.entry,
    required this.previous,
    required this.resolvedPlanText,
    required this.showSuccessResultText,
    required this.permissionTranscriptStatus,
  });

  final ChatEntry entry;
  final ChatEntry? previous;
  final String? resolvedPlanText;
  final bool showSuccessResultText;
  final PermissionTranscriptStatus? permissionTranscriptStatus;
}

class _TranscriptGeneratedImagesRow extends _TranscriptRow {
  const _TranscriptGeneratedImagesRow({required this.items});

  final List<GeneratedImagePreviewItem> items;
}

class _LoadOlderButton extends StatelessWidget {
  const _LoadOlderButton({required this.state});

  final SessionTranscriptState state;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: state.loadingOlder
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : TextButton.icon(
                key: const ValueKey('transcript_load_older_button'),
                onPressed: context.read<SessionTranscriptCubit>().loadOlder,
                icon: Icon(
                  state.olderFailed ? Icons.refresh : Icons.expand_less,
                ),
                label: Text(
                  state.olderFailed
                      ? l.transcriptLoadFailed
                      : l.transcriptLoadOlder,
                ),
              ),
      ),
    );
  }
}

class _TranscriptMessage extends StatelessWidget {
  const _TranscriptMessage({required this.text, this.task, this.onRetry});

  final String text;

  /// What a sub-agent was asked to do: its card no longer unfolds to show it.
  final String? task;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, textAlign: TextAlign.center),
            if (task case final task?) ...[
              const SizedBox(height: 24),
              SelectableText(
                task,
                key: const ValueKey('subagent_task'),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (onRetry case final retry?) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('transcript_retry_button'),
                onPressed: retry,
                icon: const Icon(Icons.refresh),
                label: Text(AppLocalizations.of(context).retry),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
