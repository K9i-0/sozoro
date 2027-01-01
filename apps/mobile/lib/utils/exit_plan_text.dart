import '../models/messages.dart';

/// Whether [path] is a Claude Code plan file.
bool isClaudePlanFilePath(String path) => path.contains('.claude/plans/');

/// The id of the `ExitPlanMode` tool use in [entry], if it has one.
String? exitPlanModeToolUseId(ChatEntry entry) {
  if (entry is! ServerChatEntry) return null;
  final message = entry.message;
  if (message is! AssistantServerMessage) return null;
  for (final content in message.message.content) {
    if (content is ToolUseContent && content.name == 'ExitPlanMode') {
      return content.id;
    }
  }
  return null;
}

/// The plan each `ExitPlanMode` call presented, keyed by its tool use id.
///
/// Claude Code sends the plan it shows for approval as the permission
/// request's `input.plan`, so that wins. Otherwise the call's own
/// `input.plan`, else the latest plan-file Write at or before the call.
/// A Write after a call belongs to a later revision and is not used for it.
Map<String, String> resolveExitPlanTexts(List<ChatEntry> entries) {
  final requested = <String, String>{};
  for (final entry in entries) {
    if (entry is! ServerChatEntry) continue;
    final message = entry.message;
    if (message is! PermissionRequestMessage) continue;
    if (message.toolName != 'ExitPlanMode') continue;
    final plan = message.input['plan']?.toString();
    if (plan != null && plan.isNotEmpty) requested[message.toolUseId] = plan;
  }

  final result = <String, String>{};
  String? latestWritten;
  for (final entry in entries) {
    if (entry is! ServerChatEntry) continue;
    final message = entry.message;
    // A later plan can be among messages that are not loaded.
    if (message is DroppedHistoryRowMessage) latestWritten = null;
    if (message is! AssistantServerMessage) continue;
    for (final content in message.message.content) {
      if (content is! ToolUseContent) continue;
      if (content.name == 'Write') {
        final filePath = content.input['file_path']?.toString() ?? '';
        if (!isClaudePlanFilePath(filePath)) continue;
        final plan = content.input['content']?.toString();
        if (plan != null && plan.isNotEmpty) latestWritten = plan;
      } else if (content.name == 'ExitPlanMode') {
        final own = content.input['plan']?.toString();
        final plan =
            requested[content.id] ??
            (own != null && own.isNotEmpty ? own : null) ??
            latestWritten;
        if (plan != null) result[content.id] = plan;
      }
    }
  }
  return result;
}

/// The resolved plan for [entry] when it holds an `ExitPlanMode` call.
String? exitPlanTextFor(ChatEntry entry, Map<String, String> plans) {
  final id = exitPlanModeToolUseId(entry);
  return id == null ? null : plans[id];
}
