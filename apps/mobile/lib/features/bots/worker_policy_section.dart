import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import 'bot_client.dart';
import 'bot_ui.dart';
import 'worker_policy_client.dart';
import 'worker_policy_models.dart';

/// Sub-flow UI for inspecting and manually editing worker policy rules that are
/// primarily created and updated through natural-language conversation.
class WorkerPolicyEditorSheet extends StatefulWidget {
  const WorkerPolicyEditorSheet({
    super.key,
    required this.scope,
    this.scopeKey,
    required this.title,
    this.client,
  });

  final String scope;
  final String? scopeKey;
  final String title;
  final WorkerPolicyClient? client;

  @override
  State<WorkerPolicyEditorSheet> createState() =>
      _WorkerPolicyEditorSheetState();
}

class _WorkerPolicyEditorSheetState extends State<WorkerPolicyEditorSheet> {
  WorkerPolicySnapshot? _snapshot;
  WorkerPolicyScope _draft = const WorkerPolicyScope();
  bool _loading = true;
  bool _saving = false;
  String? _error;

  WorkerPolicyClient? _resolveClient() {
    if (widget.client != null) return widget.client;
    final bridge = context.read<BridgeService?>();
    return bridge != null ? WorkerPolicyClient(bridge) : null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final client = _resolveClient();
    if (client == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'disconnected';
        });
      }
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final snap = await client.fetch();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _draft = snap.scopeFor(widget.scope, widget.scopeKey);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = botErrorCode(e);
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    final snap = _snapshot;
    final client = _resolveClient();
    if (snap == null || client == null || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await client.save(
        version: snap.version,
        scope: widget.scope,
        scopeKey: widget.scopeKey,
        value: _draft,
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

  Future<void> _editRule({int? index}) async {
    final initial = index != null ? _draft.rules[index].text : '';
    final result = await showDialog<String>(
      context: context,
      builder: (_) =>
          _WorkerPolicyRuleDialog(isNew: index == null, initialText: initial),
    );
    if (!mounted || result == null || result.isEmpty) return;
    setState(() {
      final next = [..._draft.rules];
      if (index == null) {
        next.add(WorkerPolicyRule(text: result));
      } else {
        next[index] = WorkerPolicyRule(
          id: next[index].id,
          text: result,
          updatedAt: next[index].updatedAt,
        );
      }
      _draft = _draft.copyWith(rules: next);
      _error = null;
    });
  }

  void _toggleProvider(Provider provider) {
    setState(() {
      final next = [..._draft.disabledProviders];
      if (next.contains(provider)) {
        next.remove(provider);
      } else {
        next.add(provider);
      }
      _draft = _draft.copyWith(disabledProviders: next);
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final initial = _snapshot?.scopeFor(widget.scope, widget.scopeKey);
    final dirty = initial != null && !_draft.sameAs(initial);
    final enabled = !_loading && !_saving && _snapshot != null;
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text(widget.title),
        actions: [
          TextButton(
            key: const ValueKey('worker_policy_save'),
            onPressed: enabled && dirty ? _save : null,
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
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                children: [
                  if (_error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: BotErrorBanner(error, retry: _load),
                    ),
                  Text(
                    l.workerPolicyHint,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 20),
                  _WorkerPolicyProvidersSection(
                    disabled: _draft.disabledProviders,
                    enabled: enabled,
                    onToggle: _toggleProvider,
                  ),
                  const SizedBox(height: 20),
                  _WorkerPolicyAutonomySection(
                    autonomy: _draft.autonomy,
                    enabled: enabled,
                    onChanged: (next) => setState(() {
                      _draft = _draft.copyWith(autonomy: next);
                      _error = null;
                    }),
                  ),
                  const SizedBox(height: 20),
                  _WorkerPolicyRulesSection(
                    rules: _draft.rules,
                    enabled: enabled,
                    onAdd: () => _editRule(),
                    onEdit: (index) => _editRule(index: index),
                    onDelete: (index) => setState(() {
                      final next = [..._draft.rules]..removeAt(index);
                      _draft = _draft.copyWith(rules: next);
                      _error = null;
                    }),
                  ),
                ],
              ),
      ),
    );
  }
}

class _WorkerPolicyProvidersSection extends StatelessWidget {
  const _WorkerPolicyProvidersSection({
    required this.disabled,
    required this.enabled,
    required this.onToggle,
  });

  final List<Provider> disabled;
  final bool enabled;
  final ValueChanged<Provider> onToggle;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final canUseCopilot =
        context.read<BridgeService?>()?.providerSupports(
          Provider.copilot,
          ProviderFeature.sozoroTools,
        ) ??
        false;
    final providers = [
      Provider.claude,
      Provider.codex,
      Provider.antigravity,
      // A block stays visible, so that it can be removed.
      ...offeredBotProviders(context, [
        if (canUseCopilot || disabled.contains(Provider.copilot))
          Provider.copilot,
      ], inUse: disabled.contains),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.workerPolicyBlockedTools,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text(
          l.workerPolicyBlockedToolsHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final provider in providers)
              FilterChip(
                key: ValueKey('worker_policy_disable_${provider.value}'),
                label: Text(provider.label),
                selected: disabled.contains(provider),
                onSelected: enabled ? (_) => onToggle(provider) : null,
              ),
          ],
        ),
      ],
    );
  }
}

