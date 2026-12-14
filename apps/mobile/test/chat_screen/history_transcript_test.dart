import 'dart:convert';

import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/chat_test_helpers.dart';

void main() {
  for (final (provider, trimmed, boundary) in [
    ('claude', false, true),
    ('claude', true, true),
    ('codex', true, false),
    ('claude', true, false),
  ]) {
    testWidgets(
      'opens $provider transcript (trimmed $trimmed, marker $boundary)',
      (tester) async {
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
            olderHistoryAvailable: trimmed,
            messages: [
              // A filtered snapshot can have no displayable rows at all.
              if (boundary || provider == 'codex')
                makeAssistantMessage('last', 'Latest'),
            ],
          ),
          const StatusMessage(status: ProcessStatus.idle),
        ]);
        await pumpN(tester);
        final button = boundary
            ? 'context_compaction_transcript_button'
            : 'older_history_transcript_button';
        await tester.tap(find.byKey(ValueKey(button)));
        await pumpN(tester, count: 10);
        final request = bridge.sentMessages
            .map((m) => jsonDecode(m.toJson()) as Map<String, dynamic>)
            .singleWhere((m) => m['type'] == 'get_session_transcript');
        expect(request['untilLatestCompaction'] == true, !trimmed);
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
        expect(
          find.text('Recovered prompt', findRichText: true),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
