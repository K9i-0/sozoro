import '../models/messages.dart';

class ExplorerHistorySnapshot {
  const ExplorerHistorySnapshot({
    this.currentPath = '',
    this.recentPeekedFiles = const [],
  });

  final String currentPath;
  final List<String> recentPeekedFiles;
}

class SessionRuntimeSnapshot {
  const SessionRuntimeSnapshot({
    required this.sessionId,
    this.messages = const [],
    this.historySeq = 0,
    this.cachedHistorySeq = 0,
    this.olderHistoryAvailable = false,
    this.projectPath,
    this.sessionContext,
    this.explorerHistory = const ExplorerHistorySnapshot(),
  });

  final String sessionId;
  final List<ServerMessage> messages;

  /// Highest history sequence observed from the bridge.
  final int historySeq;

  /// Highest contiguous history sequence represented by [messages].
  ///
  /// This can lag behind [historySeq] when live messages arrive with a gap
  /// (for example an input_ack advances acceptedSeq before the corresponding
  /// user_input is cached).
  final int cachedHistorySeq;

  /// Older messages are missing from [messages]: the Bridge sent a trimmed
  /// window, or this cache trimmed to [SessionRuntimeStore.maxMessagesPerSession].
  final bool olderHistoryAvailable;
  final String? projectPath;
  final SessionInfo? sessionContext;
  final ExplorerHistorySnapshot explorerHistory;
}

class SessionRuntimeState {
  SessionRuntimeState({required this.sessionId});

  final String sessionId;
  bool _evicted = false;
  final List<ServerMessage> _messages = [];
  final List<int?> _messageSeqs = [];
  int historySeq = 0;
  int cachedHistorySeq = 0;
  final Set<int> _missingInputs = {};
  int _coveredThrough = 0;
  bool olderHistoryAvailable = false;

  /// The newest messages from before the session was resumed. They come before
  /// [messages].
  PastHistoryMessage? pastHistory;
  bool _pastHistoryConfirmed = false;

  /// The Bridge has sent the history, which can be empty.
  bool historyLoaded = false;
  String? projectPath;
  SessionInfo? sessionContext;
  SessionUsageMessage? sessionUsage;
  ExplorerHistorySnapshot explorerHistory = const ExplorerHistorySnapshot();

  List<ServerMessage> get messages => List.unmodifiable(_messages);
}

class SessionRuntimeStore {
  SessionRuntimeStore({
    this.maxMessagesPerSession = 200,
    this.maxCachedSessions = 50,
    this.maxCacheBytes = 64 * 1024 * 1024,
    this.maxSessionBytes = 8 * 1024 * 1024,
  });

  final int maxCachedSessions;
  final int maxCacheBytes;
  final int maxSessionBytes;
  final _observed = <String>{};
  // Insertion order is the last view (or first background admission).
  // Updating an existing value does not promote background traffic.
  final _inactive = <String, int>{};
  int _bytes = 0;

  void setObserved(String id, bool observed) {
    if (observed) {
      _observed.add(id);
      _forget(id);
    } else {
      _observed.remove(id);
      final state = _sessions[id];
      if (state != null) _budget(state);
    }
  }

  void _forget(String id) {
    _bytes -= _inactive.remove(id) ?? 0;
  }

  void _evict(String id) {
    clearHistory(id);
    // Do not rebuild a partial timeline from subsequent live traffic.
    _sessions[id]?._evicted = true;
  }

  void handleMemoryPressure() {
    for (final id in _inactive.keys.toList()) {
      _evict(id);
    }
  }

  void _budget(SessionRuntimeState state) {
    final id = state.sessionId;
    if (_observed.contains(id) || state._evicted) return;
    if (state._messages.isEmpty &&
        state.pastHistory == null &&
        !state.historyLoaded) {
      _forget(id);
      return;
    }
    var size = 256;
    for (final message
        in state.pastHistory?.messages ?? const <PastMessage>[]) {
      size += _messageBytes(message);
    }
    for (final message in state._messages) {
      size += _messageBytes(message);
    }
    if (size > maxSessionBytes || size > maxCacheBytes) {
      _evict(id);
      return;
    }
    _bytes += size - (_inactive[id] ?? 0);
    _inactive[id] = size;
    while (_inactive.isNotEmpty &&
        (_inactive.length > maxCachedSessions || _bytes > maxCacheBytes)) {
      _evict(_inactive.keys.first);
    }
  }

  final int maxMessagesPerSession;
  final Map<String, SessionRuntimeState> _sessions = {};

