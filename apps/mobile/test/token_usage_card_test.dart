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
        'claude': {
          ..._tokens(10, 90, 0.5),
          'models': {
            'claude-haiku-4-5': _tokens(6, 64, 0.1),
            'claude-opus-5-6': _tokens(4, 16, 0.4),
          },
        },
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

  test('splits a provider by model, with what is left at the end', () {
    List<(String?, int, double)> models(TokenUsagePeriod period) => [
      for (final (:id, :totals) in tokenUsageByModel(
        view(period).providers
            .firstWhere((p) => p.provider == Provider.claude)
            .totals,
      ))
        (id, totals.tokens, totals.usd),
    ];
    const known = [('claude-opus-5-6', 20, 0.4), ('claude-haiku-4-5', 70, 0.1)];
    expect(models(TokenUsagePeriod.today), [
      known.first,
      known.last,
      // 100 in total.
      (null, 10, 0.0),
    ]);
    // Sunday was recorded without models.
    final week = models(TokenUsagePeriod.week);
    expect(week.take(2), known);
    expect(week.last.$2, 1010);
    expect(week.last.$3, closeTo(2, 1e-9));
    expect(tokenUsageByModel(const TokenUsageTotals(inputTokens: 5)), isEmpty);
    // Less than 0.01 by a rounding error.
    const cent = TokenUsageTotals(
      usd: 0.03,
      models: {'a': TokenUsageTotals(usd: 0.02)},
    );
    expect(tokenUsageByModel(cent), hasLength(2));
  });

  test('adds up a model over several days', () {
    const day = TokenUsageTotals(
      inputTokens: 1,
      models: {'a': TokenUsageTotals(inputTokens: 1, usd: 1)},
    );
    const next = TokenUsageTotals(
      inputTokens: 5,
      models: {
        'a': TokenUsageTotals(inputTokens: 2, usd: 1),
        'b': TokenUsageTotals(inputTokens: 3, unpriced: true),
      },
    );
    final sum = (day + next).models;
    expect((sum['a']!.tokens, sum['a']!.usd), (3, 2));
    expect((sum['b']!.tokens, sum['b']!.unpriced), (3, true));
  });

  test('names models', () {
    expect(tokenUsageModelLabel('claude-opus-5-6'), 'Opus 5.6');
    expect(tokenUsageModelLabel('claude-sonnet-5.5'), 'Sonnet 5.5');
    expect(tokenUsageModelLabel('gpt-6.2-sol'), 'GPT-6.2 Sol');
    expect(tokenUsageModelLabel('gemini-4-neon'), 'Gemini 4 Neon');
    expect(tokenUsageModelLabel('auto'), 'Auto');
    expect(tokenUsageModelLabel('org/My_model:7b'), 'org/My_model:7b');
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

      // Only a tool with models can be opened.
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
      expect(find.text('Opus 5.6'), findsNothing);
      await tester.tap(find.text('Claude'));
      await tester.pumpAndSettle();
      expect(find.text('Opus 5.6'), findsOneWidget);
      expect(find.text(r'≈$0.40'), findsOneWidget);
      expect(find.text('Model not recorded'), findsOneWidget);

      // Interrupt the first transition. The final label and cost should
      // already occupy their settled positions while fading in.
      await tester.tap(find.text('This week'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      await tester.tap(find.text('This month'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(find.text('11.1K tokens'), findsOneWidget);
      final cost = find.byKey(const ValueKey('token_usage_cost'));
      final costPosition = tester.getTopLeft(cost);
      await tester.pumpAndSettle();
      expect(find.text('11.1K tokens'), findsOneWidget);
      expect(tester.getTopLeft(cost), costPosition);
      expect(find.byKey(const ValueKey('token_usage_codex')), findsOneWidget);
      expect(find.textContaining('without a known price'), findsOneWidget);
      // It stays open for the other period.
      expect(find.text('Opus 5.6'), findsOneWidget);
      await tester.tap(find.text('Claude'));
      await tester.pumpAndSettle();
      expect(find.text('Opus 5.6'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a long name and large text fit on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 1200);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final bridge = _Bridge();
    addTearDown(bridge.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: TokenUsageCard(bridgeService: bridge, embedded: false),
          ),
        ),
      ),
    );
    const model = 'org/A_model_with_a_long_name:7b';
    final usage = _tokens(888000, 0, 45);
    bridge.results.add(
      ServerMessage.fromJson({
        'type': 'token_usage_result',
        'today': '2026-12-31',
        'days': [
          {
            'date': '2026-12-31',
            'providers': {
              'claude': {
                ...usage,
                'models': {model: usage},
              },
            },
          },
        ],
      }) as TokenUsageResultMessage,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final cost = find.descendant(
      of: find.byKey(const ValueKey('token_usage_claude_$model')),
      matching: find.text(r'≈$45.00'),
    );
    expect(
      tester.getTopLeft(cost).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text(model)).dy),
    );
  });
}
