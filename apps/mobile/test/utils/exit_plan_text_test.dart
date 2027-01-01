import 'package:ccpocket/features/claude_session/claude_session_screen.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/utils/exit_plan_text.dart';
import 'package:flutter_test/flutter_test.dart';

ServerChatEntry _assistant(String id, List<AssistantContent> content) =>
    ServerChatEntry(
      AssistantServerMessage(
        message: AssistantMessage(
          id: id,
          role: 'assistant',
          model: 'claude',
          content: content,
        ),
      ),
    );

ServerChatEntry _writePlan(String id, String content) => _assistant(id, [
  ToolUseContent(
    id: 'w-$id',
    name: 'Write',
    input: {'file_path': '/Users/x/.claude/plans/p.md', 'content': content},
  ),
]);

ServerChatEntry _exitPlan(String toolUseId, [Map<String, dynamic>? input]) =>
    _assistant('a-$toolUseId', [
      ToolUseContent(
        id: toolUseId,
        name: 'ExitPlanMode',
        input: input ?? const {},
      ),
    ]);

void main() {
  group('resolveExitPlanTexts', () {
    test('gives each call the plan written before it', () {
      final first = _exitPlan('plan-1');
      final second = _exitPlan('plan-2');
      final plans = resolveExitPlanTexts([
        _writePlan('1', 'FIRST'),
        first,
        _writePlan('2', 'SECOND'),
        second,
      ]);
      expect(exitPlanTextFor(first, plans), 'FIRST');
      expect(exitPlanTextFor(second, plans), 'SECOND');
    });

    test('uses no plan from before messages that are not loaded', () {
      final call = _exitPlan('plan-1');
      final plans = resolveExitPlanTexts([
        _writePlan('1', 'OLD'),
        ServerChatEntry(const DroppedHistoryRowMessage(pageStart: 0)),
        call,
      ]);
      expect(exitPlanTextFor(call, plans), isNull);
    });

    test('prefers the permission request plan, then the call input', () {
      final requested = _exitPlan('plan-1');
      final own = _exitPlan('plan-2', {'plan': 'OWN'});
      final plans = resolveExitPlanTexts([
        _writePlan('1', 'OLD'),
        requested,
        ServerChatEntry(
          const PermissionRequestMessage(
            toolUseId: 'plan-1',
            toolName: 'ExitPlanMode',
            input: {'plan': 'REQUESTED'},
          ),
        ),
        own,
      ]);
      expect(exitPlanTextFor(requested, plans), 'REQUESTED');
      expect(exitPlanTextFor(own, plans), 'OWN');
    });
  });

  test('plan sheet shows the pending plan over an older plan-file Write', () {
    const pending = PermissionRequestMessage(
      toolUseId: 'plan-2',
      toolName: 'ExitPlanMode',
      input: {'plan': 'NEW'},
    );
    final entries = <ChatEntry>[
      _writePlan('1', 'OLD'),
      _exitPlan('plan-1'),
      // Revised with Edit (no new Write), then presented again.
      _assistant('a3', const [
        ToolUseContent(
          id: 'e1',
          name: 'Edit',
          input: {
            'file_path': '/Users/x/.claude/plans/p.md',
            'old_string': 'OLD',
            'new_string': 'NEW',
          },
        ),
      ]),
      _exitPlan('plan-2'),
      ServerChatEntry(pending),
    ];
    expect(extractPlanText(entries, pendingPermission: pending), 'NEW');
  });
}