  /// Usage by the ID the agent gave the conversation. It stays the same when
  /// the conversation is resumed as a new session.
  final Map<String, SessionUsageMessage> _conversationUsage = {};

  Iterable<String> get sessionIds => _sessions.keys;

  void clearHistory(String sessionId) {
    _forget(sessionId);
    final state = _sessions[sessionId];
    if (state == null) return;
    state._evicted = false;
    _clearMessages(state);
    state.historySeq = 0;
    state.cachedHistorySeq = 0;
    state.olderHistoryAvailable = false;
    state.pastHistory = null;
    state._pastHistoryConfirmed = false;
    state.historyLoaded = false;
  }

  PastHistoryMessage? pastHistory(String sessionId) =>
      _sessions[sessionId]?.pastHistory;

  bool isHistoryLoaded(String sessionId) =>
      _sessions[sessionId]?.historyLoaded ?? false;

  SessionRuntimeSnapshot snapshot(String sessionId) {
    final state = _sessions[sessionId];
    if (state == null) {
      return SessionRuntimeSnapshot(sessionId: sessionId);
    }
    return SessionRuntimeSnapshot(
      sessionId: sessionId,
      messages: state.messages,
      historySeq: state.historySeq,
      cachedHistorySeq: state.cachedHistorySeq,
      olderHistoryAvailable: state.olderHistoryAvailable,
      projectPath: state.projectPath,
      sessionContext: state.sessionContext,
      explorerHistory: state.explorerHistory,
    );
  }

  List<ServerMessage> messages(String sessionId) =>
      snapshot(sessionId).messages;

  int latestHistorySeq(String sessionId) => snapshot(sessionId).historySeq;

  int cachedHistorySeq(String sessionId) =>
      snapshot(sessionId).cachedHistorySeq;

  void expectUserInput(String sessionId, int seq) {
    final state = _stateFor(sessionId);
    if (!state._evicted &&
        seq > state.cachedHistorySeq &&
        !state._messageSeqs.contains(seq)) {
      state._missingInputs.add(seq);
    }
  }

  void applyServerMessage(
    String sessionId,
    ServerMessage message, {
    int? historySeq,
    bool allowFilteredLiveGaps = false,
  }) {
    final state = _stateFor(sessionId);
    _recordSessionMetadata(state, message);
    if (state._evicted) {
      if (!_observed.contains(sessionId) ||
          (message is! PastHistoryMessage &&
              message is! HistoryMessage &&
              message is! HistorySnapshotMessage)) {
        return;
      }
      state._evicted = false;
    }
    if (message is PastHistoryMessage) {
      state.pastHistory = message.newest(maxMessagesPerSession);
      state._pastHistoryConfirmed = true;
      _budget(state);
      return;
    }
    if (message is HistoryMessage ||
        message is HistorySnapshotMessage ||
        message is HistoryDeltaMessage) {
      // The Bridge sends past_history first, unless there is none (anymore).
      if (!state._pastHistoryConfirmed) state.pastHistory = null;
      state._pastHistoryConfirmed = false;
      state.historyLoaded = true;
    }
    if (_shouldIgnore(message)) {
      _recordLatestSeq(state, historySeq);
      if (allowFilteredLiveGaps &&
          message is SessionActivityMessage &&
          historySeq != null &&
          state.cachedHistorySeq > 0 &&
          historySeq > state.cachedHistorySeq) {
        _advanceCachedHistorySeq(state, historySeq);
      }
      return;
    }
    if (message is HistoryMessage) {
      _clearMessages(state);
      state.olderHistoryAvailable = message.olderHistoryAvailable;
      state._messages.addAll(message.messages.where((m) => !_shouldIgnore(m)));
      state._messageSeqs.addAll(
        List<int?>.filled(state._messages.length, null),
      );
      state.historySeq = 0;
      state.cachedHistorySeq = 0;
      _trim(state);
      return;
    }
    if (message is HistorySnapshotMessage) {
      _clearMessages(state);
      state.olderHistoryAvailable = message.olderHistoryAvailable;
      state._messages.addAll(
        message.entries
            .map((entry) => entry.message)
            .where((m) => !_shouldIgnore(m)),
      );
      state._messageSeqs.addAll(
        message.entries
            .where((entry) => !_shouldIgnore(entry.message))
            .map((entry) => entry.seq),
      );
      state.historySeq = message.toSeq;
      state.cachedHistorySeq = message.toSeq;
      _trim(state);
      return;
    }
    if (message is HistoryDeltaMessage) {
      final previousCachedSeq = state.cachedHistorySeq;
      if (state.cachedHistorySeq == 0 &&
          state._messages.isNotEmpty &&
          message.fromSeq <= 1) {
        state._messages.clear();
        state._messageSeqs.clear();
      }
      _mergeHistoryEntries(state, message.entries);
      _recordLatestSeq(state, message.toSeq);
      if (_deltaExtendsCachedHistory(previousCachedSeq, message)) {
        _advanceCachedHistorySeq(state, message.toSeq);
      } else {
        _advanceCachedHistorySeq(state, previousCachedSeq);
      }
      _trim(state);
      return;
    }

    final messageSeq = _representsHistoryEntry(message) ? historySeq : null;
    final previousMaxSeq = _lastSequencedEntrySeq(state);
    _upsertMessage(state, message, messageSeq);
    if (messageSeq != null &&
        previousMaxSeq != null &&
        messageSeq < previousMaxSeq) {
      _sortSequencedMessages(state);
    }
    _recordLatestSeq(state, historySeq);
    final canAdvanceSeq =
        messageSeq != null &&
        (messageSeq <= state.cachedHistorySeq + 1 ||
            (allowFilteredLiveGaps && state.cachedHistorySeq > 0));
    if (canAdvanceSeq) {
      _advanceCachedHistorySeq(state, messageSeq);
    }
    _trim(state);
  }

