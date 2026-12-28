import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// One choice of [FittingSegments].
typedef SegmentOption<T> = ({T value, String label, Key? labelKey});

/// A [SegmentedButton] that turns into wrapping chips when its labels do not
/// fit. It gives every segment the width of the longest label, so on a phone
/// it cuts off the names once there are more than three agents.
class FittingSegments<T> extends StatelessWidget {
  const FittingSegments({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelectionChanged,
    this.multiSelectionEnabled = false,
    this.showSelectedIcon = false,
  });

  final List<SegmentOption<T>> options;
  final Set<T> selected;
  final ValueChanged<Set<T>> onSelectionChanged;
  final bool multiSelectionEnabled;

  /// Whether a selected segment has a check mark. Chips show their color only.
  final bool showSelectedIcon;

  /// Horizontal padding [SegmentedButton] puts around a label.
  static const _segmentPadding = 24.0;

  /// The check mark and the gap after it.
  static const _selectedIconWidth = 26.0;

  bool _fits(BuildContext context, double maxWidth) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    var widest = 0.0;
    for (final option in options) {
      painter
        ..text = TextSpan(
          text: option.label,
          style: Theme.of(context).textTheme.labelLarge,
        )
        ..layout();
      widest = math.max(widest, painter.width);
    }
    painter.dispose();
    final extra = _segmentPadding + (showSelectedIcon ? _selectedIconWidth : 0);
    return (widest + extra) * options.length <= maxWidth;
  }

  void _toggle(T value, bool isSelected) {
    if (!multiSelectionEnabled) {
      if (isSelected) onSelectionChanged({value});
      return;
    }
    final next = {...selected};
    isSelected ? next.add(value) : next.remove(value);
    // Like SegmentedButton, keep at least one choice.
    if (next.isNotEmpty) onSelectionChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_fits(context, constraints.maxWidth)) {
          return SizedBox(
            width: double.infinity,
            child: SegmentedButton<T>(
              multiSelectionEnabled: multiSelectionEnabled,
              showSelectedIcon: showSelectedIcon,
              segments: [
                for (final option in options)
                  ButtonSegment(
                    value: option.value,
                    label: Text(
                      option.label,
                      key: option.labelKey,
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
              ],
              selected: selected,
              onSelectionChanged: onSelectionChanged,
            ),
          );
        }
        return Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final option in options)
              // Announced like a segment: one of a group, unless several count.
              MergeSemantics(
                child: Semantics(
                  inMutuallyExclusiveGroup: multiSelectionEnabled ? null : true,
                  child: FilterChip(
                    label: Text(option.label, key: option.labelKey),
                    // The colors of the selected segments.
                    showCheckmark: false,
                    selectedColor: colors.primary,
                    labelStyle: selected.contains(option.value)
                        ? TextStyle(color: colors.onPrimary)
                        : null,
                    selected: selected.contains(option.value),
                    onSelected: (value) => _toggle(option.value, value),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
