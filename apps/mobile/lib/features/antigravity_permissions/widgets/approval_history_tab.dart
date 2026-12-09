import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/code_text_style.dart';

IconData antigravityPermissionActionIcon(String action) => switch (action) {
  'command' || 'unsandboxed' => Icons.terminal_rounded,
  'mcp' => Icons.extension_outlined,
  'read_file' => Icons.description_outlined,
  'write_file' => Icons.edit_document,
  'read_url' || 'execute_url' => Icons.public_rounded,
  'download_url' => Icons.download_outlined,
  _ => Icons.shield_outlined,
};

class ApprovalHistoryTab extends StatelessWidget {
  final List<AntigravityApprovalHistoryItem> history;
  final String? sessionId;
  final bool mutating;
  final ValueChanged<AntigravityApprovalHistoryItem> onQuickAllow;
  final ValueChanged<AntigravityApprovalHistoryItem> onCustomize;
  final ValueChanged<AntigravityApprovalHistoryItem> onDismiss;
  final VoidCallback onClearAll;

  const ApprovalHistoryTab({
    super.key,
    required this.history,
    required this.sessionId,
    required this.mutating,
    required this.onQuickAllow,
    required this.onCustomize,
    required this.onDismiss,
    required this.onClearAll,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (history.isEmpty) {
      return Center(
        key: const ValueKey('antigravity_permissions_history_empty'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.history_rounded, size: 40, color: cs.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                l.antigravityPermissionsEmptyHistory,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final hasSession = sessionId != null && sessionId!.isNotEmpty;
    final inSession = hasSession
        ? [
            for (final item in history)
              if (item.matchesSession(sessionId)) item,
          ]
        : const <AntigravityApprovalHistoryItem>[];
    final others = hasSession
        ? [
            for (final item in history)
              if (!item.matchesSession(sessionId)) item,
          ]
        : history;

    final rows = <_HistoryListRow>[
      if (inSession.isNotEmpty) ...[
        _HistorySectionRow(l.antigravityPermissionsThisSession),
        for (final item in inSession) _HistoryItemRow(item),
      ],
      if (others.isNotEmpty) ...[
        if (inSession.isNotEmpty)
          _HistorySectionRow(l.antigravityPermissionsAllSessions),
        for (final item in others) _HistoryItemRow(item),
      ],
    ];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l.antigravityPermissionsConfigNote,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey('antigravity_permissions_clear_button'),
                onPressed: mutating ? null : onClearAll,
                child: Text(l.antigravityPermissionsClearHistory),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            key: const ValueKey('antigravity_permissions_history_list'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              return switch (rows[index]) {
                _HistorySectionRow(:final title) => Padding(
                  padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
                  child: Text(
                    title,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                _HistoryItemRow(:final item) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _ApprovalHistoryCard(
                    item: item,
                    mutating: mutating,
                    onQuickAllow: () => onQuickAllow(item),
                    onCustomize: () => onCustomize(item),
                    onDismiss: () => onDismiss(item),
                  ),
                ),
              };
            },
          ),
        ),
      ],
    );
  }
}

sealed class _HistoryListRow {
  const _HistoryListRow();
}

class _HistorySectionRow extends _HistoryListRow {
  final String title;
  const _HistorySectionRow(this.title);
}

class _HistoryItemRow extends _HistoryListRow {
  final AntigravityApprovalHistoryItem item;
  const _HistoryItemRow(this.item);
}

class _ApprovalHistoryCard extends StatelessWidget {
  final AntigravityApprovalHistoryItem item;
  final bool mutating;
  final VoidCallback onQuickAllow;
  final VoidCallback onCustomize;
  final VoidCallback onDismiss;

  const _ApprovalHistoryCard({
    required this.item,
    required this.mutating,
    required this.onQuickAllow,
    required this.onCustomize,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final appColors = theme.extension<AppColors>()!;
    final codeSettings = codeTextSettingsOf(context);
    final conflict = item.blockedBy;

    return Card(
      key: ValueKey('antigravity_history_card_${item.id}'),
      margin: EdgeInsets.zero,
      elevation: 0,
      color: cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.75)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  antigravityPermissionActionIcon(item.action),
                  size: 18,
                  color: item.alreadyAllowed
                      ? cs.primary
                      : appColors.permissionIcon,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.suggestedRule,
                        style: codeSettings.style(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                      if (item.targetSummary != item.suggestedRule) ...[
                        const SizedBox(height: 2),
                        Text(
                          item.targetSummary,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: codeSettings.style(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    l.antigravityPermissionsCount(item.count),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (conflict != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: conflict.list == AntigravityPermissionListType.deny
                      ? cs.errorContainer.withValues(alpha: 0.5)
                      : cs.tertiaryContainer.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  conflict.list == AntigravityPermissionListType.deny
                      ? l.antigravityPermissionsBlockedByDeny(conflict.rule)
                      : l.antigravityPermissionsBlockedByAsk(conflict.rule),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: conflict.list == AntigravityPermissionListType.deny
                        ? cs.onErrorContainer
                        : cs.onTertiaryContainer,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (item.alreadyAllowed)
                  Chip(
                    key: ValueKey('antigravity_history_allowed_${item.id}'),
                    avatar: Icon(
                      Icons.check_circle_outline,
                      size: 16,
                      color: cs.primary,
                    ),
                    label: Text(l.antigravityPermissionsAlreadyAllowed),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  )
                else
                  FilledButton.tonalIcon(
                    key: ValueKey(
                      'antigravity_history_allow_button_${item.id}',
                    ),
                    onPressed: mutating ? null : onQuickAllow,
                    icon: const Icon(Icons.add_circle_outline, size: 16),
                    label: Text(l.antigravityPermissionsAddAllow),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                    ),
                  ),
                OutlinedButton.icon(
                  key: ValueKey(
                    'antigravity_history_customize_button_${item.id}',
                  ),
                  onPressed: mutating ? null : onCustomize,
                  icon: const Icon(Icons.tune_rounded, size: 15),
                  label: Text(l.antigravityPermissionsEditAndAdd),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                ),
                TextButton(
                  key: ValueKey(
                    'antigravity_history_dismiss_button_${item.id}',
                  ),
                  onPressed: mutating ? null : onDismiss,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: cs.onSurfaceVariant,
                  ),
                  child: Text(l.antigravityPermissionsDismiss),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
