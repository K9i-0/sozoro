import 'dart:convert';

import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/chat_test_helpers.dart';

void main() {
  // An older Bridge has no pages for the chat itself.
  for (final (provider, boundary) in [
    ('claude', true),
    ('codex', false),
    ('claude', false),
  ]) {
    testWidgets('opens $provider transcript (marker $boundary)', (
      tester,
    ) async {
      final bridge = MockBridgeService();
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        await (provider == 'codex'
            ? buildTestCodexSessionScreen(bridge: bridge)
            : buildTestClaudeSessionScreen(bridge: bridge)),
      );
      await pumpN(tester);
      await emitAndPump(tester, bridge, [
        if (boundary)
          PastHistoryMessage(
            claudeSessionId: 'provider-session',
            messages: [
              PastMessage.fromJson({'role': 'compaction', 'uuid': 'before'}),
            ],
          ),
        HistoryMessage(
          olderHistoryAvailable: true,
          messages: [
            // A filtered snapshot can have no displayable rows at all.
            if (boundary || provider == 'codex')
              makeAssistantMessage('last', 'Latest'),
          ],
        ),
        const StatusMessage(status: ProcessStatus.idle),
      ]);
      await pumpN(tester);
      await tester.tap(
        find.byKey(const ValueKey('older_history_transcript_button')),
      );
      await pumpN(tester, count: 10);
      final request = bridge.sentMessages
          .map((m) => jsonDecode(m.toJson()) as Map<String, dynamic>)
          .singleWhere((m) => m['type'] == 'get_session_transcript');
      await emitAndPump(tester, bridge, [
        SessionTranscriptMessage(
          requestId: request['requestId'] as String,
          sessionId: testSessionId,
          provider: provider,
          startIndex: 0,
          endIndex: 1,
          total: 1,
          messages: [
            PastMessage.fromJson({
              'role': 'user',
              'content': 'Recovered prompt',
            }),
          ],
        ),
      ]);
      expect(find.text('Recovered prompt', findRichText: true), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
