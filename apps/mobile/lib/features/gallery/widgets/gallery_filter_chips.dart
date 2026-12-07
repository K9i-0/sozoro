import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';

class GalleryFilterChips extends StatelessWidget {
  final Map<String, int> projectCounts;
  final int totalCount;
  final String? selectedProject;
  final ValueChanged<String?> onSelected;

  const GalleryFilterChips({
    super.key,
    required this.projectCounts,
    required this.totalCount,
    required this.selectedProject,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final appColors = Theme.of(context).extension<AppColors>()!;
    final surface = cs.surface;
    return SizedBox(
      height: 36,
      child: Stack(
        children: [
          ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(right: 28),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(
                    AppLocalizations.of(context).allWithCount(totalCount),
                  ),
                  selected: selectedProject == null,
                  onSelected: (_) => onSelected(null),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: selectedProject == null
                        ? cs.onPrimary
                        : appColors.subtleText,
                  ),
                  selectedColor: cs.primary,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              for (final entry in projectCounts.entries)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(entry.key),
                    selected: selectedProject == entry.key,
                    onSelected: (_) => onSelected(entry.key),
                    labelStyle: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: selectedProject == entry.key
                          ? cs.onPrimary
                          : appColors.subtleText,
                    ),
                    selectedColor: cs.primary,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
            ],
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: 28,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [surface.withValues(alpha: 0.0), surface],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