class _WorkerPolicyAutonomySection extends StatelessWidget {
  const _WorkerPolicyAutonomySection({
    required this.autonomy,
    required this.enabled,
    required this.onChanged,
  });

  final WorkerAutonomy autonomy;
  final bool enabled;
  final ValueChanged<WorkerAutonomy> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.workerPolicyAutonomy,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        SegmentedButton<WorkerAutonomy>(
          key: const ValueKey('worker_policy_autonomy'),
          segments: [
            ButtonSegment(
              value: WorkerAutonomy.defaultMode,
              label: Text(l.botDefault),
            ),
            ButtonSegment(
              value: WorkerAutonomy.proactive,
              label: Text(l.workerPolicyAutonomyProactive),
            ),
            ButtonSegment(
              value: WorkerAutonomy.onRequest,
              label: Text(l.workerPolicyAutonomyOnRequest),
            ),
          ],
          selected: {autonomy},
          onSelectionChanged: enabled
              ? (values) => onChanged(values.first)
              : null,
        ),
      ],
    );
  }
}

class _WorkerPolicyRulesSection extends StatelessWidget {
  const _WorkerPolicyRulesSection({
    required this.rules,
    required this.enabled,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
  });

  final List<WorkerPolicyRule> rules;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<int> onEdit;
  final ValueChanged<int> onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l.workerPolicyRules,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            TextButton.icon(
              key: const ValueKey('worker_policy_add_rule'),
              onPressed: enabled ? onAdd : null,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(l.add),
            ),
          ],
        ),
        if (rules.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l.workerPolicyNoRules,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          for (var i = 0; i < rules.length; i++)
            ListTile(
              key: ValueKey('worker_policy_rule_$i'),
              contentPadding: EdgeInsets.zero,
              title: Text(rules[i].text),
              onTap: enabled ? () => onEdit(i) : null,
              trailing: IconButton(
                key: ValueKey('worker_policy_rule_delete_$i'),
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                onPressed: enabled ? () => onDelete(i) : null,
              ),
            ),
      ],
    );
  }
}

class _WorkerPolicyRuleDialog extends StatefulWidget {
  const _WorkerPolicyRuleDialog({
    required this.isNew,
    required this.initialText,
  });

  final bool isNew;
  final String initialText;

  @override
  State<_WorkerPolicyRuleDialog> createState() =>
      _WorkerPolicyRuleDialogState();
}

class _WorkerPolicyRuleDialogState extends State<_WorkerPolicyRuleDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(
        widget.isNew ? l.workerPolicyAddRule : l.workerPolicyEditRule,
      ),
      content: TextField(
        key: const ValueKey('worker_policy_rule_input'),
        controller: _controller,
        autofocus: true,
        maxLines: 3,
        maxLength: 500,
        decoration: InputDecoration(hintText: l.workerPolicyRuleExample),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        TextButton(
          key: const ValueKey('worker_policy_rule_save'),
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}