  SessionUsageMessage? sessionUsage(String sessionId) {
    final state = _sessions[sessionId];
    return state?.sessionUsage ??
        _conversationUsage[state?.sessionContext?.claudeSessionId];
  }

  void applySessionContext(SessionInfo context) {
    final state = _stateFor(context.id);
    state.sessionContext = context;
    if (context.projectPath.trim().isNotEmpty) {
      state.projectPath = context.projectPath.trim();
    }
  }

  ExplorerHistorySnapshot getExplorerHistory(String sessionId) =>
      snapshot(sessionId).explorerHistory;

  void setExplorerHistory(
    String sessionId, {
    required String currentPath,
    required List<String> recentPeekedFiles,
  }) {
    final normalizedPath = currentPath.trim();
    final normalizedFiles = recentPeekedFiles
        .map((file) => file.trim())
        .where((file) => file.isNotEmpty)
        .take(10)
        .toList();
    if (normalizedPath.isEmpty && normalizedFiles.isEmpty) {
      final state = _sessions[sessionId];
      if (state == null) return;
      state.explorerHistory = const ExplorerHistorySnapshot();
      _removeIfEmpty(state);
      return;
    }
    _stateFor(sessionId).explorerHistory = ExplorerHistorySnapshot(
      currentPath: normalizedPath,
      recentPeekedFiles: normalizedFiles,
    );
  }

  void migrateSession(String fromSessionId, String toSessionId) {
    if (fromSessionId == toSessionId) return;
    _forget(fromSessionId);
    final source = _sessions.remove(fromSessionId);
    if (source == null) return;
    final target = _stateFor(toSessionId);
    if (source._messages.isNotEmpty) {
      target._evicted = false;
      target._messages
        ..clear()
        ..addAll(source._messages);
      target._messageSeqs
        ..clear()
        ..addAll(source._messageSeqs);
      target.olderHistoryAvailable = source.olderHistoryAvailable;
    } else if (source.olderHistoryAvailable) {
      target.olderHistoryAvailable = true;
    }
    target.historySeq = source.historySeq;
    target.cachedHistorySeq = source.cachedHistorySeq;
    target._coveredThrough = source._coveredThrough;
    target._missingInputs
      ..clear()
      ..addAll(source._missingInputs);
    target.projectPath ??= source.projectPath;
    target.explorerHistory = source.explorerHistory;
    _trim(target);
  }

  /// Copy only explorer state; the source session keeps its own cache.
  void copyExplorerHistory(String fromSessionId, String toSessionId) {
    if (fromSessionId == toSessionId) return;
    final source = _sessions[fromSessionId];
    if (source == null) return;
    final target = _stateFor(toSessionId);
    target.projectPath ??= source.projectPath;
    target.explorerHistory = source.explorerHistory;
  }

  void clearSession(String sessionId) {
    _forget(sessionId);
    _sessions.remove(sessionId);
  }

  void clearAll() {
    _inactive.clear();
    _bytes = 0;
    _sessions.clear();
    _conversationUsage.clear();
  }

