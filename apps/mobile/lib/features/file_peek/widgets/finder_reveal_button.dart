import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/bridge_service.dart';
import '../../../widgets/app_toast.dart';
import '../local_file_actions.dart';
import '../state/finder_reveal_cubit.dart';
import '../state/finder_reveal_state.dart';
import '../state/local_bridge_locality_cubit.dart';
import '../state/local_bridge_locality_state.dart';

class FinderRevealButton extends StatelessWidget {
  final BridgeService bridge;
  final String projectPath;
  final String filePath;

  const FinderRevealButton({
    super.key,
    required this.bridge,
    required this.projectPath,
    required this.filePath,
  });

  @override
  Widget build(BuildContext context) {
    final locality = context.watch<LocalBridgeLocalityCubit?>()?.state.locality;
    if (locality == LocalBridgeLocality.remote) {
      return const SizedBox.shrink();
    }
    return BlocProvider(
      create: (_) => FinderRevealCubit(bridge),
      child: BlocConsumer<FinderRevealCubit, FinderRevealState>(
        listener: (context, state) {
          final errorCode = state.errorCode;
          if (errorCode == null || errorCode == 'cancelled') return;
          final l10n = AppLocalizations.of(context);
          AppToast.of(context).show(finderRevealErrorMessage(l10n, errorCode));
        },
        builder: (context, state) => IconButton(
          key: const ValueKey('file_peek_reveal_finder_button'),
          tooltip: AppLocalizations.of(context).finderReveal,
          onPressed: state.busy
              ? null
              : () => context.read<FinderRevealCubit>().reveal(
                  projectPath,
                  filePath,
                ),
          icon: state.busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.folder_open_outlined, size: 18),
        ),
      ),
    );
  }
}
