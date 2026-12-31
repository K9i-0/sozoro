import 'dart:async';
import 'dart:math';

import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import '../../../theme/provider_style.dart';
import '../../../widgets/codex_effort_slider.dart' show codexModelDisplayName;
import '../../../widgets/session_card/settings_summary.dart'
    show formatCompactModelName;
import '../models/token_usage_period.dart';

/// Tokens used through the connected Bridge today, this week or this month,
/// and what they would cost at API prices. Hidden for a Bridge that does not
/// record them.
class TokenUsageCard extends StatefulWidget {
  final BridgeService bridgeService;

  /// Renders without a card, for use inside another one.
  final bool embedded;

  const TokenUsageCard({
    super.key,
    required this.bridgeService,
    this.embedded = false,
  });

  @override
  State<TokenUsageCard> createState() => _TokenUsageCardState();
}

class _TokenUsageCardState extends State<TokenUsageCard> {
  TokenUsageResultMessage? _usage;
  TokenUsagePeriod _period = TokenUsagePeriod.today;
  final _open = <Provider>{};
  late final StreamSubscription<TokenUsageResultMessage> _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.bridgeService.tokenUsageResults.listen(
      (usage) => setState(() => _usage = usage),
    );
    widget.bridgeService.requestTokenUsage();
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    if (usage == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final locale = Localizations.localeOf(context).toString();
    final view = TokenUsageView.of(
      usage,
      _period,
      firstDayOfWeek: MaterialLocalizations.of(context).firstDayOfWeekIndex,
    );
    final total = view.total;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 600);
    final summaryDuration = duration == Duration.zero
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
    );
    final content = Column(
      key: const ValueKey('token_usage_card'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.tokenUsageTitle, style: theme.textTheme.titleSmall),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<TokenUsagePeriod>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              for (final period in TokenUsagePeriod.values)
                ButtonSegment(
                  value: period,
                  label: Text(switch (period) {
                    TokenUsagePeriod.today => l.tokenUsageToday,
                    TokenUsagePeriod.week => l.tokenUsageThisWeek,
                    TokenUsagePeriod.month => l.tokenUsageThisMonth,
                  }),
                ),
            ],
            selected: {_period},
            onSelectionChanged: (value) =>
                setState(() => _period = value.single),
          ),
        ),
        const SizedBox(height: 14),
        // Lay out the final compact units once. Counting through intermediate
        // values can push the cost onto another line and back mid-transition.
        AnimatedSize(
          alignment: AlignmentDirectional.topStart,
          duration: summaryDuration,
          curve: Curves.easeOutCubic,
          child: TweenAnimationBuilder<double>(
            key: ValueKey(_period),
            tween: Tween(begin: 0, end: 1),
            duration: summaryDuration,
            curve: Curves.easeOut,
            builder: (_, opacity, child) =>
                Opacity(opacity: opacity, child: child),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.end,
                  spacing: 12,
                  children: [
                    Text(
                      l.tokenUsageTokens(formatTokens(total.tokens, locale)),
                      key: const ValueKey('token_usage_total'),
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (total.usd > 0)
                      Text(
                        formatUsd(total.usd, locale),
                        key: const ValueKey('token_usage_cost'),
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: cs.primary,
                        ),
                      ),
                  ],
                ),
                if (total.tokens > 0)
                  Text(
                    l.tokenUsageCached(
                      NumberFormat.percentPattern(locale)
                          .format(total.cachedInputTokens / total.tokens),
                    ),
                    style: muted,
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        ExcludeSemantics(
          // The bars grow; what is below must not move.
          child: SizedBox(
            height: _Chart.height,
            child: _Chart(
              key: ValueKey(_period),
              view: view,
              highlightToday: _period == TokenUsagePeriod.today,
              locale: locale,
              duration: duration,
            ),
          ),
        ),
        const SizedBox(height: 10),
        for (final (:provider, :totals) in view.providers)
          _ProviderRow(
            provider: provider,
            totals: totals,
            locale: locale,
            open: _open.contains(provider),
            onTap: () =>
                setState(() => _open.remove(provider) || _open.add(provider)),
          ),
        const SizedBox(height: 6),
        Text(
          [
            if (usage.days.isEmpty) l.tokenUsageEmpty,
            l.tokenUsageNote,
            if (total.unpriced) l.tokenUsageUnpriced,
          ].join('\n'),
          style: muted,
        ),
      ],
    );
    if (widget.embedded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: content,
      );
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(padding: const EdgeInsets.all(16), child: content),
    );
  }
}

/// `12.3M` or, where the language groups by 10,000, `1230万`.
@visibleForTesting
String formatTokens(int tokens, String locale) =>
    NumberFormat.compact(locale: locale).format(tokens);

/// `≈$1.23`; without cents from 100 USD.
@visibleForTesting
String formatUsd(double usd, String locale) =>
    '≈${NumberFormat.currency(locale: locale, symbol: r'$', customPattern: '¤#,##0.00', decimalDigits: usd >= 100 ? 0 : 2).format(usd)}';

