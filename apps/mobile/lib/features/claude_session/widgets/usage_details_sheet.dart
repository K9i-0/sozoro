import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../widgets/workspace_pane_chrome.dart';
import 'usage_summary_bar.dart';

/// What [UsageDetailsSheet] lists. Zero and null values are left out.
class UsageDetails {
  final String? context;
  final SessionCost? cost;
  final double? aiCredits;
  final String? duration;

  /// Including [cachedInputTokens].
  final int inputTokens;
  final int cachedInputTokens;

  /// Including [thoughtTokens].
  final int outputTokens;
  final int thoughtTokens;
  final int toolCalls;
  final int fileEdits;

  const UsageDetails({
    this.context,
    this.cost,
    this.aiCredits,
    this.duration,
    this.inputTokens = 0,
    this.cachedInputTokens = 0,
    this.outputTokens = 0,
    this.thoughtTokens = 0,
    this.toolCalls = 0,
    this.fileEdits = 0,
  });
}

Future<void> showUsageDetailsSheet({
  required BuildContext context,
  required UsageDetails details,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  constraints: macOSModalBottomSheetConstraints(context),
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => UsageDetailsSheet(details: details),
);

/// Everything known about the usage of a conversation, with what the numbers
/// mean: the cost is an estimate and the rest covers the loaded history only.
class UsageDetailsSheet extends StatelessWidget {
  final UsageDetails details;

  const UsageDetailsSheet({super.key, required this.details});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final d = details;
    String count(int value) => UsageSummaryBar.formatCompactNumber(value);
    final loaded = <Widget>[
      if (d.duration case final duration?)
        _DetailRow(label: l.usageDetailsDuration, value: duration),
      if (d.inputTokens > 0)
        _DetailRow(
          label: l.usageDetailsInput,
          value: count(d.inputTokens),
          note: d.cachedInputTokens > 0
              ? l.usageDetailsCached(count(d.cachedInputTokens))
              : null,
        ),
      if (d.outputTokens > 0)
        _DetailRow(
          label: l.usageDetailsOutput,
          value: count(d.outputTokens),
          note: d.thoughtTokens > 0
              ? l.usageDetailsThought(count(d.thoughtTokens))
              : null,
        ),
      if (d.toolCalls > 0)
        _DetailRow(label: l.usageDetailsToolCalls, value: '${d.toolCalls}'),
      if (d.fileEdits > 0)
        _DetailRow(label: l.usageDetailsFileEdits, value: '${d.fileEdits}'),
    ];
    return SafeArea(
      child: SingleChildScrollView(
        key: const ValueKey('usage_details_sheet'),
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l.usageDetailsTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (d.context case final context?)
              _DetailRow(label: l.usageDetailsContext, value: context),
            if (d.cost case final cost?)
              _DetailRow(
                label: l.usageDetailsEstimatedCost,
                value: UsageSummaryBar.formatCost(cost),
                note: [
                  cost.estimated
                      ? l.usageDetailsEstimatedNote
                      : l.usageDetailsReportedNote,
                  if (cost.partial) l.usageDetailsPartialNote,
                ].join('\n'),
              ),
            if (d.aiCredits case final credits?)
              _DetailRow(
                label: l.usageDetailsCost,
                value: UsageSummaryBar.formatAiCredits(credits),
                note: l.usageDetailsCreditsNote,
              ),
            if (loaded.isNotEmpty) ...[
              const Divider(height: 24),
              ...loaded,
              const SizedBox(height: 4),
              _Note(l.usageDetailsLoadedNote),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  final String? note;

  const _DetailRow({required this.label, required this.value, this.note});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(label)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          if (note case final note?) _Note(note),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;

  const _Note(this.text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
