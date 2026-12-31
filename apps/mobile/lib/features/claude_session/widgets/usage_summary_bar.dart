import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import 'usage_details_sheet.dart';

/// Compact single-line usage summary shown above the chat: the context window
/// and the cost, the same for every agent. A tap shows the rest. A Bridge that
/// does not report the context window gets all items in the bar instead.
///
/// Horizontally scrollable so it never wraps, keeping the message list visible.
class UsageSummaryBar extends StatelessWidget {
  final double totalCost;
  final Duration? totalDuration;
  final int inputTokens;
  final int cachedInputTokens;
  final int outputTokens;
  final int thoughtTokens;
  final int toolCalls;
  final int fileEdits;

  /// Tokens in the context window and its size.
  final int? contextUsed;
  final int? contextSize;

  /// Cost of the whole conversation, from the Bridge. [totalCost] only adds up
  /// the results in the loaded history.
  final SessionCost? cost;

  /// Cost of the whole conversation in GitHub AI Credits (Copilot).
  final double? aiCredits;

  const UsageSummaryBar({
    super.key,
    required this.totalCost,
    required this.totalDuration,
    required this.inputTokens,
    required this.cachedInputTokens,
    required this.outputTokens,
    this.thoughtTokens = 0,
    required this.toolCalls,
    required this.fileEdits,
    this.contextUsed,
    this.contextSize,
    this.cost,
    this.aiCredits,
  });

  // Nothing is in the window before the first turn; `0%` says nothing.
  bool get _hasContext =>
      (contextUsed ?? 0) > 0 && contextSize != null && contextSize! > 0;

  SessionCost? get _cost =>
      cost ?? (totalCost > 0 ? SessionCost(usd: totalCost) : null);
  bool get _hasCost => _cost != null;
  bool get _hasCredits => (aiCredits ?? 0) > 0;
  bool get _hasDuration =>
      totalDuration != null && totalDuration! > Duration.zero;
  bool get _hasTokenUsage =>
      inputTokens > 0 ||
      cachedInputTokens > 0 ||
      outputTokens > 0 ||
      thoughtTokens > 0;
  bool get _hasToolUsage => toolCalls > 0 || fileEdits > 0;

