const asyncQuestionToolName = 'mcp__sozoro__ask_user_async';
const legacyAsyncQuestionToolName = 'mcp__ccpocket__ask_user_async';

/// Names the Bridge gives the session messaging tools, for every agent.
/// See docs/session-messaging.md.
const sessionSendToolName = 'mcp__sozoro__send_message';
const sessionListToolName = 'mcp__sozoro__list_sessions';
const sessionReadToolName = 'mcp__sozoro__read_session';
const sessionReplyLaterToolName = 'mcp__sozoro__reply_later';

const sessionStartWorkerToolName = 'mcp__sozoro__start_worker';
const sessionStopWorkerToolName = 'mcp__sozoro__stop_worker';
const sessionWorkerCompleteToolName = 'mcp__sozoro__mark_worker_complete';

const legacySessionSendToolName = 'mcp__ccpocket__send_message';
const legacySessionListToolName = 'mcp__ccpocket__list_sessions';
const legacySessionReadToolName = 'mcp__ccpocket__read_session';
const legacySessionReplyLaterToolName = 'mcp__ccpocket__reply_later';

const _sessionToolPrefixes = ['mcp__sozoro__', 'mcp__ccpocket__'];

String? _sessionToolBaseName(String? name) {
  if (name == null) return null;
  for (final prefix in _sessionToolPrefixes) {
    if (name.startsWith(prefix)) {
      return name.substring(prefix.length);
    }
  }
  return null;
}

bool isAsyncQuestionToolName(String? name) =>
    _sessionToolBaseName(name) == 'ask_user_async';

bool isSessionSendToolName(String? name) =>
    _sessionToolBaseName(name) == 'send_message';

bool isSessionListToolName(String? name) =>
    _sessionToolBaseName(name) == 'list_sessions';

bool isSessionReadToolName(String? name) =>
    _sessionToolBaseName(name) == 'read_session';

bool isSessionReplyLaterToolName(String? name) =>
    _sessionToolBaseName(name) == 'reply_later';

bool isSessionStartWorkerToolName(String? name) =>
    _sessionToolBaseName(name) == 'start_worker';

bool isSessionStopWorkerToolName(String? name) =>
    _sessionToolBaseName(name) == 'stop_worker';

bool isSessionWorkerCompleteToolName(String? name) =>
    _sessionToolBaseName(name) == 'mark_worker_complete';

bool isSessionToolName(String name) => switch (_sessionToolBaseName(name)) {
  'send_message' ||
  'list_sessions' ||
  'read_session' ||
  'reply_later' ||
  'start_worker' ||
  'stop_worker' ||
  'mark_worker_complete' => true,
  _ => false,
};

/// Whether the result of a session tool only repeats what its card shows.
/// A message that was held back or refused is still worth reading.
bool isRoutineSessionToolResult(String? toolName, String content) {
  final baseName = _sessionToolBaseName(toolName);
  // The list of sessions is for the agent; the one-line card says it looked.
  if (baseName == 'list_sessions') return true;
  final text = content.trimLeft();
  if (baseName == 'ask_user_async') {
    return text.startsWith('Question posted.');
  }
  // What the agent read in another session is for the agent as well.
  if (baseName == 'read_session') {
    return text.startsWith('The latest ') ||
        text.contains(' has no messages yet.');
  }
  // The card says the reply was postponed; a refusal says why it was not.
  if (baseName == 'reply_later') {
    return text.startsWith('Your reply to ');
  }
  // A refusal says why; a filtered chat gets an empty result.
  final done = switch (baseName) {
    'start_worker' => 'Started the worker ',
    'stop_worker' => 'Stopped the worker ',
    'mark_worker_complete' => 'Marked complete.',
    _ => null,
  };
  if (done != null) return text.isEmpty || text.startsWith(done);
  if (baseName != 'send_message') return false;
  return text.isEmpty ||
      text.startsWith('Delivered to ') ||
      text.startsWith('Queued for ');
}
