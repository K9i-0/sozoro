import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../models/messages.dart';
import '../../../models/subagent_ref.dart';
import '../../../services/chat_message_handler.dart';
import '../../chat_session/state/chat_session_cubit.dart';
import 'session_transcript_state.dart';

/// Pages the full session transcript (`get_session_transcript`) for the
/// read-only transcript screen. Only an intact timeline can safely stop at
/// compaction. A trimmed timeline needs the entire tail after that point too.
///
/// With [subagent] it pages the conversation of that sub-agent instead
/// (`get_subagent_transcript`), and reads it again while [isWorking].
class SessionTranscriptCubit extends Cubit<SessionTranscriptState> {
  SessionTranscriptCubit({
    required Stream<ServerMessage> messages,
    required this.send,
    required this.sessionId,
    required this.untilLatestCompaction,
    this.pageSize = 200,
    this.timeout = const Duration(seconds: 30),
    this.chat,
    this.subagent,
    this.isWorking,
    this.refreshInterval = const Duration(seconds: 3),
  }) : super(const SessionTranscriptState()) {
    _subscription = messages.listen(_onMessage);
    if (subagent != null) {
      _refreshTimer = Timer.periodic(refreshInterval, (_) => _onRefreshTick());
    }
  }

  final String sessionId;
  final bool untilLatestCompaction;
  final int pageSize;
  final Duration timeout;

  /// The chat the transcript belongs to; opens the sub-agents in it.
  final ChatSessionCubit? chat;
  final SubagentRef? subagent;
  final bool Function()? isWorking;
  final Duration refreshInterval;

  /// Set while the reader looks at older rows: new ones would move them.
  bool holdRefresh = false;
  final void Function(ClientMessage) send;
  late final StreamSubscription<ServerMessage> _subscription;

  String? _pendingRequestId;
  bool _pendingIsOlder = false;
  bool _pendingIsRefresh = false;

  /// A refresh by the timer, not one the reader asked for.
  bool _pendingIsAutomatic = false;
  Timer? _refreshTimer;

  /// The agents store the end of a conversation a moment after it ended.
  static const _refreshesAfterWork = 2;
  int _refreshesLeft = _refreshesAfterWork;
  int _loadedTotal = 0;
  List<PastMessage> _newestRows = const [];
  PastMessage? _firstLoaded;
  bool _restartOnRetry = false;
  Timer? _timeoutTimer;
  // A slow response can outlive the route that requested it.
  static int _requestCounter = 0;

  void load() {
    _firstLoaded = null;
    _restartOnRetry = false;
    emit(const SessionTranscriptState());
    _request(older: false);
  }

  void loadOlder() {
    if (!state.hasOlder || state.loadingOlder) return;
    // A refresh can wait, the reader's own request cannot.
    if (_pendingRequestId != null) {
      if (!_pendingIsRefresh) return;
      _finish();
    }
    if (_restartOnRetry) {
      load();
      return;
    }
    emit(state.copyWith(loadingOlder: true, olderFailed: false));
    _request(older: true);
  }

  void _onRefreshTick() {
    final working = isWorking?.call() ?? false;
    if (working) {
      _refreshesLeft = _refreshesAfterWork;
    } else if (_refreshesLeft == 0) {
      return;
    }
    if (holdRefresh || _pendingRequestId != null) return;
    if (!working) _refreshesLeft--;
    refresh();
    _pendingIsAutomatic = _pendingRequestId != null;
  }

  /// Reads the end of the conversation again and keeps what is shown until
  /// the answer arrives.
  void refresh() {
    if (_pendingRequestId != null) {
      // The reader now waits for the one on its way.
      _pendingIsAutomatic = false;
      return;
    }
    switch (state.status) {
      case SessionTranscriptStatus.loaded ||
          SessionTranscriptStatus.subagentNotFound:
        _request(older: false, refresh: true);
      default:
        break;
    }
  }

  void _request({required bool older, bool refresh = false}) {
    final requestId =
        '$sessionTranscriptRequestIdPrefix$sessionId-${++_requestCounter}';
    _pendingRequestId = requestId;
    _pendingIsOlder = older;
    _pendingIsRefresh = refresh;
    _pendingIsAutomatic = false;
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(timeout, _fail);
    if (subagent case final subagent?) {
      send(
        ClientMessage.getSubagentTranscript(
          sessionId: sessionId,
          requestId: requestId,
          agentId: subagent.agentId,
          toolUseId: subagent.toolUseId,
          beforeIndex: older ? state.startIndex + 1 : null,
          // A refresh covers the rows on screen and those added since.
          limit: older
              ? pageSize + 1
              : pageSize + (refresh ? _loadedTotal - state.startIndex : 0),
        ),
      );
      return;
    }
    send(
      ClientMessage.getSessionTranscript(
        sessionId: sessionId,
        requestId: requestId,
        // Include the first already loaded row. An active provider can
        // regroup old rows while the user is reading a page.
        beforeIndex: older ? state.startIndex + 1 : null,
        untilLatestCompaction: !older && untilLatestCompaction,
        limit: older ? pageSize + 1 : pageSize,
      ),
    );
  }