  SessionRuntimeState _stateFor(String sessionId) {
    return _sessions.putIfAbsent(
      sessionId,
      () => SessionRuntimeState(sessionId: sessionId),
    );
  }

  bool _shouldIgnore(ServerMessage message) {
    return message is SessionActivityMessage ||
        message is AgentActivityMessage ||
        message is SessionUsageMessage ||
        message is PastHistoryMessage ||
        message is SessionContextMessage ||
        message is StreamDeltaMessage ||
        message is ThinkingDeltaMessage ||
        message is InputAckMessage ||
        message is InputRejectedMessage ||
        message is GoalStateMessage ||
        message is SessionTranscriptMessage ||
        (message is ErrorMessage &&
            isSessionTranscriptRequestId(message.requestId)) ||
        (message is SystemMessage && message.subtype == 'codex_settings');
  }

  bool _representsHistoryEntry(ServerMessage message) =>
      !_shouldIgnore(message);

  void _recordSessionMetadata(
    SessionRuntimeState state,
    ServerMessage message,
  ) {
    switch (message) {
      case SystemMessage(:final projectPath):
        final normalizedPath = projectPath?.trim();
        if (normalizedPath?.isNotEmpty == true) {
          state.projectPath = normalizedPath;
        }
      case SessionContextMessage(:final context):
        state.sessionContext = context;
        final normalizedPath = context.projectPath.trim();
        if (normalizedPath.isNotEmpty) state.projectPath = normalizedPath;
      case SessionUsageMessage():
        state.sessionUsage = message;
        final conversationId = state.sessionContext?.claudeSessionId;
        if (conversationId?.isNotEmpty == true) {
          _conversationUsage[conversationId!] = message;
        }
      case HistoryMessage(:final messages):
        for (final message in messages) {
          _recordSessionMetadata(state, message);
        }
      case HistorySnapshotMessage(:final entries) ||
          HistoryDeltaMessage(:final entries):
        for (final entry in entries) {
          _recordSessionMetadata(state, entry.message);
        }
      default:
        break;
    }
  }

  void _recordLatestSeq(SessionRuntimeState state, int? historySeq) {
    if (historySeq != null && historySeq > state.historySeq) {
      state.historySeq = historySeq;
    }
  }

  void _clearMessages(SessionRuntimeState state) {
    state._missingInputs.clear();
    state._coveredThrough = 0;
    state._messages.clear();
    state._messageSeqs.clear();
  }

  void _mergeHistoryEntries(
    SessionRuntimeState state,
    List<HistoryEntry> entries,
  ) {
    for (final entry in entries) {
      if (_shouldIgnore(entry.message)) continue;
      _upsertMessage(state, entry.message, entry.seq);
    }
    _sortSequencedMessages(state);
  }

  void _upsertMessage(
    SessionRuntimeState state,
    ServerMessage message,
    int? historySeq,
  ) {
    if (message is UserInputMessage) state._missingInputs.remove(historySeq);
    final existingIndex = historySeq == null
        ? -1
        : state._messageSeqs.indexOf(historySeq);
    if (existingIndex >= 0) {
      state._messages[existingIndex] = message;
      state._messageSeqs[existingIndex] = historySeq;
      return;
    }
    state._messages.add(message);
    state._messageSeqs.add(historySeq);
  }

  int? _lastSequencedEntrySeq(SessionRuntimeState state) {
    for (var i = state._messageSeqs.length - 1; i >= 0; i--) {
      final seq = state._messageSeqs[i];
      if (seq != null) return seq;
    }
    return null;
  }

  void _sortSequencedMessages(SessionRuntimeState state) {
    final sequencedIndices = <int>[];
    final sequencedPairs = <({ServerMessage message, int seq})>[];
    for (var i = 0; i < state._messages.length; i++) {
      final seq = state._messageSeqs[i];
      if (seq != null) {
        sequencedIndices.add(i);
        sequencedPairs.add((message: state._messages[i], seq: seq));
      }
    }
    if (sequencedPairs.length <= 1) return;
    sequencedPairs.sort((a, b) => a.seq.compareTo(b.seq));
    for (var i = 0; i < sequencedIndices.length; i++) {
      final slot = sequencedIndices[i];
      state._messages[slot] = sequencedPairs[i].message;
      state._messageSeqs[slot] = sequencedPairs[i].seq;
    }
  }

