import '../../../models/messages.dart';

enum TokenUsagePeriod { today, week, month }

/// The models of a provider, most expensive first. Usage whose model was not
/// recorded comes last, with null. Empty when no model was.
List<({String? id, TokenUsageTotals totals})> tokenUsageByModel(
  TokenUsageTotals provider,
) {
  if (provider.models.isEmpty) return const [];
  final models =
      [
        for (final MapEntry(:key, :value) in provider.models.entries)
          (id: key, totals: value),
      ]..sort(
        (a, b) => switch (b.totals.usd.compareTo(a.totals.usd)) {
          0 => b.totals.tokens.compareTo(a.totals.tokens),
          final order => order,
        },
      );
  final known = provider.models.values.reduce((sum, model) => sum + model);
  final rest = TokenUsageTotals(
    inputTokens: provider.inputTokens - known.inputTokens,
    cachedInputTokens: provider.cachedInputTokens - known.cachedInputTokens,
    outputTokens: provider.outputTokens - known.outputTokens,
    usd: provider.usd - known.usd,
  );
  return [
    ...models,
    // Less is shown as 0.00, and can be a rounding error.
    if (rest.tokens > 0 || rest.usd > 0.005) (id: null, totals: rest),
  ];
}

/// The part of a [TokenUsageResultMessage] the card shows for a period.
class TokenUsageView {
  /// Oldest first, without gaps.
  final List<({DateTime date, Map<Provider, TokenUsageTotals> providers})>
  chart;

  /// Of the period, most tokens first.
  final List<({Provider provider, TokenUsageTotals totals})> providers;
  final TokenUsageTotals total;
  final DateTime today;

  const TokenUsageView({
    required this.chart,
    required this.providers,
    required this.total,
    required this.today,
  });

  /// [firstDayOfWeek] counts from Sunday, 0, as in MaterialLocalizations.
  factory TokenUsageView.of(
    TokenUsageResultMessage usage,
    TokenUsagePeriod period, {
    required int firstDayOfWeek,
  }) {
    // Plain dates: a day of 23 or 25 hours must not shift them.
    final today = usage.today;
    final weekStart = today.subtract(
      Duration(days: (today.weekday - firstDayOfWeek) % 7),
    );
    final (start, chartStart, chartDays) = switch (period) {
      // One bar says little, so today comes with the days before it.
      TokenUsagePeriod.today => (
        today,
        today.subtract(const Duration(days: 6)),
        7,
      ),
      TokenUsagePeriod.week => (weekStart, weekStart, 7),
      TokenUsagePeriod.month => (
        DateTime.utc(today.year, today.month),
        DateTime.utc(today.year, today.month),
        DateTime.utc(today.year, today.month + 1, 0).day,
      ),
    };
    final byProvider = <Provider, TokenUsageTotals>{};
    for (final MapEntry(key: date, value: day) in usage.days.entries) {
      if (date.isBefore(start) || date.isAfter(today)) continue;
      for (final MapEntry(key: provider, value: totals) in day.entries) {
        byProvider[provider] =
            (byProvider[provider] ?? const TokenUsageTotals()) + totals;
      }
    }
    final providers = [
      for (final MapEntry(:key, :value) in byProvider.entries)
        (provider: key, totals: value),
    ]..sort((a, b) => b.totals.tokens.compareTo(a.totals.tokens));
    return TokenUsageView(
      today: today,
      chart: [
        for (var i = 0; i < chartDays; i++)
          if (chartStart.add(Duration(days: i)) case final date)
            (date: date, providers: usage.days[date] ?? const {}),
      ],
      providers: providers,
      total: byProvider.values.fold(
        const TokenUsageTotals(),
        (sum, totals) => sum + totals,
      ),
    );
  }
}
