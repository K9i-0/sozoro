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
import 'worker_policy_section.dart';
import 'worker_review.dart';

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
  late bool? _autoClose = widget.initial.autoCloseWorkers;
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_saving) return;
    final cubit = context.read<BotCubit>();
    final initial = widget.initial.settings;
    final elevated = [
      for (final provider in cubit.state.workerProviders)
        if (initial[provider].permissionMode !=
                _draft[provider].permissionMode &&
            isBotFullAccessPermission(
              provider,
              _draft[provider].permissionMode,
            ))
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
        autoCloseWorkers: _autoClose,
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
      _draft = _draft.replace(provider, selection);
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
    final listed = state.ready && state.loaded;
    if (widget.bridgeId != cubit.bridgeId ||
        !listed && (!state.canEditWorkerDefaults || live == null)) {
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
            onPressed:
                enabled &&
                    (_draft != widget.initial.settings ||
                        _autoClose != widget.initial.autoCloseWorkers)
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
            if (_autoClose case final autoClose?) ...[
              const SizedBox(height: 8),
              SwitchListTile.adaptive(
                key: const ValueKey('bot_defaults_auto_close'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.botAutoCloseWorkers),
                subtitle: Text(l.botWorkerDefaultsAutoCloseHint),
                value: autoClose,
                onChanged: enabled
                    ? (value) => setState(() {
                        _autoClose = value;
                        _error = null;
                      })
                    : null,
              ),
            ],
            for (final provider in offeredBotProviders(
              context,
              state.workerProviders,
              inUse: (provider) => !_draft[provider].isDefault,
            )) ...[
              const SizedBox(height: 20),
              BotWorkerProviderSection(
                key: ValueKey(provider),
                keyPrefix: 'bot_defaults_${provider.value}',
                provider: provider,
                settings: _draft[provider],
                canSetEffort: state.canSetEffort || state.canUseClaudeWorkers,
                editingDefaults: true,
                enabled: enabled,
                codexAutoReviewDisabled: disabledAutoReview,
                onChanged: (next) => _change(provider, next),
              ),
            ],
            if (context.read<BridgeService?>()?.supportsWorkerPolicy ==
                true) ...[
              const SizedBox(height: 24),
              const Divider(),
              if (context.read<BridgeService?>() case final BridgeService bridge
                  when bridge.supportsWorkerReview)
                WorkerGrants(bridge: bridge),
              ListTile(
                key: const ValueKey('bot_defaults_worker_policy'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.rule_rounded),
                title: Text(l.workerPolicyGlobal),
                subtitle: Text(l.workerPolicySummary),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: enabled
                    ? () => showBotEditor<void>(
                        context,
                        WorkerPolicyEditorSheet(
                          scope: 'global',
                          title: l.workerPolicyGlobal,
                        ),
                      )
                    : null,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
