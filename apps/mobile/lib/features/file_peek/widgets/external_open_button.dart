import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/bridge_service.dart';
import '../../../widgets/app_toast.dart';
import '../local_file_actions.dart';
import '../state/external_open_cubit.dart';
import '../state/external_open_state.dart';
import '../state/local_bridge_locality_cubit.dart';
import '../state/local_bridge_locality_state.dart';

class ExternalOpenButton extends StatelessWidget {
  final BridgeService bridge;
  final String projectPath;
  final String filePath;
  final bool forceVisible;

  const ExternalOpenButton({
    super.key,
    required this.bridge,
    required this.projectPath,
    required this.filePath,
    this.forceVisible = false,
  });

  @override
  Widget build(BuildContext context) {
    final locality = context.watch<LocalBridgeLocalityCubit?>()?.state.locality;
    if (!forceVisible && locality != LocalBridgeLocality.localMac) {
      return const SizedBox.shrink();
    }
    return BlocProvider(
      create: (_) => ExternalOpenCubit(bridge),
      child: BlocConsumer<ExternalOpenCubit, ExternalOpenState>(
        listener: (context, state) {
          final errorCode = state.errorCode;
          if (errorCode == null || errorCode == 'cancelled') return;
          final l10n = AppLocalizations.of(context);
          AppToast.of(context).show(localFileOpenErrorMessage(l10n, errorCode));
        },
        builder: (context, state) => IconButton(
          key: const ValueKey('file_peek_open_external_button'),
          tooltip: AppLocalizations.of(context).openInExternalApp,
          onPressed: state.busy
              ? null
              : () => context.read<ExternalOpenCubit>().open(
                  projectPath,
                  filePath,
                ),
          icon: state.busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.open_in_new_rounded, size: 18),
        ),
      ),
    );
  }
}
