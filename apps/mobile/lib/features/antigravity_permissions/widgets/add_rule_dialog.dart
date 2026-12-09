import 'package:flutter/services.dart';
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      title: Text(l.antigravityPermissionsAddRuleTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SizedBox(
          width: double.maxFinite,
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
                  for (var i = 0; i < widget.candidateRules.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    _CandidateRuleOption(
                      key: ValueKey(
                        'antigravity_candidate_chip_${widget.candidateRules[i]}',
                      ),
                      rule: widget.candidateRules[i],
                      selected:
                          _controller.text.trim() == widget.candidateRules[i],
                      onTap: () {
                        final candidate = widget.candidateRules[i];
                        setState(() {
                          _controller.text = candidate;
                          _controller.selection = TextSelection.collapsed(
                            offset: candidate.length,
                          );
                        });
                      },
                    ),
                  ],
                ],
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('antigravity_rule_input'),
                  controller: _controller,
                  autofocus: widget.initialRule.isEmpty,
                  autocorrect: false,
                  minLines: 2,
                  maxLines: 5,
                  keyboardType: TextInputType.text,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [
                    FilteringTextInputFormatter.singleLineFormatter,
                  ],
                  style: codeSettings.style(fontSize: 13),
                  decoration: InputDecoration(
                    labelText: l.antigravityPermissionsRuleLabel,
                    hintText: l.antigravityPermissionsRuleHint,
                    border: const OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _submit(),
                ),
              ],
            ),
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

class _CandidateRuleOption extends StatelessWidget {
  final String rule;
  final bool selected;
  final VoidCallback onTap;

  const _CandidateRuleOption({
    super.key,
    required this.rule,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final codeSettings = codeTextSettingsOf(context);
    final borderRadius = BorderRadius.circular(10);

    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? cs.primary.withValues(alpha: 0.14)
            : cs.surfaceContainerHighest.withValues(alpha: 0.35),
        shape: RoundedRectangleBorder(
          borderRadius: borderRadius,
          side: BorderSide(
            color: selected ? cs.primary : cs.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: borderRadius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 18,
                    color: selected ? cs.primary : cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    rule,
                    softWrap: true,
                    style: codeSettings.style(
                      fontSize: 12,
                      color: cs.onSurface,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
