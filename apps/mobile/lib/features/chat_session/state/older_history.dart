import 'dart:async';
import 'dart:math' as math;

import '../../../models/chat_display_filter.dart';
import '../../../models/messages.dart';
import '../../../services/chat_message_handler.dart';
import '../lite_mode_projection.dart';

/// Pages kept in front of the newest messages. Beyond that, the one farthest
/// from the page that is being added is dropped.
const _maxPages = 5;

/// The most rows one request may ask for (`TRANSCRIPT_PAGE_MAX`).
const _maxRequestRows = 1000;

enum OlderHistoryStatus {
  idle,
  loadingOlder,
  failedOlder,

  /// A page that was dropped is loading again.
  reloading,
  failedReload,

  /// The chat and the saved transcript have no message in common, so older
  /// messages can only be shown on their own screen.
  separate,
}

/// Whether [entry] stands for messages that are not loaded any more.
bool isDroppedHistory(ChatEntry entry) =>
    entry is ServerChatEntry && entry.message is DroppedHistoryRowMessage;

/// Keys identify the rows by their position in the transcript, so that a row
/// keeps its key when other pages are loaded or dropped.
typedef OlderHistoryRows = ({List<ChatEntry> entries, List<String> keys});

/// Rows `[startIndex, endIndex)` of the saved transcript.
class OlderHistoryPage {
  OlderHistoryPage({required this.startIndex, required List<PastMessage> rows})
    : endIndex = startIndex + rows.length,
      _firstRow = transcriptRowHash(rows.first),
      _lastRow = transcriptRowHash(rows.last),
      gap = null,
      _rowCounts = {},
      entries = List.unmodifiable(
        ChatMessageHandler()
            .handle(
              PastHistoryMessage(claudeSessionId: '', messages: rows),
              isBackground: true,
            )
            .entriesToPrepend,
      );

  OlderHistoryPage._dropped(OlderHistoryPage page)
    : startIndex = page.startIndex,
      endIndex = page.endIndex,
      _firstRow = page._firstRow,
      _lastRow = page._lastRow,
      gap = ServerChatEntry(
        DroppedHistoryRowMessage(pageStart: page.startIndex),
      ),
      _rowCounts = page._rowCounts,
      entries = const [];

  final int startIndex;
  final int endIndex;
  final int _firstRow;
  final int _lastRow;

  /// Stands for the messages when they are not in memory any more.
  final ChatEntry? gap;
  bool get isDropped => gap != null;
  final List<ChatEntry> entries;

  /// How many rows the page has in the chat, also after it was dropped.
  final Map<ChatDisplayFilter, int> _rowCounts;
  (ChatDisplayFilter, OlderHistoryRows)? _rows;

  /// The rows of this page in the chat. A dropped page has as many of them as
  /// before, without content: if they were gone, the list would lose its place
  /// among the rows that are left.
  OlderHistoryRows rows(ChatDisplayFilter filter) {
    if (_rows case (final cached, final rows) when cached == filter) {
      return rows;
    }
    final List<ChatEntry> visible;
    if (gap case final gap?) {
      final progress = ServerChatEntry(
        DroppedHistoryRowMessage(pageStart: startIndex, showsProgress: true),
      );
      visible = [
        for (var i = 0; i < (_rowCounts[filter] ?? 1); i++)
          i % 8 == 0 ? progress : gap,
      ];
    } else {
      visible = liteModeEntries(entries, filter: filter);
      _rowCounts[filter] = visible.length;
    }
    final rows = (
      entries: visible,
      keys: [for (var i = 0; i < visible.length; i++) 'older:$startIndex:$i'],
    );
    _rows = (filter, rows);
    return rows;
  }
}

/// Messages from before the ones the chat holds itself, loaded while the user
/// scrolls up.
class OlderHistory {
  const OlderHistory({
    this.pages = const [],
    this.status = OlderHistoryStatus.idle,
  });

  /// Oldest first. Together they reach up to the messages of the chat.
  final List<OlderHistoryPage> pages;
  final OlderHistoryStatus status;

  bool get isEmpty => pages.isEmpty;

  /// The loaded messages. One row stands for each dropped page, so that what
  /// is on either side of it does not look adjacent.
  Iterable<ChatEntry> get entries =>
      pages.expand((page) => [?page.gap, ...page.entries]);
}

/// Loads [OlderHistory] with `get_session_transcript`.
///
/// The transcript counts rows from its start, the chat does not know where its
/// own messages are in it. The first request therefore reads the end of the
/// transcript and looks for them. Every later one includes a row that is known
/// already, which shows when the provider has regrouped them in between.
class OlderHistoryPager {
  OlderHistoryPager({
    required this.sessionId,
    required this.send,
    required this.loaded,
    required this.onChanged,
    this.timeout = const Duration(seconds: 30),
  });

