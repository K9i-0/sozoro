import 'package:material_ui/material_ui.dart';

import '../models/messages.dart';
import '../theme/provider_style.dart';

/// Provider choices shared by session creation, bot setup and worker requests.
class ProviderSelector extends StatelessWidget {
  const ProviderSelector({
    super.key,
    required this.keyPrefix,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.allowStacking = false,
  });

  final String keyPrefix;
  final List<Provider> options;
  final Provider selected;
  final ValueChanged<Provider> onChanged;

  /// Only a scrolling form can grow vertically. Keep the fixed header of the
  /// new session sheet on one row, even when the keyboard is open.
  final bool allowStacking;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .55)),
      ),
      color: colors.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(13);
            final stacked =
                allowStacking &&
                constraints.maxWidth / options.length < 28 + 5 * scale;
            return Flex(
              direction: stacked ? Axis.vertical : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in options)
                  Flexible(
                    // Four equal shares are too narrow for the longest name
                    // on a phone. The icon and gap take about four letters.
                    flex: stacked
                        ? 0
                        : options.length > 3
                        ? option.label.length + 4
                        : 1,
                    fit: stacked ? FlexFit.loose : FlexFit.tight,
                    child: _ProviderChoice(
                      key: ValueKey('${keyPrefix}_${option.value}'),
                      provider: option,
                      selected: option == selected,
                      onTap: () => onChanged(option),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ProviderChoice extends StatelessWidget {
  const _ProviderChoice({
    super.key,
    required this.provider,
    required this.selected,
    required this.onTap,
  });

  final Provider provider;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = providerStyleFor(context, provider);
    final cs = Theme.of(context).colorScheme;
    final color = selected ? style.foreground : cs.onSurfaceVariant;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? style.background : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? style.border : Colors.transparent,
              width: .75,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ProviderIcon(provider, size: 16, color: color),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  provider.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
