import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../models/messages.dart';
import '../../../services/chat_message_handler.dart';
import 'session_transcript_state.dart';

/// Pages the full session transcript (`get_session_transcript`) for the
/// read-only transcript screen. Only an intact timeline can safely stop at
/// compaction. A trimmed timeline needs the entire tail after that point too.
class SessionTranscriptCubit extends Cubit<SessionTranscriptState> {
  SessionTranscriptCubit({
    required Stream<ServerMessage> messages,
    required this.send,
    required this.sessionId,
    required this.untilLatestCompaction,
    this.pageSize = 200,
    this.timeout = const Duration(seconds: 30),
  }) : super(const SessionTranscriptState()) {
    _subscription = messages.listen(_onMessage);
  }

  final String sessionId;
  final bool untilLatestCompaction;
  final int pageSize;
  final Duration timeout;
  final void Function(ClientMessage) send;
  late final StreamSubscription<ServerMessage> _subscription;

  String? _pendingRequestId;
  bool _pendingIsOlder = false;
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
    if (!state.hasOlder || state.loadingOlder || _pendingRequestId != null) {
      return;
    }
    if (_restartOnRetry) {
      load();
      return;
    }
    emit(state.copyWith(loadingOlder: true, olderFailed: false));
    _request(older: true);
  }

  void _request({required bool older}) {
    final requestId =
        '$sessionTranscriptRequestIdPrefix$sessionId-${++_requestCounter}';
    _pendingRequestId = requestId;
    _pendingIsOlder = older;
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(timeout, _fail);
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
        _applyPage(message);
      case ErrorMessage(
        errorCode: 'unsupported_message',
        message: 'get_session_transcript',
      ):
        _finish();
        emit(
          state.copyWith(
            status: SessionTranscriptStatus.bridgeUpdateRequired,
            loadingOlder: false,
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

  void _applyPage(SessionTranscriptMessage page) {
    final rows = _pendingIsOlder
        ? page.messages.sublist(0, page.messages.length - 1)
        : page.messages;
    _firstLoaded = rows.firstOrNull;
    final pageEntries = ChatMessageHandler()
        .handle(
          PastHistoryMessage(claudeSessionId: '', messages: rows),
          isBackground: true,
        )
        .entriesToPrepend;
    emit(
      state.copyWith(
        status: SessionTranscriptStatus.loaded,
        entries: _pendingIsOlder
            ? [...pageEntries, ...state.entries]
            : pageEntries,
        startIndex: page.startIndex,
        loadingOlder: false,
        olderFailed: false,
      ),
    );
  }

  void _fail() {
    final wasOlder = _pendingIsOlder;
    _finish();
    if (isClosed) return;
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
    _timeoutTimer?.cancel();
    _subscription.cancel();
    return super.close();
  }
}