  // Remember filtered coverage beyond a missing media row so a late echo
  // can release the cursor even across intervening hidden tool events.
  void _advanceCachedHistorySeq(SessionRuntimeState state, int through) {
    if (through > state._coveredThrough) state._coveredThrough = through;
    var limit = state._coveredThrough;
    for (final seq in state._missingInputs) {
      if (seq <= limit) limit = seq - 1;
    }
    if (limit > state.cachedHistorySeq) state.cachedHistorySeq = limit;
    var nextSeq = state.cachedHistorySeq + 1;
    while (!state._missingInputs.contains(nextSeq) &&
        state._messageSeqs.contains(nextSeq)) {
      state.cachedHistorySeq = nextSeq;
      nextSeq++;
    }
  }

  bool _deltaExtendsCachedHistory(
    int cachedHistorySeq,
    HistoryDeltaMessage message,
  ) {
    if (message.fromSeq > cachedHistorySeq + 1) return false;
    if (message.toSeq <= cachedHistorySeq) return true;

    if (message.filtered) return true;

    final entrySeqs = message.entries
        .where((entry) => !_shouldIgnore(entry.message))
        .map((entry) => entry.seq)
        .toSet();
    for (var seq = message.fromSeq; seq <= message.toSeq; seq++) {
      if (seq <= cachedHistorySeq) continue;
      if (!entrySeqs.contains(seq)) return false;
    }
    return true;
  }

  void _trim(SessionRuntimeState state) {
    if (maxMessagesPerSession <= 0) {
      _clearMessages(state);
      return;
    }
    final overflow = state._messages.length - maxMessagesPerSession;
    if (overflow > 0) {
      state._messages.removeRange(0, overflow);
      state._messageSeqs.removeRange(0, overflow);
      state.olderHistoryAvailable = true;
    }
    _budget(state);
  }

  void _removeIfEmpty(SessionRuntimeState state) {
    if (state._messages.isEmpty &&
        state.projectPath == null &&
        state.sessionContext == null &&
        state.explorerHistory.currentPath.isEmpty &&
        state.explorerHistory.recentPeekedFiles.isEmpty) {
      _forget(state.sessionId);
      _sessions.remove(state.sessionId);
    }
  }
}

// Weak keys avoid retaining discarded messages. Count the major payloads once,
// using UTF-16 lengths and allowances for objects, lists and map entries.
final _sizes = Expando<int>();

int _messageBytes(Object message) => _sizes[message] ??=
    512 +
    switch (message) {
      PastMessage m =>
        _contentBytes(m.content) +
            _estimate(m.toolResultContent) +
            _estimate(m.recap?.content) +
            _estimate(m.compaction?.summary) +
            _images(m.images),
      AssistantServerMessage m =>
        _contentBytes(m.message.content) + _images(m.images),
      ToolResultMessage m => _estimate(m.content) + _images(m.images),
      UserInputMessage m => _estimate(m.text) + _estimate(m.imageUrls),
      PermissionRequestMessage m => _estimate(m.input),
      ResultMessage m =>
        _estimate(m.result) + _estimate(m.error) + _estimate(m.notification),
      ErrorMessage m => _estimate(m.message),
      ConversationQueueMessage m => m.items.fold<int>(
        0,
        (n, item) =>
            n +
            128 +
            _estimate(item.text) +
            _estimate(item.skills) +
            _estimate(item.mentions),
      ),
      ContextCompactionMessage m => _estimate(m.summary),
      ToolUseSummaryMessage m =>
        _estimate(m.summary) + _estimate(m.precedingToolUseIds),
      SessionRecapMessage m => _estimate(m.content),
      _ => 0,
    };

int _images(List<ImageRef> images) => images.fold<int>(
  0,
  (n, i) =>
      n + 128 + _estimate(i.url) + _estimate(i.thumbnailUrl) + _estimate(i.alt),
);

int _contentBytes(List<AssistantContent> items) => items.fold<int>(
  0,
  (n, item) =>
      n +
      128 +
      switch (item) {
        TextContent t => _estimate(t.text) + _estimate(t.asyncInput),
        ThinkingContent t => _estimate(t.thinking),
        ToolUseContent t => _estimate(t.input),
      },
);

int _estimate(Object? value, [int depth = 0]) {
  if (depth > 64) return 1 << 30;
  return switch (value) {
    String s => 32 + 2 * s.length,
    List list => list.fold<int>(64, (n, v) => n + 8 + _estimate(v, depth + 1)),
    Map map => map.entries.fold<int>(
      64,
      (n, e) =>
          n + 48 + _estimate(e.key, depth + 1) + _estimate(e.value, depth + 1),
    ),
    _ => 8,
  };
}
