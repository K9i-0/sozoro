import 'messages.dart';

/// A sub-agent whose conversation the Bridge can send
/// (`get_subagent_transcript`): named by its own id, or by the tool call that
/// started it.
class SubagentRef {
  final String? agentId;
  final String? toolUseId;

  /// What the sub-agent was asked to do, in a few words.
  final String? title;

  /// The whole task, when the card has it.
  final String? task;

  /// Whether the conversation starts with the task. A Codex thread leaves it
  /// out.
  bool get conversationHasTask => toolUseId != null;

  const SubagentRef.agent(String this.agentId, {this.title, this.task})
    : toolUseId = null;
  const SubagentRef.toolUse(String this.toolUseId, {this.title, this.task})
    : agentId = null;

  /// The sub-agent a tool call started, or null when it did not start one.
  static SubagentRef? fromToolUse({
    required String toolUseId,
    required String name,
    required Map<String, dynamic> input,
  }) {
    switch (name) {
      case 'Task' || 'Agent' when toolUseId.isNotEmpty:
        return SubagentRef.toolUse(
          toolUseId,
          title: _text(input['description']),
          task: _text(input['prompt']),
        );
      case 'SubAgent':
        // One Codex call can also wait for several sub-agents.
        final ids = input['receiverThreadIds'];
        if (ids is! List || ids.length != 1) return null;
        final id = _text(ids.single);
        final prompt = _text(input['prompt']);
        // Only the card shows what was sent to a sub-agent later on.
        final starts = input['tool'] == 'spawnAgent';
        if (id == null || (prompt != null && !starts)) return null;
        return SubagentRef.agent(
          id,
          title: _text(input['agentPath'])?.split('/').last,
          task: prompt,
        );
      default:
        return null;
    }
  }

  static SubagentRef? fromTask(BackgroundTaskInfo task) =>
      switch (task.taskType) {
        'local_agent' || 'codex_agent' => SubagentRef.agent(
          task.taskId,
          title: _text(task.description),
        ),
        _ => null,
      };

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;
}
