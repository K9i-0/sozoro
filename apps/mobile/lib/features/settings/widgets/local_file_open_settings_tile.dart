import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/local_file_open_mode.dart';
import '../state/settings_cubit.dart';
import '../state/settings_state.dart';
import 'settings_tiles.dart';

String localFileOpenModeLabel(AppLocalizations l, LocalFileOpenMode mode) =>
    switch (mode) {
      LocalFileOpenMode.externalApp => l.localFileOpenModeExternal,
      LocalFileOpenMode.inAppPreview => l.localFileOpenModePreview,
      LocalFileOpenMode.ask => l.localFileOpenModeAsk,
    };

class LocalFileOpenSettingsTile extends StatelessWidget {
  const LocalFileOpenSettingsTile({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return BlocBuilder<SettingsCubit, SettingsState>(
      buildWhen: (prev, curr) =>
          prev.localFileOpenMode != curr.localFileOpenMode,
      builder: (context, state) {
        return ListTile(
          key: const ValueKey('local_file_open_settings_button'),
          leading: const SettingsLeadingIcon(Icons.open_in_new_rounded),
          trailing: const Icon(Icons.chevron_right, size: 20),
          title: Text(l.localFileOpenTitle),
          subtitle: Text(localFileOpenModeLabel(l, state.localFileOpenMode)),
          onTap: () async {
            final cubit = context.read<SettingsCubit>();
            final result = await showDialog<LocalFileOpenMode>(
              context: context,
              builder: (_) =>
                  LocalFileOpenSettingsDialog(mode: state.localFileOpenMode),
            );
            if (result != null && !cubit.isClosed) {
              await cubit.setLocalFileOpenMode(result);
            }
          },
        );
      },
    );
  }
}

class LocalFileOpenSettingsDialog extends StatefulWidget {
  const LocalFileOpenSettingsDialog({super.key, required this.mode});

  final LocalFileOpenMode mode;

  @override
  State<LocalFileOpenSettingsDialog> createState() =>
      _LocalFileOpenSettingsDialogState();
}

class _LocalFileOpenSettingsDialogState
    extends State<LocalFileOpenSettingsDialog> {
  late LocalFileOpenMode _mode = widget.mode;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(l.localFileOpenTitle),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.localFileOpenDescription),
              const SizedBox(height: 12),
              Text(
                l.localFileOpenExternalHtmlWarning,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<LocalFileOpenMode>(
                key: const ValueKey('local_file_open_mode_field'),
                initialValue: _mode,
                isExpanded: true,
                items: [
                  for (final mode in LocalFileOpenMode.values)
                    DropdownMenuItem(
                      value: mode,
                      child: Text(localFileOpenModeLabel(l, mode)),
                    ),
                ],
                onChanged: (value) => setState(() => _mode = value ?? _mode),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(
          key: const ValueKey('local_file_open_save_button'),
          onPressed: () => Navigator.pop(context, _mode),
          child: Text(l.save),
        ),
      ],
    );
  }
}