/// `Opus 5.6`, `GPT-6.2 Sol` or `Gemini 4 Neon`; other ids stay as they are.
@visibleForTesting
String tokenUsageModelLabel(String id) {
  if (id.startsWith('claude-')) {
    // Copilot writes the version with a dot.
    return formatCompactModelName(id.replaceAll('.', '-'));
  }
  if (!RegExp(r'^[a-z][a-z0-9.-]*$').hasMatch(id)) return id;
  final name = codexModelDisplayName(id);
  return id.startsWith('gpt-') ? 'GPT-$name' : name;
}

/// The totals of a provider. A tap shows its models, if they are known.
class _ProviderRow extends StatelessWidget {
  final Provider provider;
  final TokenUsageTotals totals;
  final String locale;
  final bool open;
  final VoidCallback onTap;

  const _ProviderRow({
    required this.provider,
    required this.totals,
    required this.locale,
    required this.open,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final models = tokenUsageByModel(totals);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final row = _UsageRow(
      key: ValueKey('token_usage_${provider.value}'),
      leading: ProviderIcon(
        provider,
        size: 16,
        color: providerStyleFor(context, provider).foreground,
      ),
      label: provider.label,
      totals: totals,
      locale: locale,
      trailing: models.isEmpty
          ? null
          : Icon(
              open ? Icons.expand_less : Icons.expand_more,
              size: 18,
              color: muted,
            ),
    );
    if (models.isEmpty) return row;
    return Column(
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: row,
            ),
          ),
        ),
        if (open)
          for (final (:id, :totals) in models)
            _UsageRow(
              key: ValueKey('token_usage_${provider.value}_${id ?? ''}'),
              label: id == null
                  ? AppLocalizations.of(context).tokenUsageUnknownModel
                  : tokenUsageModelLabel(id),
              totals: totals,
              locale: locale,
              color: muted,
            ),
      ],
    );
  }
}

/// A name with its tokens and cost.
class _UsageRow extends StatelessWidget {
  final Widget? leading;
  final String label;
  final Widget? trailing;
  final TokenUsageTotals totals;
  final String locale;
  final Color? color;

  const _UsageRow({
    super.key,
    this.leading,
    required this.label,
    this.trailing,
    required this.totals,
    required this.locale,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final numbers = TextStyle(
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Align(alignment: Alignment.centerLeft, child: leading),
          ),
          Expanded(
            // The numbers go below a name that leaves no room for them.
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(label, style: TextStyle(color: color)),
                    ),
                    ?trailing,
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // An older Bridge records no tokens for Copilot.
                    Text(
                      totals.tokens > 0
                          ? formatTokens(totals.tokens, locale)
                          : '–',
                      style: numbers,
                    ),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 84),
                        child: Text(
                          totals.usd > 0 ? formatUsd(totals.usd, locale) : '–',
                          textAlign: TextAlign.end,
                          style: numbers.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Tokens per day, stacked by provider.
class _Chart extends StatelessWidget {
  static const _barHeight = 96.0;
  static const _baseline = 2.0;
  static const _gap = 4.0;
  static const _labelHeight = 16.0;
  static const height = _barHeight + _baseline + _gap + _labelHeight;

  final TokenUsageView view;
  final bool highlightToday;
  final String locale;
  final Duration duration;

  const _Chart({
    super.key,
    required this.view,
    required this.highlightToday,
    required this.locale,
    required this.duration,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    int tokensOf(Map<Provider, TokenUsageTotals> day) =>
        day.values.fold(0, (sum, totals) => sum + totals.tokens);
    final most = view.chart.map((day) => tokensOf(day.providers)).fold(1, max);
    final isMonth = view.chart.length > 7;
    final weekday = DateFormat.E(locale);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, progress, _) => Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (:date, :providers) in view.chart)
            Expanded(
              child: Opacity(
                opacity: highlightToday && date != view.today ? 0.4 : 1,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isMonth ? 1 : 6,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(isMonth ? 2 : 4),
                        child: Column(
                          children: [
                            for (final provider in Provider.values)
                              if (providers[provider]?.tokens case final tokens?
                                  when tokens > 0)
                                Container(
                                  height: _barHeight * progress * tokens / most,
                                  color: providerStyleFor(
                                    context,
                                    provider,
                                  ).foreground,
                                ),
                            // The baseline, also of a day without usage.
                            Container(
                              height: _baseline,
                              color: cs.outlineVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: _gap),
                    SizedBox(
                      height: _labelHeight,
                      child: OverflowBox(
                        maxWidth: 40,
                        child: Text(
                          !isMonth
                              ? weekday.format(date)
                              : date.day % 7 == 1
                              ? '${date.day}'
                              : '',
                          maxLines: 1,
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                            fontSize: 10,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