  final String sessionId;
  final void Function(ClientMessage) send;

  /// The messages the chat holds itself, oldest first.
  final List<ChatEntry> Function() loaded;

  /// [reachedStart] when nothing is older than what the chat has now.
  final void Function(OlderHistory history, {required bool reachedStart})
  onChanged;
  final Duration timeout;

  static int _requestCounter = 0;

  List<OlderHistoryPage> _pages = const [];
  OlderHistoryStatus _status = OlderHistoryStatus.idle;

  /// Where the messages of the chat start in the transcript.
  ({int index, int row})? _loadedStart;

  /// [start] and [end] are null for the end of the transcript, [page] is the
  /// one to load again.
  ({String id, int? start, int? end, int limit, OlderHistoryPage? page})?
  _pending;
  Timer? _timeoutTimer;
  bool _restart = false;

  /// The chat now starts with another message, or its history was replaced.
  void reset() {
    _finish();
    _loadedStart = null;
    _restart = false;
    _pages = const [];
    _status = OlderHistoryStatus.idle;
  }

  /// Drops the older messages once the user is back at the newest ones.
  void release() {
    if (_pages.isEmpty && _pending == null) return;
    _finish();
    _emit(const []);
  }

  void loadOlder() {
    if (_pending != null || _status == OlderHistoryStatus.separate) return;
    if (_restart) reset();
    final start = _pages.firstOrNull?.startIndex ?? _loadedStart?.index;
    if (start == 0) return;
    _emit(_pages, status: OlderHistoryStatus.loadingOlder);
    if (start == null) {
      _request(
        limit: (loaded().length + chatHistoryPageSize).clamp(
          chatHistoryPageSize,
          _maxRequestRows,
        ),
      );
    } else {
      _request(
        start: (start - chatHistoryPageSize).clamp(0, start),
        end: start + 1,
      );
    }
  }

  /// Loads the dropped page that starts at [startIndex] again.
  void reload(int startIndex) {
    if (_pending != null) return;
    // The page is not where it was. Start again before the chat's messages.
    if (_restart) return loadOlder();
    final page = _pages
        .where((page) => page.isDropped && page.startIndex == startIndex)
        .firstOrNull;
    if (page == null) return;
    _emit(_pages, status: OlderHistoryStatus.reloading);
    _request(start: page.startIndex, end: page.endIndex, page: page);
  }

  void _request({int? start, int? end, int? limit, OlderHistoryPage? page}) {
    final rows = limit ?? end! - start!;
    final id = '${sessionTranscriptRequestIdPrefix}chat-${++_requestCounter}';
    _pending = (id: id, start: start, end: end, limit: rows, page: page);
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(timeout, _fail);
    send(
      ClientMessage.getSessionTranscript(
        sessionId: sessionId,
        requestId: id,
        beforeIndex: end,
        limit: rows,
      ),
    );
  }

  /// Handles the answer to a request of this pager.
  void onMessage(ServerMessage message) {
    final pending = _pending;
    if (pending == null) return;
    switch (message) {
      case ErrorMessage(:final requestId) when requestId == pending.id:
        _fail();
      case SessionTranscriptMessage(:final requestId)
          when requestId == pending.id:
        final rows = message.messages;
        if (message.startIndex < 0 ||
            rows.length != message.endIndex - message.startIndex) {
          _fail();
        } else if (pending.end != null &&
            (message.startIndex != pending.start ||
                message.endIndex != pending.end)) {
          _failAndRestart();
        } else if (_loadedStart == null) {
          _findLoadedStart(message, pending.limit);
        } else if (pending.page case final page?) {
          _applyReloaded(page, rows);
        } else {
          _applyOlder(message.startIndex, rows);
        }
      default:
        break;
    }
  }

