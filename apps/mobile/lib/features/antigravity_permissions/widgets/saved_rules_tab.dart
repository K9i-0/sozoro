import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../theme/code_text_style.dart';
import 'approval_history_tab.dart';

class SavedRulesTab extends StatefulWidget {
  final AntigravityPermissionLists permissions;
  final String? configPath;
  final bool mutating;
  final void Function(AntigravityPermissionListType list, String rule) onRemove;
  final ValueChanged<AntigravityPermissionListType> onAddManual;

  const SavedRulesTab({
    super.key,
    required this.permissions,
    required this.configPath,
    required this.mutating,
    required this.onRemove,
    required this.onAddManual,
  });

  @override
  State<SavedRulesTab> createState() => _SavedRulesTabState();
}

class _SavedRulesTabState extends State<SavedRulesTab> {
  AntigravityPermissionListType _selectedList =
      AntigravityPermissionListType.allow;
  String _query = '';

  String _actionOfRule(String rule) {
    final idx = rule.indexOf('(');
    return idx > 0 ? rule.substring(0, idx) : '';
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final codeSettings = codeTextSettingsOf(context);
    final allRules = widget.permissions.listOf(_selectedList);
    final normalized = _query.trim().toLowerCase();
    final filtered = normalized.isEmpty
        ? allRules
        : [
            for (final rule in allRules)
              if (rule.toLowerCase().contains(normalized)) rule,
          ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SegmentedButton<AntigravityPermissionListType>(
            key: const ValueKey('antigravity_saved_list_selector'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: AntigravityPermissionListType.allow,
                label: Text(
                  '${l.antigravityPermissionsListAllow} (${widget.permissions.allow.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ButtonSegment(
                value: AntigravityPermissionListType.ask,
                label: Text(
                  '${l.antigravityPermissionsListAsk} (${widget.permissions.ask.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ButtonSegment(
                value: AntigravityPermissionListType.deny,
                label: Text(
                  '${l.antigravityPermissionsListDeny} (${widget.permissions.deny.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            selected: {_selectedList},
            onSelectionChanged: (selection) {
              setState(() => _selectedList = selection.first);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('antigravity_saved_rules_filter'),
                  onChanged: (value) => setState(() => _query = value),
                  autocorrect: false,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 18),
                    hintText: MaterialLocalizations.of(context)
                        .searchFieldLabel,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                key: const ValueKey('antigravity_saved_rules_add_button'),
                onPressed: widget.mutating
                    ? null
                    : () => widget.onAddManual(_selectedList),
                icon: const Icon(Icons.add, size: 18),
                label: Text(l.antigravityPermissionsAddButton),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Text(
            widget.configPath?.isNotEmpty == true
                ? '${l.antigravityPermissionsConfigNote}\n${widget.configPath}'
                : l.antigravityPermissionsConfigNote,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  key: const ValueKey('antigravity_saved_rules_empty'),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l.antigravityPermissionsEmptyRules,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : ListView.separated(
                  key: const ValueKey('antigravity_saved_rules_list'),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final rule = filtered[index];
                    return ListTile(
                      key: ValueKey(
                        'antigravity_saved_rule_${_selectedList.wireValue}_$index',
                      ),
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      leading: Icon(
                        antigravityPermissionActionIcon(_actionOfRule(rule)),
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                      title: SelectableText(
                        rule,
                        style: codeSettings.style(
                          fontSize: 12.5,
                          color: cs.onSurface,
                        ),
                      ),
                      trailing: IconButton(
                        key: ValueKey('antigravity_remove_rule_button_$index'),
                        icon: Icon(
                          Icons.delete_outline,
                          size: 19,
                          color: cs.onSurfaceVariant,
                        ),
                        tooltip: l.antigravityPermissionsRemoveButton,
                        onPressed: widget.mutating
                            ? null
                            : () => widget.onRemove(_selectedList, rule),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