  void _onMessage(ServerMessage message) {
    final requestId = _pendingRequestId;
    if (requestId == null) return;
    switch (message) {
      case SessionTranscriptMessage()
          when message.requestId == requestId && message.sessionId == sessionId:
        if (message.startIndex < 0 ||
            message.messages.length != message.endIndex - message.startIndex ||
            (message.messages.isEmpty && message.startIndex > 0)) {
          _fail();
          return;
        }
        if (_pendingIsOlder) {
          if (message.endIndex != state.startIndex + 1 ||
              message.startIndex >= state.startIndex ||
              message.messages.isEmpty) {
            _restartOnRetry = message.total <= state.startIndex;
            _fail();
            return;
          }
          if (!_sameRow(_firstLoaded, message.messages.last)) {
            // Indices have shifted. Keep the displayed page until the user
            // retries, then start with a fresh range instead of splicing it.
            _restartOnRetry = true;
            _fail();
            return;
          }
        }
        _finish();
        if (_pendingIsAutomatic && holdRefresh) {
          // The reader has scrolled up since. Ask again once they are back.
          if (_refreshesLeft == 0) _refreshesLeft = 1;
          return;
        }
        _applyPage(message);
      case ErrorMessage(
        errorCode: 'unsupported_message',
        message: 'get_session_transcript' || 'get_subagent_transcript',
      ):
        _finish();
        emit(
          state.copyWith(
            status: SessionTranscriptStatus.bridgeUpdateRequired,
            loadingOlder: false,
          ),
        );
      case ErrorMessage(errorCode: 'subagent_not_found')
          when message.requestId == requestId:
        _finish();
        // Also for rows on screen: the Bridge can find out that they belong
        // to another sub-agent.
        _loadedTotal = 0;
        _newestRows = const [];
        // The list that would end this is gone.
        holdRefresh = false;
        emit(
          const SessionTranscriptState(
            status: SessionTranscriptStatus.subagentNotFound,
          ),
        );
      case ErrorMessage() when message.requestId == requestId:
        _fail();
      default:
        break;
    }
  }

  bool _sameRow(PastMessage? a, PastMessage b) {
    if (a == null ||
        a.role != b.role ||
        a.uuid != b.uuid ||
        a.toolUseId != b.toolUseId ||
        a.content.length != b.content.length ||
        a.compaction?.summary != b.compaction?.summary ||
        a.recap?.content != b.recap?.content) {
      return false;
    }
    for (var i = 0; i < a.content.length; i++) {
      final same = switch ((a.content[i], b.content[i])) {
        (TextContent a, TextContent b) => a.text == b.text,
        (ToolUseContent a, ToolUseContent b) => a.id == b.id,
        (ThinkingContent a, ThinkingContent b) => a.thinking == b.thinking,
        _ => false,
      };
      if (!same) return false;
    }
    return true;
  }

  static const _deepEquality = DeepCollectionEquality();

  bool _isUnchanged(PastMessage a, PastMessage b) {
    Iterable<Map<String, dynamic>> inputs(PastMessage row) =>
        row.content.whereType<ToolUseContent>().map((tool) => tool.input);
    return _sameRow(a, b) &&
        a.toolResultContent == b.toolResultContent &&
        _deepEquality.equals(inputs(a).toList(), inputs(b).toList());
  }

  void _applyPage(SessionTranscriptMessage page) {
    var startIndex = page.startIndex;
    var rows = _pendingIsOlder
        ? page.messages.sublist(0, page.messages.length - 1)
        : page.messages;
    if (_pendingIsRefresh) {
      // The Bridge limits the size of a page. When the rows on screen do not
      // fit in one any more, the first of them go back behind "Load older".
      final older = state.startIndex - page.startIndex;
      if (older > 0 && older < rows.length) {
        rows = rows.sublist(older);
        startIndex = state.startIndex;
      }
      // Rebuilding the rows would drop a text selection.
      if (state.status == SessionTranscriptStatus.loaded &&
          startIndex == state.startIndex &&
          rows.length == _newestRows.length &&
          rows.indexed.every(
            (row) => _isUnchanged(_newestRows[row.$1], row.$2),
          )) {
        return;
      }
    }
    if (!_pendingIsOlder) {
      _loadedTotal = page.total;
      _newestRows = rows;
    }
    _firstLoaded = rows.firstOrNull;
    final pageEntries = ChatMessageHandler()
        .handle(
          PastHistoryMessage(claudeSessionId: '', messages: rows),
          isBackground: true,
        )
        .entriesToPrepend;
    final task = switch (subagent) {
      SubagentRef(conversationHasTask: false, :final task)
          when startIndex == 0 =>
        task,
      _ => null,
    };
    emit(
      state.copyWith(
        status: SessionTranscriptStatus.loaded,
        entries: [
          if (task != null)
            UserChatEntry(
              task,
              status: MessageStatus.sent,
              timestamp: pageEntries.firstOrNull?.timestamp,
            ),
          ...pageEntries,
          if (_pendingIsOlder) ...state.entries,
        ],
        startIndex: startIndex,
        loadingOlder: false,
        olderFailed: false,
      ),
    );
  }

  void _fail() {
    final wasOlder = _pendingIsOlder;
    final wasRefresh = _pendingIsRefresh;
    _finish();
    // What is shown stays; the next refresh tries again.
    if (isClosed || wasRefresh) return;
    if (wasOlder && state.status == SessionTranscriptStatus.loaded) {
      emit(state.copyWith(loadingOlder: false, olderFailed: true));
    } else {
      emit(state.copyWith(status: SessionTranscriptStatus.failed));
    }
  }

  void _finish() {
    _pendingRequestId = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
  }

  @override
  Future<void> close() {
    _refreshTimer?.cancel();
    _timeoutTimer?.cancel();
    _subscription.cancel();
    return super.close();
  }
}