  /// Looks for the first message of the chat in [page], the end of the
  /// transcript or, for a chat longer than one request, a part before it.
  void _findLoadedStart(SessionTranscriptMessage page, int limit) {
    final atEnd = _pending!.end == null;
    _finish();
    final rows = page.messages;
    final found = findLoadedHistory(rows, loaded());
    if (found == null) {
      if (!atEnd) {
        _failAndRestart();
      } else if (page.startIndex > 0 && limit < _maxRequestRows) {
        _request(limit: _maxRequestRows);
      } else if (rows.isEmpty) {
        _emit(const [], reachedStart: true);
      } else {
        _emit(const [], status: OlderHistoryStatus.separate);
      }
      return;
    }
    // Such a request ends with the row that was matched before. When nothing
    // else in so many rows is in the chat, that one is taken for the first:
    // some messages are not in the transcript, and looking for them would read
    // all of it.
    final confirmed = !atEnd && found.matched == rows.length - 1;
    if (found.isLaterMessage && page.startIndex > 0 && !confirmed) {
      final end = page.startIndex + found.matched + 1;
      _request(start: math.max(0, end - _maxRequestRows), end: end);
      return;
    }
    final index = found.index;
    final start = page.startIndex + index;
    _loadedStart = (index: start, row: transcriptRowHash(rows[index]));
    if (index > 0) {
      final from = math.max(0, index - chatHistoryPageSize);
      _addOlder(page.startIndex + from, rows.sublist(from, index));
    } else if (start == 0) {
      _emit(const [], reachedStart: true);
    } else {
      // The next page is older.
      loadOlder();
    }
  }

  void _applyOlder(int start, List<PastMessage> rows) {
    final next = _pages.firstOrNull?._firstRow ?? _loadedStart!.row;
    if (next != transcriptRowHash(rows.last)) return _failAndRestart();
    _finish();
    _addOlder(start, rows.sublist(0, rows.length - 1));
  }

  void _addOlder(int start, List<PastMessage> rows) {
    final page = OlderHistoryPage(startIndex: start, rows: rows);
    _emit(_withinLimit([page, ..._pages], page));
  }

  void _applyReloaded(OlderHistoryPage dropped, List<PastMessage> rows) {
    if (dropped._firstRow != transcriptRowHash(rows.first) ||
        dropped._lastRow != transcriptRowHash(rows.last)) {
      return _failAndRestart();
    }
    _finish();
    final page = OlderHistoryPage(startIndex: dropped.startIndex, rows: rows);
    _emit(
      _withinLimit([
        for (final other in _pages) identical(other, dropped) ? page : other,
      ], page),
    );
  }

  /// Drops the page farthest from [added] when there are too many.
  List<OlderHistoryPage> _withinLimit(
    List<OlderHistoryPage> pages,
    OlderHistoryPage added,
  ) {
    final loaded = pages.where((page) => !page.isDropped).toList();
    if (loaded.length <= _maxPages) return pages;
    final position = loaded.indexOf(added);
    final farthest = position > loaded.length - 1 - position
        ? loaded.first
        : loaded.last;
    return [
      for (final page in pages)
        identical(page, farthest) ? OlderHistoryPage._dropped(page) : page,
      // Nothing is before the first page, so its rows need no place.
    ].skipWhile((page) => page.isDropped).toList();
  }

  /// The rows have moved. What is shown stays until the user tries again.
  void _failAndRestart() {
    _restart = true;
    _fail();
  }

  void _fail() {
    final reloads = _pending?.page != null;
    _finish();
    _emit(
      _pages,
      status: reloads
          ? OlderHistoryStatus.failedReload
          : OlderHistoryStatus.failedOlder,
    );
  }

  void _emit(
    List<OlderHistoryPage> pages, {
    OlderHistoryStatus status = OlderHistoryStatus.idle,
    bool reachedStart = false,
  }) {
    _pages = pages;
    _status = status;
    onChanged(
      OlderHistory(pages: pages, status: status),
      reachedStart: reachedStart || pages.firstOrNull?.startIndex == 0,
    );
  }

  void _finish() {
    _pending = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
  }

  void dispose() => _finish();
}

/// Tells whether two rows, read at different times, are the same one. A hash
/// is enough for that and does not keep a dropped page's text in memory.
int transcriptRowHash(PastMessage row) => Object.hash(
  row.role,
  row.uuid,
  row.toolUseId,
  row.compaction?.summary,
  row.recap?.content,
  Object.hashAll(
    row.content.map(
      (content) => switch (content) {
        TextContent(:final text) => text,
        ToolUseContent(:final id) => id,
        ThinkingContent(:final thinking) => thinking,
      },
    ),
  ),
);

/// Where the chat's own [entries] are in the transcript.
///
/// `index` is the first row of [rows] that the chat holds too, and `matched`
/// the row that showed it. `isLaterMessage` when the chat has other messages
/// before that. They can be in the transcript before [rows], or not in it.
typedef LoadedHistoryMatch = ({int index, int matched, bool isLaterMessage});

