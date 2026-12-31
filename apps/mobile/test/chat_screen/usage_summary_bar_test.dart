import 'package:ccpocket/features/claude_session/widgets/usage_summary_bar.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/chat_test_helpers.dart';

void main() {
  for (final provider in ['claude', 'codex']) {
    testWidgets('$provider shows the context and the estimated cost', (
      tester,
    ) async {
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
      // A Bridge that does not send the usage leaves Codex without the bar.
      expect(
        find.byType(UsageSummaryBar),
        provider == 'codex' ? findsNothing : findsOneWidget,
      );

      await emitAndPump(tester, bridge, [
        const HistoryMessage(messages: []),
        const SessionUsageMessage(
          contextUsage: AcpContextUsage(used: 50000, size: 200000),
          cost: SessionCost(usd: 1.234, estimated: true),
        ),
        const StatusMessage(status: ProcessStatus.idle),
      ]);

      final bar = find.byType(UsageSummaryBar);
      expect(bar, findsOneWidget);
      expect(
        find.descendant(of: bar, matching: find.textContaining(r'≈$1.23')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.textContaining('25%')),
        findsOneWidget,
      );
    });
  }

  testWidgets('no sum of the loaded messages next to what the Bridge reports', (
    tester,
  ) async {
    final bridge = MockBridgeService();
    addTearDown(bridge.dispose);
    await tester.pumpWidget(await buildTestClaudeSessionScreen(bridge: bridge));
    await pumpN(tester);
    await emitAndPump(tester, bridge, [
      const HistoryMessage(
        messages: [ResultMessage(subtype: 'success', cost: 1.2)],
      ),
      const StatusMessage(status: ProcessStatus.idle),
    ]);
    final cost = find.byKey(const ValueKey('usage_summary_cost'));
    expect(cost, findsOneWidget);

    await emitAndPump(tester, bridge, [
      const SessionUsageMessage(
        contextUsage: AcpContextUsage(used: 50000, size: 200000),
      ),
    ]);
    expect(find.byKey(const ValueKey('usage_summary_context')), findsOneWidget);
    expect(cost, findsNothing);
  });
}