  @override
  Widget build(BuildContext context) {
    if (!_hasCost &&
        !_hasCredits &&
        !_hasDuration &&
        !_hasTokenUsage &&
        !_hasContext) {
      return const SizedBox.shrink();
    }

    final cs = Theme.of(context).colorScheme;

    final items = <Widget>[];

    if (_hasContext) {
      items.add(
        _UsageStat(
          key: const ValueKey('usage_summary_context'),
          icon: Icons.donut_large_outlined,
          text: formatContextUsage(contextUsed!, contextSize!),
        ),
      );
    }
    if (_cost case final cost?) {
      items.add(
        _UsageStat(
          key: const ValueKey('usage_summary_cost'),
          icon: Icons.payments_outlined,
          text: formatCost(cost),
        ),
      );
    }
    if (_hasCredits) {
      items.add(
        _UsageStat(
          key: const ValueKey('usage_summary_credits'),
          icon: Icons.toll_outlined,
          text: formatAiCredits(aiCredits!),
        ),
      );
    }
    final compact = _hasContext;
    if (!compact && _hasDuration) {
      items.add(
        _UsageStat(
          icon: Icons.timer_outlined,
          text: _formatDuration(totalDuration!),
        ),
      );
    }
    if (!compact && _hasTokenUsage) {
      items.add(
        _UsageStat(
          icon: Icons.data_usage_outlined,
          text: _formatTokenSummary(
            inputTokens: inputTokens,
            cachedInputTokens: cachedInputTokens,
            outputTokens: outputTokens,
            thoughtTokens: thoughtTokens,
          ),
        ),
      );
    }
    if (!compact && _hasToolUsage) {
      items.add(
        _UsageStat(
          icon: Icons.build_circle_outlined,
          text: _formatToolSummary(toolCalls: toolCalls, fileEdits: fileEdits),
        ),
      );
    }

    // Build separator-interleaved list
    final children = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      if (i > 0) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '·',
              style: TextStyle(
                fontSize: 11,
                color: cs.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ),
          ),
        );
      }
      children.add(items[i]);
    }

    return SizedBox(
      key: const ValueKey('usage_summary_bar'),
      height: 22,
      width: double.infinity,
      child: Semantics(
        button: true,
        hint: AppLocalizations.of(context).usageDetailsTitle,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _showDetails(context),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: children),
          ),
        ),
      ),
    );
  }

  void _showDetails(BuildContext context) => showUsageDetailsSheet(
    context: context,
    details: UsageDetails(
      context: _hasContext
          ? _formatContextShare(contextUsed!, contextSize!)
          : null,
      cost: _cost,
      aiCredits: _hasCredits ? aiCredits : null,
      duration: _hasDuration ? _formatDuration(totalDuration!) : null,
      inputTokens: inputTokens + cachedInputTokens,
      cachedInputTokens: cachedInputTokens,
      outputTokens: outputTokens,
      thoughtTokens: thoughtTokens,
      toolCalls: toolCalls,
      fileEdits: fileEdits,
    ),
  );

  /// `≈$1.23` for a price converted from tokens, `$1.23` otherwise.
  static String formatCost(SessionCost cost) {
    final digits = cost.usd < 0.01 ? 4 : 2;
    return '${cost.estimated ? '≈' : ''}\$${cost.usd.toStringAsFixed(digits)}';
  }

  /// `ctx 12% (126k / 1.0M)`: share of the context window in use.
  static String formatContextUsage(int used, int size) =>
      'ctx ${_formatContextShare(used, size)}';

  static String _formatContextShare(int used, int size) {
    final percent = used <= 0 ? 0 : (used / size * 100).round().clamp(1, 100);
    return '$percent% (${formatCompactNumber(used)} / '
        '${formatCompactNumber(size)})';
  }

  /// `0.12 credits ($0.0012)`: GitHub's price is 0.01 USD for one credit.
  static String formatAiCredits(double credits) {
    final decimals = credits < 10
        ? 2
        : credits < 100
        ? 1
        : 0;
    final dollars = credits / 100;
    return '${credits.toStringAsFixed(decimals)} credits '
        '(\$${dollars.toStringAsFixed(dollars < 1 ? 4 : 2)})';
  }

  static String _formatDuration(Duration duration) {
    if (duration.inMinutes >= 1) {
      final minutes = duration.inMinutes;
      final seconds = duration.inSeconds % 60;
      return '${minutes}m ${seconds}s';
    }
    return '${duration.inSeconds}s';
  }

  static String _formatTokenSummary({
    required int inputTokens,
    required int cachedInputTokens,
    required int outputTokens,
    int thoughtTokens = 0,
  }) {
    final effectiveInput = inputTokens + cachedInputTokens;
    final inText = formatCompactNumber(effectiveInput);
    final outText = formatCompactNumber(outputTokens);
    final inPart = cachedInputTokens > 0
        ? 'in $inText(${formatCompactNumber(cachedInputTokens)})'
        : 'in $inText';
    final thoughtPart = thoughtTokens > 0
        ? ' / thought ${formatCompactNumber(thoughtTokens)}'
        : '';
    return '$inPart / out $outText$thoughtPart';
  }

  static String _formatToolSummary({
    required int toolCalls,
    required int fileEdits,
  }) {
    if (toolCalls <= 0) {
      return 'edits $fileEdits';
    }
    if (fileEdits <= 0) {
      return 'tools $toolCalls';
    }
    return 'tools $toolCalls / edits $fileEdits';
  }

  static String formatCompactNumber(int value) {
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)}k';
    }
    return value.toString();
  }
}

class _UsageStat extends StatelessWidget {
  final IconData icon;
  final String text;

  const _UsageStat({super.key, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: cs.onSurfaceVariant.withValues(alpha: 0.7)),
        const SizedBox(width: 3),
        Text(
          text,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w500,
            color: cs.onSurfaceVariant.withValues(alpha: 0.8),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
