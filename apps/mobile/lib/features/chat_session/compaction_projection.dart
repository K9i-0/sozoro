import '../../models/chat_display_filter.dart';
import '../../models/messages.dart';
import 'lite_mode_projection.dart';
import 'state/older_history.dart';

const olderHistoryRowKey = 'older_history';

/// The rows of the chat list, oldest first.
///
/// [OlderHistory] pages come before [entries], and a marker before those while
/// [olderHistoryAvailable], even when a [filter] hides every other row.
/// [compacting] appends a progress row.
///
/// The `olderKeys` identify the rows before [entries].
({List<ChatEntry> entries, List<String> olderKeys}) chatTimeline(
  List<ChatEntry> entries, {
  OlderHistory olderHistory = const OlderHistory(),
  required bool olderHistoryAvailable,
  required bool compacting,
  ChatDisplayFilter filter = ChatDisplayFilter.all,
}) {
  final latest = liteModeEntries(entries, filter: filter);
  if (!olderHistoryAvailable && olderHistory.isEmpty && !compacting) {
    return (entries: latest, olderKeys: const []);
  }
  final rows = <ChatEntry>[];
  final keys = <String>[];
  if (olderHistoryAvailable) {
    keys.add(olderHistoryRowKey);
    rows.add(
      ServerChatEntry(
        const OlderHistoryMarkerMessage(),
        timestamp: (olderHistory.entries.firstOrNull ?? entries.firstOrNull)
            ?.timestamp,
      ),
    );
  }
  for (final page in olderHistory.pages) {
    final older = page.rows(filter);
    rows.addAll(older.entries);
    keys.addAll(older.keys);
  }
  rows.addAll(latest);
  if (compacting) {
    rows.add(
      ServerChatEntry(
        const ContextCompactingMessage(),
        timestamp: rows.lastOrNull?.timestamp,
      ),
    );
  }
  return (entries: rows, olderKeys: keys);
}