/// Finds [entries] in [rows]. Null when they have nothing in common.
LoadedHistoryMatch? findLoadedHistory(
  List<PastMessage> rows,
  List<ChatEntry> entries,
) {
  final entryIndexByKey = <String, int>{};
  for (final (index, entry) in entries.indexed) {
    for (final key in _entryKeys(entry)) {
      entryIndexByKey.putIfAbsent(key, () => index);
    }
  }
  for (final (matched, row) in rows.indexed) {
    final entryIndex = _rowKeys(row)
        .map((key) => entryIndexByKey[key])
        .nonNulls
        .firstOrNull;
    if (entryIndex == null) continue;
    // A message shown before its provider id was known has none. Rows before
    // the match that say the same are in the chat already. Between them can be
    // tool calls the chat did not get.
    var index = matched;
    var first = entryIndex;
    for (var i = entryIndex - 1; i >= 0 && index > 0; i--) {
      if (_entryText(entries[i]) == null) continue;
      var row = index - 1;
      while (row > 0 && _rowText(rows[row]) == null) {
        row--;
      }
      if (!_isSameText(rows[row], entries[i])) break;
      index = row;
      first = i;
    }
    return (
      index: index,
      matched: matched,
      isLaterMessage: entries.take(first).any(_isSavedMessage),
    );
  }
  final index = _indexOfEqualTexts(rows, entries);
  return index == null
      ? null
      : (index: index, matched: index, isLaterMessage: false);
}

bool _isSavedMessage(ChatEntry entry) =>
    _entryKeys(entry).isNotEmpty || _entryText(entry) != null;

/// Providers that restore a conversation without ids: compare what was said.
/// One equal text can be a coincidence, so the following ones must match too,
/// up to the end of the conversation if it is shorter.
int? _indexOfEqualTexts(List<PastMessage> rows, List<ChatEntry> entries) {
  const enough = 3;
  final wanted = entries
      .where((entry) => _entryText(entry) != null)
      .take(enough)
      .toList();
  if (wanted.isEmpty) return null;
  final texts = [
    for (final (index, row) in rows.indexed)
      if (_rowText(row) != null) index,
  ];
  int? found;
  for (var i = 0; i + wanted.length <= texts.length; i++) {
    if (!wanted.indexed.every(
          (entry) => _isSameText(rows[texts[i + entry.$1]], entry.$2),
        ) ||
        wanted.length < enough && i + wanted.length != texts.length) {
      continue;
    }
    if (found != null) return null;
    found = texts[i];
  }
  return found;
}

/// Whether [row] and [entry] say the same and have no different ids.
bool _isSameText(PastMessage row, ChatEntry entry) {
  final id = switch (entry) {
    UserChatEntry(:final messageUuid) => messageUuid,
    ServerChatEntry(message: AssistantServerMessage(:final messageUuid)) =>
      messageUuid,
    _ => null,
  };
  return _rowText(row) == _entryText(entry) &&
      (id == null || id.isEmpty || row.uuid == null || row.uuid == id);
}

Iterable<String> _contentKeys(String? uuid, List<AssistantContent> content) => [
  if (uuid != null && uuid.isNotEmpty) 'uuid:$uuid',
  for (final item in content)
    if (item is ToolUseContent && item.id.isNotEmpty) 'tool:${item.id}',
];

Iterable<String> _rowKeys(PastMessage row) => [
  ..._contentKeys(row.uuid ?? row.compaction?.id, row.content),
  if (row.toolUseId case final id? when id.isNotEmpty) 'result:$id',
];

Iterable<String> _entryKeys(ChatEntry entry) => switch (entry) {
  UserChatEntry(:final messageUuid) => _contentKeys(messageUuid, const []),
  ServerChatEntry(:final message) => switch (message) {
    AssistantServerMessage(:final messageUuid, :final message) => _contentKeys(
      messageUuid?.isNotEmpty == true ? messageUuid : message.id,
      message.content,
    ),
    ToolResultMessage(:final toolUseId) => ['result:$toolUseId'],
    ContextCompactionMessage(:final id) => _contentKeys(id, const []),
    _ => const [],
  },
  _ => const [],
};

String? _textOf(String role, Iterable<String> texts) {
  final text = texts.join('\n').trim();
  return text.isEmpty ? null : '$role:$text';
}

String? _rowText(PastMessage row) => switch (row.role) {
  'user' when row.isMeta => null,
  'user' || 'assistant' => _textOf(
    row.role,
    row.content.whereType<TextContent>().map((content) => content.text),
  ),
  _ => null,
};

String? _entryText(ChatEntry entry) => switch (entry) {
  UserChatEntry(:final text, status: MessageStatus.sent) => _textOf('user', [
    text,
  ]),
  ServerChatEntry(message: AssistantServerMessage(:final message)) => _textOf(
    'assistant',
    message.content.whereType<TextContent>().map((content) => content.text),
  ),
  _ => null,
};
