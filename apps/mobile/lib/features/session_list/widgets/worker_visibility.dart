import '../../../models/messages.dart';
import '../state/session_list_state.dart';

/// Applied only to presentation, never to the underlying session registry.
/// Keep the same order for pointer and keyboard navigation.
bool canHideWorker(SessionInfo session) =>
    session.botOrigin != null &&
    session.pendingPermission == null &&
    session.botOrigin!.issue == null &&
    !const {
      'waiting_approval',
      'error',
      'failed',
      'failure',
      'interrupted',
      'unknown',
    }.contains(session.status);

List<SessionInfo> visibleRunningSessions(
  List<SessionInfo> sessions,
  SessionListState state,
) => state.runningManualOnly
    ? sessions.where((s) => !canHideWorker(s)).toList()
    : sessions;
