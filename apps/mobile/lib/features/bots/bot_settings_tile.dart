import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../settings/widgets/settings_tiles.dart';
import 'bot_icon.dart';
import 'bot_models.dart';
import 'state/bot_cubit.dart';

String _label(AppLocalizations l, BotDisplay display) => switch (display) {
  BotDisplay.hidden => l.botHidden,
  BotDisplay.stories => l.botStories,
  BotDisplay.tabs => l.botTabs,
};

class BotSettingsTile extends StatelessWidget {
  const BotSettingsTile({super.key});

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<BotCubit?>();
    if (cubit == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final state = cubit.state;
    return Column(
      children: [
        ListTile(
          key: const ValueKey('bot_display'),
          leading: const SettingsLeadingIcon.widget(BotIcon(BotGlyph.bot)),
          trailing: Icon(
            Icons.chevron_right,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          title: Text(l.botDisplay),
          subtitle: Text(_label(l, state.display)),
          onTap: () => showModalBottomSheet<void>(
            context: context,
            useSafeArea: true,
            showDragHandle: true,
            builder: (context) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                children: [
                  ListTile(
                    title: Text(
                      l.botDisplay,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  for (final display in BotDisplay.values)
                    ListTile(
                      key: ValueKey('bot_display_${display.name}'),
                      leading: Icon(switch (display) {
                        BotDisplay.hidden => Icons.visibility_off_outlined,
                        BotDisplay.stories => Icons.view_carousel_outlined,
                        BotDisplay.tabs => Icons.space_dashboard_outlined,
                      }),
                      title: Text(_label(l, display)),
                      subtitle: display == BotDisplay.stories
                          ? null
                          : Text(
                              display == BotDisplay.hidden
                                  ? l.botHiddenHint
                                  : l.botPaneHint,
                            ),
                      selected: display == state.display,
                      trailing: display == state.display
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () {
                        cubit.setDisplay(display);
                        Navigator.pop(context);
                      },
                    ),
                  if (!state.supported && !state.checkingSupport)
                    ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text(l.botNotEnabled),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (state.display == BotDisplay.tabs)
          SettingsSwitchTile(
            key: const ValueKey('bot_tabs_first'),
            icon: Icons.swap_horiz_rounded,
            title: l.botFirst,
            subtitle: l.botPaneHint,
            value: state.botsFirst,
            onChanged: cubit.setFirst,
          ),
      ],
    );
  }
}
