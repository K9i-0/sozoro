import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import 'bot_advanced_settings.dart';
import 'bot_client.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

class BotWorkerDefaultsEditor extends StatefulWidget {
  const BotWorkerDefaultsEditor({
    super.key,
    required this.bridgeId,
    required this.initial,
  });

  final String bridgeId;
  final BotWorkerDefaults initial;

  @override
  State<BotWorkerDefaultsEditor> createState() =>
      _BotWorkerDefaultsEditorState();
}

class _BotWorkerDefaultsEditorState extends State<BotWorkerDefaultsEditor> {
  late BotWorkerSettings _draft = widget.initial.settings;
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_saving) return;
    final cubit = context.read<BotCubit>();
    final initial = widget.initial.settings;
    final elevated = [
      for (final (provider, before, after) in [
        (Provider.codex, initial.codex, _draft.codex),
        (Provider.antigravity, initial.antigravity, _draft.antigravity),
      ])
        if (before.permissionMode != after.permissionMode &&
            isBotFullAccessPermission(provider, after.permissionMode))
          provider.label,
    ];
    if (elevated.isNotEmpty) {
      final l = AppLocalizations.of(context);
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(l.botWorkerFullAccessTitle),
          content: Text(
            '${elevated.join(' / ')}\n\n${l.botWorkerFullAccessConfirm}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(l.cancel),
            ),
            TextButton(
              key: const ValueKey('bot_defaults_confirm_full_access'),
              onPressed: () => Navigator.pop(dialog, true),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialog).colorScheme.error,
              ),
              child: Text(l.save),
            ),
          ],
        ),
      );
      if (!mounted || confirm != true) return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await cubit.saveWorkerDefaults(
        widget.bridgeId,
        widget.initial.version,
        _draft,
        confirmFullAccess: elevated.isNotEmpty,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = botErrorCode(e);
        _saving = false;
      });
    }
  }

  void _change(Provider provider, BotWorkerProviderSettings selection) {
    setState(() {
      _draft = provider == Provider.codex
          ? _draft.copyWith(codex: selection)
          : _draft.copyWith(antigravity: selection);
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cubit = context.watch<BotCubit>();
    final state = cubit.state;
    final live = state.workerDefaults;
    final String? blocked;
    if (!state.ready || !state.loaded || widget.bridgeId != cubit.bridgeId) {
      blocked = 'disconnected';
    } else if (live == null) {
      blocked = 'unsupported';
    } else if (live.version != widget.initial.version && !_saving) {
      blocked = 'version_conflict';
    } else {
      blocked = state.error;
    }
    final enabled = blocked == null && !_saving;
    final disabledAutoReview = context
        .read<BridgeService>()
        .codexAutoReviewDisabled;
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text(l.botWorkerDefaults),
        actions: [
          TextButton(
            key: const ValueKey('bot_worker_defaults_save'),
            onPressed: enabled && _draft != widget.initial.settings
                ? _save
                : null,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l.save),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            if (blocked ?? _error case final error?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: BotErrorBanner(
                  error,
                  retry: state.error == null ? null : cubit.refresh,
                ),
              ),
            Text(l.botWorkerDefaultsHint),
            for (final (provider, selection) in [
              (Provider.codex, _draft.codex),
              (Provider.antigravity, _draft.antigravity),
            ]) ...[
              const SizedBox(height: 20),
              BotWorkerProviderSection(
                key: ValueKey(provider),
                keyPrefix: 'bot_defaults_${provider.value}',
                provider: provider,
                settings: selection,
                canSetEffort: state.canSetEffort,
                editingDefaults: true,
                enabled: enabled,
                codexAutoReviewDisabled: disabledAutoReview,
                onChanged: (next) => _change(provider, next),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
