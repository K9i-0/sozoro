import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../theme/code_text_style.dart';

class AddAntigravityRuleResult {
  final AntigravityPermissionListType list;
  final String rule;

  const AddAntigravityRuleResult({required this.list, required this.rule});
}

Future<AddAntigravityRuleResult?> showAddAntigravityRuleDialog(
  BuildContext context, {
  String initialRule = '',
  AntigravityPermissionListType initialList =
      AntigravityPermissionListType.allow,
  List<String> candidateRules = const [],
}) {
  return showDialog<AddAntigravityRuleResult>(
    context: context,
    builder: (_) => _AddAntigravityRuleDialog(
      initialRule: initialRule,
      initialList: initialList,
      candidateRules: candidateRules,
    ),
  );
}

class _AddAntigravityRuleDialog extends StatefulWidget {
  final String initialRule;
  final AntigravityPermissionListType initialList;
  final List<String> candidateRules;

  const _AddAntigravityRuleDialog({
    required this.initialRule,
    required this.initialList,
    required this.candidateRules,
  });

  @override
  State<_AddAntigravityRuleDialog> createState() =>
      _AddAntigravityRuleDialogState();
}

class _AddAntigravityRuleDialogState extends State<_AddAntigravityRuleDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialRule,
  );
  late AntigravityPermissionListType _selectedList = widget.initialList;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.of(context)
        .pop(AddAntigravityRuleResult(list: _selectedList, rule: trimmed));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final codeSettings = codeTextSettingsOf(context);
    final hasRule = _controller.text.trim().isNotEmpty;

    return AlertDialog(
      title: Text(l.antigravityPermissionsAddRuleTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l.antigravityPermissionsTargetList,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              SegmentedButton<AntigravityPermissionListType>(
                key: const ValueKey('antigravity_rule_list_selector'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: AntigravityPermissionListType.allow,
                    label: Text(l.antigravityPermissionsListAllow),
                  ),
                  ButtonSegment(
                    value: AntigravityPermissionListType.ask,
                    label: Text(l.antigravityPermissionsListAsk),
                  ),
                  ButtonSegment(
                    value: AntigravityPermissionListType.deny,
                    label: Text(l.antigravityPermissionsListDeny),
                  ),
                ],
                selected: {_selectedList},
                onSelectionChanged: (selection) {
                  setState(() => _selectedList = selection.first);
                },
              ),
              if (widget.candidateRules.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  l.antigravityPermissionsCandidatesLabel,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final candidate in widget.candidateRules)
                      ChoiceChip(
                        key: ValueKey('antigravity_candidate_chip_$candidate'),
                        checkmarkColor: theme.colorScheme.primary,
                        label: Text(
                          candidate,
                          style: codeSettings.style(fontSize: 12),
                        ),
                        selected: _controller.text.trim() == candidate,
                        onSelected: (_) {
                          setState(() {
                            _controller.text = candidate;
                            _controller.selection = TextSelection.collapsed(
                              offset: candidate.length,
                            );
                          });
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('antigravity_rule_input'),
                controller: _controller,
                autofocus: widget.initialRule.isEmpty,
                autocorrect: false,
                style: codeSettings.style(fontSize: 13),
                decoration: InputDecoration(
                  labelText: l.antigravityPermissionsRuleLabel,
                  hintText: l.antigravityPermissionsRuleHint,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('antigravity_rule_cancel_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
        FilledButton(
          key: const ValueKey('antigravity_rule_confirm_button'),
          onPressed: hasRule ? _submit : null,
          child: Text(l.antigravityPermissionsAddButton),
        ),
      ],
    );
  }
}
