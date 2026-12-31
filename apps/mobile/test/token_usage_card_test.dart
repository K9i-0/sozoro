import 'dart:async';

import 'package:ccpocket/features/settings/models/token_usage_period.dart';
import 'package:ccpocket/features/settings/widgets/token_usage_card.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Map<String, dynamic> _tokens(int input, int cached, double usd) => {
  'inputTokens': input,
  'cachedInputTokens': cached,
  'outputTokens': 0,
  'usd': usd,
};

/// Thursday, the last day of the year.
final _json = {
  'type': 'token_usage_result',
  'today': '2026-12-31',
  'days': [
    {
      'date': '2026-12-01',
      'providers': {
        'codex': {..._tokens(1000, 9000, 1), 'unpriced': true},
      },
    },
    {
      'date': '2026-12-27',
      'providers': {'claude': _tokens(100, 900, 2)},
    },
    {
      'date': '2026-12-31',
      'providers': {
        'claude': _tokens(10, 90, 0.5),
        'copilot': _tokens(0, 0, 0.25),
        'later-cli': _tokens(5, 5, 5),
      },
    },
  ],
};
final _usage = ServerMessage.fromJson(_json) as TokenUsageResultMessage;

class _Bridge extends BridgeService {
  final results = StreamController<TokenUsageResultMessage>.broadcast();
  int requests = 0;

  @override
  Stream<TokenUsageResultMessage> get tokenUsageResults => results.stream;

  @override
  void requestTokenUsage() => requests++;
}

void main() {
  TokenUsageView view(TokenUsagePeriod period, {int firstDayOfWeek = 0}) =>
      TokenUsageView.of(_usage, period, firstDayOfWeek: firstDayOfWeek);

  test('sums the days of a period', () {
    final today = view(TokenUsagePeriod.today);
    expect((today.total.tokens, today.total.usd), (100, 0.75));
    expect(today.chart, hasLength(7));
    expect(today.chart.last.date, _usage.today);

    // The week starts on Sunday the 27th, or on Monday the 28th.
    final week = view(TokenUsagePeriod.week);
    expect(week.chart.first.date, DateTime.utc(2026, 12, 27));
    expect(week.total.tokens, 1100);
    final fromMonday = view(TokenUsagePeriod.week, firstDayOfWeek: 1);
    expect(fromMonday.chart.first.date, DateTime.utc(2026, 12, 28));
    expect(fromMonday.total.tokens, 100);

    final month = view(TokenUsagePeriod.month);
    expect(month.chart, hasLength(31));
    expect(month.total.tokens, 11100);
    expect(month.total.unpriced, isTrue);
    expect(month.providers.map((p) => p.provider), [
      Provider.codex,
      Provider.claude,
      Provider.copilot,
    ]);
  });

  test('formats large numbers', () {
    expect(formatTokens(5700000000, 'ja'), '57億');
    expect(formatTokens(5700000000, 'en'), '5.7B');
    expect(formatUsd(1.234, 'ja'), r'≈$1.23');
    expect(formatUsd(1234.5, 'en'), r'≈$1,235');
  });

  for (final embedded in [true, false]) {
    testWidgets('switches between the periods (embedded: $embedded)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final bridge = _Bridge();
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: TokenUsageCard(bridgeService: bridge, embedded: embedded),
            ),
          ),
        ),
      );
      expect(bridge.requests, 1);
      // Nothing from an older Bridge.
      expect(find.byKey(const ValueKey('token_usage_card')), findsNothing);

      bridge.results.add(_usage);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('100 tokens'), findsOneWidget);
      expect(find.text(r'≈$0.75'), findsOneWidget);
      expect(find.byKey(const ValueKey('token_usage_codex')), findsNothing);
      expect(find.byKey(const ValueKey('token_usage_copilot')), findsOneWidget);

      await tester.tap(find.text('This month'));
      await tester.pumpAndSettle();
      expect(find.text('11.1K tokens'), findsOneWidget);
      expect(find.byKey(const ValueKey('token_usage_codex')), findsOneWidget);
      expect(find.textContaining('without a known price'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
