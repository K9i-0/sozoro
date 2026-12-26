import '../../../models/messages.dart';
import '../../../theme/provider_style.dart';
import '../state/session_list_cubit.dart';

/// Whether a worker waits for the user: it stays in view while its group is
/// collapsed and while workers are hidden.
bool workerNeedsAttention(SessionInfo session) =>
    session.pendingPermission != null ||
    session.botOrigin?.issue != null ||
    session.workerOrigin?.bot?.issue != null ||
    const {
      'waiting_approval',
      'error',
      'failed',
      'failure',
      'interrupted',
      'unknown',
    }.contains(session.status);

/// One entry of the Running list: a session on its own, or the workers that
/// one bot or session started, below whoever started them.
class RunningGroup {
  const RunningGroup._({
    required this.key,
    this.parent,
    this.origin,
    this.workers = const [],
  });

  /// Stays the same while the parent stops and is resumed.
  final String key;

  /// The session itself, or the running session that started [workers].
  final SessionInfo? parent;

  /// Who started [workers]; null for a session on its own.
  final WorkerOrigin? origin;
  final List<SessionInfo> workers;

  Iterable<SessionInfo> get members => [?parent, ...workers];
}

WorkerOrigin? _originOf(SessionInfo session) {
  if (session.workerOrigin case final origin?) return origin;
  // Bridges before `worker_sessions_v2` only name the bot.
  final bot = session.botOrigin;
  return bot == null ? null : WorkerOrigin.bot(bot);
}

/// Whether [worker] was directly started by [parent].
bool isDirectWorkerOf(SessionInfo worker, SessionInfo parent) {
  final origin = _originOf(worker);
  if (origin == null || origin.bot != null) return false;
  return origin.parentSessionId == parent.id ||
      (origin.parentConversationId != null &&
          parent.claudeSessionId == origin.parentConversationId &&
          providerFromRaw(parent.provider) == origin.parentProvider);
}

/// All running workers started by [parent], including nested descendants.
///
/// Returned in post-order (leaves before their parents) so stopping in order
/// avoids transient "(ended)" parent headers.
List<SessionInfo> descendantWorkersOf(
  SessionInfo parent,
  Iterable<SessionInfo> sessions,
) {
  final list = sessions.toList(growable: false);
  final visited = <String>{parent.id};
  final result = <SessionInfo>[];

  void visit(SessionInfo current) {
    for (final candidate in list) {
      if (visited.contains(candidate.id)) continue;
      if (!isDirectWorkerOf(candidate, current)) continue;
      visited.add(candidate.id);
      visit(candidate);
      result.add(candidate);
    }
  }

  visit(parent);
  return result;
}

String _originKey(WorkerOrigin origin) => switch (origin.bot) {
  final bot? => 'bot:${bot.botId}',
  _ =>
    'session:${origin.parentProvider!.value}:'
        '${origin.parentConversationId ?? origin.parentSessionId}',
};

/// The Running list as shown. Presentation only: the session registry keeps
/// every session. The list and keyboard navigation must both use it, so that
/// they agree on the order.
List<RunningGroup> runningGroups(
  List<SessionInfo> sessions, {
  required bool hideWorkers,
  required bool prioritizePins,
  required Set<String> pinnedSessionKeys,
  required Set<String> pinnedProjectPaths,
}) {
  final origins = {for (final s in sessions) s.id: _originOf(s)};
  SessionInfo? parentOf(WorkerOrigin origin) {
    if (origin.bot != null) return null;
    for (final session in sessions) {
      if (origins[session.id] != null) continue;
      if (session.id == origin.parentSessionId ||
          (origin.parentConversationId != null &&
              session.claudeSessionId == origin.parentConversationId &&
              providerFromRaw(session.provider) == origin.parentProvider)) {
        return session;
      }
    }
    return null;
  }

  final pins = pinIdentitiesOf(pinnedSessionKeys);
  bool isPinned(SessionInfo session) =>
      pins.contains(runningSessionPinIdentity(session));
  List<SessionInfo> pinnedFirst(List<SessionInfo> items) =>
      prioritizePins ? prioritizePinned(items, isPinned: isPinned) : items;

  final parents = <String, SessionInfo?>{};
  final workers = <String, List<SessionInfo>>{};
  final keyOfParent = <String, String>{};
  for (final session in sessions) {
    final origin = origins[session.id];
    if (origin == null) continue;
    final key = _originKey(origin);
    final parent = parents.putIfAbsent(key, () => parentOf(origin));
    if (parent != null) keyOfParent[parent.id] = key;
    (workers[key] ??= []).add(session);
  }

  final groups = <RunningGroup>[];
  final placed = <String>{};
  void place(String key) {
    if (!placed.add(key)) return;
    final parent = parents[key];
    final shown = [
      for (final worker in workers[key]!)
        if (!hideWorkers || workerNeedsAttention(worker)) worker,
    ];
    if (parent == null && shown.isEmpty) return;
    groups.add(
      RunningGroup._(
        key: key,
        parent: parent,
        origin: origins[workers[key]!.first.id],
        workers: pinnedFirst(shown),
      ),
    );
  }

  for (final session in sessions) {
    final origin = origins[session.id];
    if (origin != null) {
      final key = _originKey(origin);
      // A group takes the place of its parent, or of its first worker.
      if (parents[key] == null) place(key);
    } else if (keyOfParent[session.id] case final key?) {
      place(key);
    } else {
      groups.add(RunningGroup._(key: session.id, parent: session));
    }
  }
  if (!prioritizePins) return groups;
  return prioritizePinned(
    groups,
    isPinned: (group) => group.members.any(isPinned),
    isProjectPinned: (group) => group.members.any(
      (session) => pinnedProjectPaths.contains(session.workspaceGroupKey),
    ),
  );
}
