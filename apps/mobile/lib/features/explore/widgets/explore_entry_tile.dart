import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../utils/platform_helper.dart';
import '../../../widgets/adaptive_context_menu.dart';
import '../../../widgets/file_type_icon.dart';
import '../state/explore_state.dart';

enum _ExploreEntryAction { openExternal, revealInFinder, share }

class ExploreEntryTile extends StatelessWidget {
  final ExploreEntry entry;
  final VoidCallback onTap;
  final VoidCallback? onShareFile;
  final VoidCallback? onOpenExternal;
  final VoidCallback? onRevealInFinder;
  final bool isHighlighted;
  final bool showPath;

  const ExploreEntryTile({
    super.key,
    required this.entry,
    required this.onTap,
    this.onShareFile,
    this.onOpenExternal,
    this.onRevealInFinder,
    this.isHighlighted = false,
    this.showPath = false,
  });

  Future<void> _showContextMenu(BuildContext context, Offset? position) async {
    final l10n = AppLocalizations.of(context);
    final action = await showAdaptiveActionMenu<_ExploreEntryAction>(
      context: context,
      position: position,
      items: [
        if (onOpenExternal != null)
          AdaptiveActionMenuItem(
            key: ValueKey(
              'explore_entry_open_external_${entry.relativePath}_button',
            ),
            value: _ExploreEntryAction.openExternal,
            icon: Icons.open_in_new_rounded,
            label: l10n.openInExternalApp,
          ),
        if (onRevealInFinder != null)
          AdaptiveActionMenuItem(
            key: ValueKey('explore_entry_reveal_${entry.relativePath}_button'),
            value: _ExploreEntryAction.revealInFinder,
            icon: Icons.folder_open_outlined,
            label: l10n.finderReveal,
          ),
        if (onShareFile != null)
          AdaptiveActionMenuItem(
            key: ValueKey('explore_entry_share_${entry.relativePath}_button'),
            value: _ExploreEntryAction.share,
            icon: Icons.ios_share_outlined,
            label: l10n.fileTransferShareOrSave,
          ),
      ],
    );
    switch (action) {
      case _ExploreEntryAction.openExternal:
        onOpenExternal?.call();
      case _ExploreEntryAction.revealInFinder:
        onRevealInFinder?.call();
      case _ExploreEntryAction.share:
        onShareFile?.call();
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final ignoredColor = colorScheme.onSurfaceVariant.withValues(alpha: 0.62);
    final hasMenu =
        !entry.isDirectory &&
        (onOpenExternal != null ||
            onRevealInFinder != null ||
            onShareFile != null);
    final l10n = AppLocalizations.of(context);
    final tile = ListTile(
      key: ValueKey('explore_entry_${entry.relativePath}'),
      tileColor: isHighlighted
          ? Theme.of(context).colorScheme.primaryContainer
                .withValues(alpha: 0.4)
          : null,
      dense: true,
      leading: FileTypeIcon(
        path: entry.name,
        isDirectory: entry.isDirectory,
        isIgnored: entry.isIgnored,
        size: 20,
      ),
      title: Text(
        entry.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: entry.isIgnored ? TextStyle(color: ignoredColor) : null,
      ),
      subtitle: entry.isDirectory && !showPath
          ? null
          : Text(
              entry.isIgnored
                  ? 'Ignored · ${entry.relativePath}'
                  : entry.relativePath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontFamily: 'monospace',
                color: entry.isIgnored ? ignoredColor : null,
              ),
            ),
      trailing: entry.isDirectory
          ? const Icon(Icons.chevron_right, size: 18)
          : !hasMenu
          ? null
          : PopupMenuButton<_ExploreEntryAction>(
              key: ValueKey(
                'explore_entry_actions_${entry.relativePath}_button',
              ),
              tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
              onSelected: (action) {
                switch (action) {
                  case _ExploreEntryAction.openExternal:
                    onOpenExternal?.call();
                  case _ExploreEntryAction.revealInFinder:
                    onRevealInFinder?.call();
                  case _ExploreEntryAction.share:
                    onShareFile?.call();
                }
              },
              itemBuilder: (context) => [
                if (onOpenExternal != null)
                  PopupMenuItem<_ExploreEntryAction>(
                    key: ValueKey(
                      'explore_entry_open_external_${entry.relativePath}_button',
                    ),
                    value: _ExploreEntryAction.openExternal,
                    child: Row(
                      children: [
                        const Icon(Icons.open_in_new_rounded, size: 20),
                        const SizedBox(width: 12),
                        Text(l10n.openInExternalApp),
                      ],
                    ),
                  ),
                if (onRevealInFinder != null)
                  PopupMenuItem<_ExploreEntryAction>(
                    key: ValueKey(
                      'explore_entry_reveal_${entry.relativePath}_button',
                    ),
                    value: _ExploreEntryAction.revealInFinder,
                    child: Row(
                      children: [
                        const Icon(Icons.folder_open_outlined, size: 20),
                        const SizedBox(width: 12),
                        Text(l10n.finderReveal),
                      ],
                    ),
                  ),
                if (onShareFile != null)
                  PopupMenuItem<_ExploreEntryAction>(
                    key: ValueKey(
                      'explore_entry_share_${entry.relativePath}_button',
                    ),
                    value: _ExploreEntryAction.share,
                    child: Row(
                      children: [
                        const Icon(Icons.ios_share_outlined, size: 20),
                        const SizedBox(width: 12),
                        Text(l10n.fileTransferShareOrSave),
                      ],
                    ),
                  ),
              ],
            ),
      onTap: onTap,
    );
    if (!hasMenu || !isDesktopPlatform) return tile;
    return AdaptiveContextMenuRegion(
      enableLongPress: false,
      onOpen: (position) => unawaited(_showContextMenu(context, position)),
      child: tile,
    );
  }
}
