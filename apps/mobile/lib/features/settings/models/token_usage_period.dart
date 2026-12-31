import '../../../models/messages.dart';

enum TokenUsagePeriod { today, week, month }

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
