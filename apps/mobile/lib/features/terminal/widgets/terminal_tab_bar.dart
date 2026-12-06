import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';

/// Compact tab strip showing open terminals, new-tab / restart controls, and
/// an optional close-pane button when embedded in the workspace bottom slot.
class TerminalTabBar extends StatelessWidget {
  final List<TerminalSummary> terminals;
  final String? activeTerminalId;
  final bool isOpening;
  final bool embedded;
  final bool showNewTabButton;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final VoidCallback onNewTab;
  final VoidCallback? onRestart;
  final VoidCallback? onClose;

  const TerminalTabBar({
    super.key,
    required this.terminals,
    required this.activeTerminalId,
    required this.isOpening,
    required this.embedded,
    this.showNewTabButton = true,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onNewTab,
    this.onRestart,
    this.onClose,
  });

  TerminalSummary? get _activeSummary {
    final id = activeTerminalId;
    if (id == null) return null;
    for (final item in terminals) {
      if (item.terminalId == id) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final activeExited = _activeSummary?.exited ?? false;

    return DecoratedBox(
      key: const ValueKey('terminal_tab_bar'),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: colorScheme.outlineVariant, width: 1),
        ),
      ),
      child: SizedBox(
        height: 36,
        child: Row(
          children: [
            if (embedded && terminals.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.terminal,
                      size: 16,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      l.terminalTitle,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                itemCount: terminals.length,
                separatorBuilder: (_, _) => const SizedBox(width: 4),
                itemBuilder: (context, index) {
                  final item = terminals[index];
                  return _TerminalTabChip(
                    summary: item,
                    selected: item.terminalId == activeTerminalId,
                    onSelect: () => onSelectTab(item.terminalId),
                    onClose: () => onCloseTab(item.terminalId),
                  );
                },
              ),
            ),
            if (activeExited && onRestart != null)
              _TabActionIconButton(
                key: const ValueKey('terminal_restart_button'),
                icon: Icons.restart_alt_rounded,
                tooltip: l.terminalRestart,
                onPressed: onRestart,
              ),
            if (showNewTabButton)
              _TabActionIconButton(
                key: const ValueKey('terminal_new_tab_button'),
                icon: Icons.add,
                tooltip: l.terminalNewTab,
                onPressed: isOpening ? null : onNewTab,
                loading: isOpening,
              ),
            if (embedded && onClose != null)
              _TabActionIconButton(
                key: const ValueKey('terminal_close_pane_button'),
                icon: Icons.close,
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: onClose,
              ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

class _TerminalTabChip extends StatelessWidget {
  final TerminalSummary summary;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  const _TerminalTabChip({
    required this.summary,
    required this.selected,
    required this.onSelect,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final background = selected ? colorScheme.surface : Colors.transparent;
    final borderColor = selected
        ? colorScheme.outlineVariant
        : Colors.transparent;
    final textColor = selected
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant;

    return Material(
      key: ValueKey('terminal_tab_${summary.terminalId}'),
      color: background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: borderColor, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.only(left: 8, right: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _TerminalStatusDot(summary: summary, selected: selected),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  summary.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: textColor,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: l.terminalCloseTab,
                child: InkWell(
                  key: ValueKey('terminal_close_tab_${summary.terminalId}'),
                  borderRadius: BorderRadius.circular(4),
                  onTap: onClose,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close,
                      size: 13,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TerminalStatusDot extends StatelessWidget {
  final TerminalSummary summary;
  final bool selected;

  const _TerminalStatusDot({required this.summary, required this.selected});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (summary.exited) {
      return Icon(
        Icons.stop_circle_outlined,
        key: ValueKey('terminal_tab_exited_${summary.terminalId}'),
        size: 12,
        color: colorScheme.error,
      );
    }
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colorScheme.secondary : colorScheme.outline,
      ),
    );
  }
}

class _TabActionIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool loading;

  const _TabActionIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      iconSize: 16,
      color: colorScheme.onSurfaceVariant,
      icon: loading
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator.adaptive(strokeWidth: 2),
            )
          : Icon(icon),
    );
  }
}
