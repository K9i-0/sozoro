import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../models/new_session_tab.dart';
import '../../theme/app_theme.dart';
import '../../theme/provider_style.dart';
import '../provider_selector.dart';

class NewSessionDragHandle extends StatelessWidget {
  final AppColors appColors;

  const NewSessionDragHandle({super.key, required this.appColors});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Container(
          width: 32,
          height: 4,
          decoration: BoxDecoration(
            color: appColors.subtleText.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

class NewSessionSheetTitle extends StatelessWidget {
  final Provider provider;
  final bool lockProvider;
  final List<NewSessionTab> visibleTabs;
  final ValueChanged<Provider> onProviderChanged;

  const NewSessionSheetTitle({
    super.key,
    required this.provider,
    required this.lockProvider,
    required this.visibleTabs,
    required this.onProviderChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final showToggle = visibleTabs.length > 1 && !lockProvider;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l.newSession,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('new_session_dismiss_keyboard_button'),
                tooltip: l.dismissKeyboard,
                onPressed: () => FocusManager.instance.primaryFocus?.unfocus(),
                icon: const Icon(Icons.keyboard_hide),
              ),
            ],
          ),
          if (showToggle) ...[
            const SizedBox(height: 12),
            ProviderSelector(
              keyPrefix: 'new_session_tab',
              options: [for (final tab in visibleTabs) tab.toProvider()],
              selected: provider,
              onChanged: onProviderChanged,
            ),
          ],
        ],
      ),
    );
  }
}

class NewSessionSheetActions extends StatelessWidget {
  final Provider provider;
  final bool canStart;
  final VoidCallback onStart;

  const NewSessionSheetActions({
    super.key,
    required this.provider,
    required this.canStart,
    required this.onStart,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final providerStyle = providerStyleFor(context, provider);
    final ctaBackground = providerStyle.foreground;
    final ctaForeground = _ctaForegroundFor(ctaBackground);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Row(
        children: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            ),
            child: Text(l.cancel),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SizedBox(
              height: 54,
              child: FilledButton(
                key: const ValueKey('dialog_start_button'),
                style: FilledButton.styleFrom(
                  backgroundColor: canStart ? ctaBackground : null,
                  foregroundColor: canStart ? ctaForeground : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  elevation: 0,
                ),
                onPressed: canStart ? onStart : null,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'Start with ${provider.label}',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Picks crisp white or black ink guaranteed to clear WCAG AA (>= 4.5:1)
/// against solid provider accent fills in both light and dark modes.
Color _ctaForegroundFor(Color background) {
  final luminance = background.computeLuminance();
  final whiteContrast = 1.05 / (luminance + 0.05);
  if (whiteContrast >= 4.5) return Colors.white;
  final blackContrast = (luminance + 0.05) / 0.05;
  return whiteContrast >= blackContrast ? Colors.white : Colors.black;
}
