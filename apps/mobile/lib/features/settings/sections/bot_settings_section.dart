import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../bots/bot_list.dart';
import '../../bots/bot_models.dart';
import '../../bots/bot_settings_tile.dart';
import '../../bots/bot_ui.dart';
import '../../bots/bot_worker_defaults_editor.dart';
import '../../bots/state/bot_cubit.dart';
import '../models/settings_catalog.dart';
import '../widgets/settings_tiles.dart';

class BotSettingsSection extends StatelessWidget {
  const BotSettingsSection({super.key, this.onOpenLocalBridge});

  final VoidCallback? onOpenLocalBridge;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: l.botThisDevice,
          children: const [
            SettingsItem(
              id: SettingsEntryIds.botDisplay,
              child: BotSettingsTile(),
            ),
          ],
        ),
        _SharedBotSettings(onOpenLocalBridge: onOpenLocalBridge),
      ],
    );
  }
}

class _SharedBotSettings extends StatelessWidget {
  const _SharedBotSettings({this.onOpenLocalBridge});

  final VoidCallback? onOpenLocalBridge;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cubit = context.watch<BotCubit?>();
    final state = cubit?.state;
    final id = cubit?.bridgeId;
    final defaults = state?.workerDefaults;
    final disabled =
        state != null && !state.checkingSupport && !state.supported;
    final String? notice;
    if (state == null || (!state.ready && !cubit!.bridge.isConnected)) {
      notice = l.settingsNotConnected;
    } else if (disabled) {
      notice = l.botNotEnabled;
    } else if (state.display == BotDisplay.hidden) {
      notice = l.botShowForSettings;
    } else if (state.error != null) {
      notice = botError(l, state.error!);
    } else if (!state.ready || !state.loaded || id == null) {
      notice = l.loading;
    } else {
      notice = null;
    }
    final supportsOrder = cubit?.canReorder ?? false;
    final canOrder = supportsOrder && (state?.bots.length ?? 0) >= 2;
    return SettingsGroup(
      title: l.botAllBots,
      footer: notice ?? l.botOtherDevices,
      children: [
        SettingsItem(
          id: SettingsEntryIds.botReorder,
          child: SettingsNavTile(
            key: const ValueKey('bot_reorder'),
            icon: Icons.reorder_rounded,
            title: Text(l.botReorder),
            subtitle: notice != null || canOrder
                ? null
                : supportsOrder
                ? l.botReorderMin
                : l.botUpdate,
            onTap: notice == null && canOrder && id != null
                ? () => showBotOrderEditor(context, id)
                : null,
          ),
        ),
        SettingsItem(
          id: SettingsEntryIds.botWorkerDefaults,
          child: SettingsNavTile(
            key: const ValueKey('bot_worker_defaults'),
            icon: Icons.tune_rounded,
            title: Text(l.botWorkerDefaults),
            subtitle: notice != null
                ? null
                : defaults == null
                ? l.botUpdate
                : l.botWorkerDefaultsSummary,
            onTap: notice == null && id != null && defaults != null
                ? () => showBotEditor<void>(
                    context,
                    BotWorkerDefaultsEditor(bridgeId: id, initial: defaults),
                  )
                : null,
          ),
        ),
        if (disabled && onOpenLocalBridge != null)
          SettingsNavTile(
            key: const ValueKey('bot_local_bridge'),
            icon: Icons.dns_outlined,
            title: Text(l.localBridgeTitle),
            subtitle: l.botBridge,
            onTap: onOpenLocalBridge,
          ),
        if (state?.error != null && state!.canRefresh)
          TextButton(
            key: const ValueKey('bot_settings_retry'),
            onPressed: cubit!.refresh,
            child: Text(l.retry),
          ),
      ],
    );
  }
}
