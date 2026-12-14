import 'package:ccpocket/features/chat_session/widgets/chat_message_list.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/widgets/approval_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patrol_finders/patrol_finders.dart';

import 'helpers/chat_test_helpers.dart';

void main() {
  late MockBridgeService bridge;

  setUp(() {
    bridge = MockBridgeService();
  });

  tearDown(() {
    bridge.dispose();
  });

  group('Approval overlay collapse and expand', () {
    patrolWidgetTest(
      'collapses Bash approval into mini bar, expands chat area, blocks shortcut while collapsed, and re-expands on tap',
      ($) async {
        $.tester.view.physicalSize = const Size(400, 800);
        $.tester.view.devicePixelRatio = 1;
        addTearDown($.tester.view.reset);

        await $.pumpWidget(await buildTestClaudeSessionScreen(bridge: bridge));
        await pumpN($.tester);

        await emitAndPump($.tester, bridge, [
          for (var i = 0; i < 16; i++)
            makeAssistantMessage(
              'msg-$i',
              'Historical message $i with details to scroll back to.',
            ),
          const PermissionRequestMessage(
            toolUseId: 'bash-1',
            toolName: 'Bash',
            input: {'command': 'git diff --stat\nflutter test'},
          ),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN($.tester);

        final expandedChatHeight = $.tester
            .getSize(find.byType(ChatMessageList))
            .height;
        expect(find.byKey(const ValueKey('approve_button')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('collapse_approval_button')),
          findsOneWidget,
        );

        // Collapse via header button.
        await $.tester.tap(
          find.byKey(const ValueKey('collapse_approval_button')),
        );
        await pumpN($.tester);

        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('approve_button')), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('collapsed_approval_bar')),
            matching: find.textContaining('git diff --stat'),
          ),
          findsOneWidget,
        );

        final collapsedChatHeight = $.tester
            .getSize(find.byType(ChatMessageList))
            .height;
        expect(collapsedChatHeight, greaterThan(expandedChatHeight + 100));

        // User can scroll back through chat history while collapsed.
        final chatScrollable = find
            .descendant(
              of: find.byType(ChatMessageList),
              matching: find.byType(Scrollable),
            )
            .first;
        final chatPosition = $.tester
            .state<ScrollableState>(chatScrollable)
            .position;
        expect(chatPosition.maxScrollExtent, greaterThan(0));
        await $.tester.drag(find.byType(ChatMessageList), const Offset(0, 300));
        await pumpN($.tester);
        expect(chatPosition.pixels, greaterThan(0));

        // Approval shortcut must not fire while collapsed.
        await $.tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await $.tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await $.tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await pumpN($.tester);
        expect(findSentMessage(bridge, 'approve'), isNull);

        // Tap the mini bar to re-expand.
        await $.tester.tap(
          find.byKey(const ValueKey('collapsed_approval_bar')),
        );
        await pumpN($.tester);

        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('approve_button')), findsOneWidget);

        // Now approving works normally.
        await $.tester.tap(find.byKey(const ValueKey('approve_button')));
        await pumpN($.tester);
        expect(findSentMessage(bridge, 'approve')?['id'], 'bash-1');
      },
    );

    patrolWidgetTest(
      'swiping down on header collapses and swiping up on mini bar expands',
      ($) async {
        $.tester.view.physicalSize = const Size(400, 800);
        $.tester.view.devicePixelRatio = 1;
        addTearDown($.tester.view.reset);

        await $.pumpWidget(await buildTestClaudeSessionScreen(bridge: bridge));
        await pumpN($.tester);

        await emitAndPump($.tester, bridge, [
          makeBashPermission('bash-swipe'),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN($.tester);

        await $.tester.drag(
          find.descendant(
            of: find.byType(ApprovalBar),
            matching: find.text('Command Approval'),
          ),
          const Offset(0, 60),
        );
        await pumpN($.tester);

        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsOneWidget,
        );

        await $.tester.drag(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          const Offset(0, -60),
        );
        await pumpN($.tester);

        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('approve_button')), findsOneWidget);
      },
    );

    patrolWidgetTest(
      'auto-expands when a new approval request arrives while collapsed',
      ($) async {
        $.tester.view.physicalSize = const Size(400, 800);
        $.tester.view.devicePixelRatio = 1;
        addTearDown($.tester.view.reset);

        await $.pumpWidget(await buildTestClaudeSessionScreen(bridge: bridge));
        await pumpN($.tester);

        await emitAndPump($.tester, bridge, [
          makeBashPermission('bash-first'),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN($.tester);

        await $.tester.tap(
          find.byKey(const ValueKey('collapse_approval_button')),
        );
        await pumpN($.tester);
        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsOneWidget,
        );

        // First approval resolves externally and a new approval arrives.
        await emitAndPump($.tester, bridge, [
          const PermissionResolvedMessage(toolUseId: 'bash-first'),
          const PermissionRequestMessage(
            toolUseId: 'bash-second',
            toolName: 'Bash',
            input: {'command': 'npm run build'},
          ),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN($.tester);

        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('approve_button')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ApprovalBar),
            matching: find.text('npm run build'),
          ),
          findsOneWidget,
        );
      },
    );

    patrolWidgetTest(
      'preserves multi-question AskUserQuestion progress and draft across collapse/expand',
      ($) async {
        $.tester.view.physicalSize = const Size(400, 800);
        $.tester.view.devicePixelRatio = 1;
        addTearDown($.tester.view.reset);

        await $.pumpWidget(await buildTestClaudeSessionScreen(bridge: bridge));
        await pumpN($.tester);

        await emitAndPump($.tester, bridge, [
          makeAskQuestionMessage('ask-multi', [
            {
              'question': 'Which database?',
              'header': 'Database',
              'options': [
                {'label': 'SQLite', 'description': 'Embedded DB'},
                {'label': 'PostgreSQL', 'description': 'Server DB'},
              ],
              'multiSelect': false,
            },
            {
              'question': 'Which auth strategy?',
              'header': 'Auth',
              'options': [
                {'label': 'JWT', 'description': 'Stateless tokens'},
                {'label': 'Cookie', 'description': 'Session cookies'},
              ],
              'multiSelect': false,
            },
          ]),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN($.tester);

        // Answer question 1 -> advances to page 2/3.
        await $.tester.tap(find.text('PostgreSQL'));
        await $.tester.pumpAndSettle();
        expect(find.text('Which auth strategy?'), findsOneWidget);

        // Collapse to mini bar.
        await $.tester.tap(
          find.byKey(const ValueKey('collapse_approval_button')),
        );
        await pumpN($.tester);

        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsOneWidget,
        );
        expect(find.textContaining('(2/3)'), findsOneWidget);
        expect(find.text('Which auth strategy?'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('collapsed_approval_bar')),
            matching: find.byType(LinearProgressIndicator),
          ),
          findsOneWidget,
        );

        // Re-expand and verify page 2 is still active and page 1 answer survived.
        await $.tester.tap(
          find.byKey(const ValueKey('collapsed_approval_bar')),
        );
        await pumpN($.tester);

        expect(find.text('Which auth strategy?'), findsOneWidget);
        await $.tester.tap(find.text('JWT'));
        await $.tester.pumpAndSettle();

        // Summary page should show both preserved answers.
        expect(find.text('PostgreSQL'), findsOneWidget);
        expect(find.text('JWT'), findsOneWidget);
      },
    );

    patrolWidgetTest(
      'unfocuses plan feedback input on collapse and preserves typed text',
      ($) async {
        $.tester.view.physicalSize = const Size(400, 800);
        $.tester.view.devicePixelRatio = 1;
        addTearDown($.tester.view.reset);

        await setupPlanApproval($, bridge);

        const feedbackKey = ValueKey('plan_feedback_input');
        await $.tester.tap(find.byKey(feedbackKey));
        await $.tester.enterText(find.byKey(feedbackKey), 'Keep tests minimal');
        await pumpN($.tester);

        expect(isEditableTextFocused(), isTrue);

        await $.tester.tap(
          find.byKey(const ValueKey('collapse_approval_button')),
        );
        await pumpN($.tester);

        expect(isEditableTextFocused(), isFalse);
        expect(
          find.byKey(const ValueKey('collapsed_approval_bar')),
          findsOneWidget,
        );

        await $.tester.tap(
          find.byKey(const ValueKey('collapsed_approval_bar')),
        );
        await pumpN($.tester);

        final field = $.tester.widget<TextField>(find.byKey(feedbackKey));
        expect(field.controller?.text, 'Keep tests minimal');
      },
    );

    patrolWidgetTest('collapses and re-expands Codex ToolSuggestionCard', (
      $,
    ) async {
      $.tester.view.physicalSize = const Size(400, 800);
      $.tester.view.devicePixelRatio = 1;
      addTearDown($.tester.view.reset);

      await $.pumpWidget(await buildTestCodexSessionScreen(bridge: bridge));
      await pumpN($.tester);

      await emitAndPump($.tester, bridge, [
        const PermissionRequestMessage(
          toolUseId: 'suggest-1',
          toolName: 'ToolSuggestion',
          input: {
            'toolSuggestion': {
              'type': 'plugin',
              'name': 'Figma',
              'reason': 'Inspect design frames directly',
              'installState': 'ready',
            },
          },
        ),
        const StatusMessage(status: ProcessStatus.waitingApproval),
      ]);
      await pumpN($.tester);

      expect(
        find.byKey(const ValueKey('tool_suggestion_card')),
        findsOneWidget,
      );

      await $.tester.tap(
        find.byKey(const ValueKey('collapse_approval_button')),
      );
      await pumpN($.tester);

      expect(
        find.byKey(const ValueKey('collapsed_approval_bar')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('tool_suggestion_card')), findsNothing);

      await $.tester.tap(find.byKey(const ValueKey('collapsed_approval_bar')));
      await pumpN($.tester);

      expect(
        find.byKey(const ValueKey('tool_suggestion_card')),
        findsOneWidget,
      );
    });
  });
}
