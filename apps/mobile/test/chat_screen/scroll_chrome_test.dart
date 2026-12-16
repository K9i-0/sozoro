import 'package:ccpocket/features/chat_session/widgets/chat_message_list.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/chat_chrome.dart';
import 'helpers/chat_test_helpers.dart';

void main() {
  for (final provider in ['claude', 'codex']) {
    final input = find.byKey(const ValueKey('message_input'));
    final timeline = find.descendant(
      of: find.byType(ChatMessageList),
      matching: find.byType(ListView),
    );
    Future<MockBridgeService> pumpChat(WidgetTester tester) async {
      tester.view.physicalSize = const Size(430, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final bridge = MockBridgeService();
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        await (provider == 'codex'
            ? buildTestCodexSessionScreen(bridge: bridge)
            : buildTestClaudeSessionScreen(bridge: bridge)),
      );
      await pumpN(tester);
      await emitAndPump(tester, bridge, [
        HistoryMessage(
          messages: [
            for (var i = 0; i < 24; i++)
              makeAssistantMessage('message-$i', 'Message $i\n\nMore text'),
          ],
        ),
        const StatusMessage(status: ProcessStatus.idle),
      ]);
      await pumpN(tester);
      return bridge;
    }

    testWidgets(
      '$provider releases composer focus across an approval',
      (tester) async {
        final bridge = await pumpChat(tester);
        await tester.enterText(input, 'Saved draft');
        await tester.pump();
        await emitAndPump(tester, bridge, [
          makeBashPermission('request'),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN(tester);
        expect(input, findsNothing);
        await tester.tap(find.byKey(const ValueKey('approve_button')));
        await pumpN(tester);
        await checkUnfocusedDraft(tester, input: input, timeline: timeline);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets(
      '$provider keeps the empty composer visible in history',
      (tester) async {
        await pumpChat(tester);
        final frame = find.byKey(const ValueKey('floating_composer_frame'));
        final before = tester.getRect(frame);
        tester.widget<ListView>(timeline).controller!.jumpTo(0);
        await tester.pump();
        await tester.drag(timeline, const Offset(0, 250));
        await pumpN(tester);
        final header = find.byKey(
          const ValueKey('collapsible_chat_appbar_slide'),
        );
        expect(
          tester.widget<AnimatedSlide>(header).offset,
          const Offset(0, -1),
        );
        expect(tester.getRect(frame), before);
        expect(input.hitTestable(), findsOneWidget);
        final latest = find.byKey(const ValueKey('scroll_to_bottom_button'));
        expect(latest.hitTestable(), findsOneWidget);
        expect(tester.getBottomLeft(latest).dy, lessThanOrEqualTo(before.top));
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets(
      '$provider only manual history scrolling dismisses the keyboard',
      (tester) async {
        final bridge = await pumpChat(tester);
        await checkScrollingWhileComposing(
          tester,
          input: input,
          timeline: timeline,
          reverse: true,
          receiveMessage: () => emitAndPump(tester, bridge, [
            const StatusMessage(status: ProcessStatus.running),
            const StreamDeltaMessage(text: 'New reply'),
          ]),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }
}
