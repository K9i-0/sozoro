import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../settings/widgets/settings_tiles.dart';
import 'bot_ui.dart';
import 'bot_worker_defaults_editor.dart';
import 'state/bot_cubit.dart';

/// Opens the worker settings that bots and sessions of a Bridge share. A
/// current Bridge offers them even when bots are off or hidden here.
class BotWorkerDefaultsTile extends StatefulWidget {
  const BotWorkerDefaultsTile({super.key, required this.tileKey});

  final Key tileKey;

  @override
  State<BotWorkerDefaultsTile> createState() => _BotWorkerDefaultsTileState();
}

class _BotWorkerDefaultsTileState extends State<BotWorkerDefaultsTile> {
  bool _loading = false;

  Future<void> _open(BotCubit cubit) async {
    if (_loading) return;
    final id = cubit.bridgeId;
    if (id == null) return;
    setState(() => _loading = true);
    try {
      final defaults = await cubit.loadWorkerDefaults();
      if (!mounted) return;
      if (cubit.bridgeId != id) return;
      await showBotEditor<void>(
        context,
        BotWorkerDefaultsEditor(bridgeId: id, initial: defaults),
      );
    } catch (error) {
      if (mounted) botFeedback(context, error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cubit = context.watch<BotCubit?>();
    final state = cubit?.state;
    final available = state?.canEditWorkerDefaults ?? false;
    final String subtitle;
    if (available) {
      subtitle = l.botWorkerDefaultsSummary;
    } else if (state == null || (!state.ready && !cubit!.bridge.isConnected)) {
      subtitle = l.settingsNotConnected;
    } else if (state.checkingSupport ||
        state.restoring ||
        (state.ready && !state.loaded)) {
      subtitle = l.loading;
    } else {
      subtitle = l.botUpdate;
    }
    return SettingsNavTile(
      key: widget.tileKey,
      icon: Icons.tune_rounded,
      title: Text(l.botWorkerDefaults),
      subtitle: subtitle,
      onTap: available && !_loading && cubit?.bridgeId != null
          ? () => _open(cubit!)
          : null,
    );
  }
}
