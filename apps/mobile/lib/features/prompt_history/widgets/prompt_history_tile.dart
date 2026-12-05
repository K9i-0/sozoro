import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/prompt_history_service.dart';
import '../../../utils/command_parser.dart';
import '../../../utils/platform_helper.dart';

final _querySplitPattern = RegExp(r'\s+');

/// A single row in the prompt history list.
///
/// Shows the prompt text (with search query highlighting), use count badge,
/// relative time, copy/favorite actions, desktop hover delete, and mobile
/// swipe-to-delete.
class PromptHistoryTile extends StatelessWidget {
  final PromptHistoryEntry entry;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final VoidCallback onDelete;

  /// Highlights the row as the keyboard selection.
  final bool selected;

  /// Current search query; matching terms are highlighted inside the text.
  final String query;

  const PromptHistoryTile({
    super.key,
    required this.entry,
    required this.onTap,
    required this.onToggleFavorite,
    required this.onDelete,
    this.selected = false,
    this.query = '',
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Slidable(
      key: ValueKey('prompt_history_dismiss_${entry.id}'),
      endActionPane: entry.isFavorite
          ? null
          : ActionPane(
              motion: const BehindMotion(),
              extentRatio: 0.18,
              children: [
                CustomSlidableAction(
                  onPressed: (_) => onDelete(),
                  backgroundColor: Colors.transparent,
                  padding: EdgeInsets.zero,
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: cs.error,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.delete_outline,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                ),
              ],
            ),
      child: _PromptHistoryTileContent(
        entry: entry,
        selected: selected,
        query: query,
        onTap: onTap,
        onToggleFavorite: onToggleFavorite,
        onDelete: onDelete,
      ),
    );
  }
}

class _PromptHistoryTileContent extends StatefulWidget {
  final PromptHistoryEntry entry;
  final bool selected;
  final String query;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final VoidCallback onDelete;

  const _PromptHistoryTileContent({
    required this.entry,
    required this.selected,
    required this.query,
    required this.onTap,
    required this.onToggleFavorite,
    required this.onDelete,
  });

  @override
  State<_PromptHistoryTileContent> createState() =>
      _PromptHistoryTileContentState();
}

class _PromptHistoryTileContentState extends State<_PromptHistoryTileContent> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l = Localizations.of<AppLocalizations>(context, AppLocalizations);
    final entry = widget.entry;
    final displayText = formatCommandText(entry.text);
    final isCommand = entry.commandKind != 'none';
    final relativeTime = formatCompactRelativeTime(entry.lastUsedAt);
    final showHoverDelete = isDesktopPlatform && _hovered && !entry.isFavorite;

    final backgroundColor = widget.selected
        ? cs.primaryContainer.withValues(alpha: 0.32)
        : _hovered
        ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
        : null;

    return MouseRegion(
      onEnter: isDesktopPlatform
          ? (_) => setState(() => _hovered = true)
          : null,
      onExit: isDesktopPlatform
          ? (_) => setState(() => _hovered = false)
          : null,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: widget.selected ? cs.primary : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: ListTile(
          key: ValueKey('prompt_history_item_${entry.id}'),
          tileColor: backgroundColor,
          contentPadding: const EdgeInsets.only(left: 13, right: 8),
          onTap: () {
            HapticFeedback.selectionClick();
            widget.onTap();
          },
          title: Tooltip(
            message: entry.text,
            waitDuration: const Duration(milliseconds: 600),
            child: _HighlightedPromptText(
              text: displayText,
              query: widget.query,
              isCommand: isCommand,
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (relativeTime != null) ...[
                Text(
                  relativeTime,
                  style: TextStyle(
                    fontSize: 11,
                    color: cs.outline,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (entry.useCount > 1) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    'x${entry.useCount}',
                    style: TextStyle(
                      fontSize: 11,
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 2),
              ],
              if (showHoverDelete)
                IconButton(
                  key: ValueKey('prompt_history_hover_delete_${entry.id}'),
                  tooltip: l?.delete ?? 'Delete',
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    widget.onDelete();
                  },
                  icon: const Icon(Icons.delete_outline, size: 16),
                  color: cs.outline,
                  hoverColor: cs.errorContainer.withValues(alpha: 0.4),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              _PromptHistoryCopyButton(
                key: ValueKey('prompt_history_copy_${entry.id}'),
                textToCopy: entry.text,
              ),
              IconButton(
                tooltip: l?.favorite ?? 'Favorite',
                onPressed: () {
                  HapticFeedback.selectionClick();
                  widget.onToggleFavorite();
                },
                icon: Icon(
                  entry.isFavorite ? Icons.star : Icons.star_border,
                  size: 19,
                ),
                color: entry.isFavorite ? Colors.amber : cs.outline,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 30,
                  height: 30,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          dense: true,
        ),
      ),
    );
  }
}

class _HighlightedPromptText extends StatelessWidget {
  final String text;
  final String query;
  final bool isCommand;

  const _HighlightedPromptText({
    required this.text,
    required this.query,
    required this.isCommand,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final baseStyle = TextStyle(
      fontSize: 14,
      color: cs.onSurface,
      fontFamily: isCommand ? 'monospace' : null,
      fontWeight: isCommand ? FontWeight.w500 : FontWeight.normal,
    );

    final terms = query
        .trim()
        .toLowerCase()
        .split(_querySplitPattern)
        .where((term) => term.isNotEmpty)
        .toList();
    if (terms.isEmpty) {
      return Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    final ranges = computeHighlightRanges(text, terms);
    if (ranges.isEmpty) {
      return Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    final highlightStyle = baseStyle.copyWith(
      backgroundColor: cs.primaryContainer,
      color: cs.onPrimaryContainer,
      fontWeight: FontWeight.w600,
    );
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final range in ranges) {
      if (range.$1 > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, range.$1)));
      }
      spans.add(
        TextSpan(
          text: text.substring(range.$1, range.$2),
          style: highlightStyle,
        ),
      );
      cursor = range.$2;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Computes merged, non-overlapping `[start, end)` highlight ranges for [terms]
/// within [text], matching case-insensitively.
List<(int, int)> computeHighlightRanges(String text, List<String> terms) {
  if (text.isEmpty || terms.isEmpty) return const [];
  final lower = text.toLowerCase();
  if (lower.length != text.length) return const [];

  final raw = <(int, int)>[];
  for (final term in terms) {
    if (term.isEmpty) continue;
    var index = lower.indexOf(term);
    while (index >= 0) {
      raw.add((index, index + term.length));
      index = lower.indexOf(term, index + term.length);
    }
  }
  if (raw.isEmpty) return const [];

  raw.sort(
    (a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2),
  );
  final merged = <(int, int)>[raw.first];
  for (var i = 1; i < raw.length; i++) {
    final current = raw[i];
    final last = merged.last;
    if (current.$1 <= last.$2) {
      merged[merged.length - 1] = (
        last.$1,
        current.$2 > last.$2 ? current.$2 : last.$2,
      );
    } else {
      merged.add(current);
    }
  }
  return merged;
}

/// Formats [timestamp] as a compact relative string (e.g. `5m`, `2h`, `3d`,
/// `12/4`), or `null` if the timestamp is unset (epoch 0).
String? formatCompactRelativeTime(DateTime timestamp, {DateTime? now}) {
  if (timestamp.millisecondsSinceEpoch <= 0) return null;
  final current = now ?? DateTime.now();
  final diff = current.difference(timestamp);
  if (diff.isNegative) {
    final local = timestamp.toLocal();
    return '${local.month}/${local.day}';
  }
  if (diff.inMinutes < 1) return '<1m';
  if (diff.inHours < 1) return '${diff.inMinutes}m';
  if (diff.inDays < 1) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  final local = timestamp.toLocal();
  return '${local.month}/${local.day}';
}

class _PromptHistoryCopyButton extends StatefulWidget {
  const _PromptHistoryCopyButton({super.key, required this.textToCopy});

  final String textToCopy;

  @override
  State<_PromptHistoryCopyButton> createState() =>
      _PromptHistoryCopyButtonState();
}

class _PromptHistoryCopyButtonState extends State<_PromptHistoryCopyButton> {
  Timer? _resetTimer;
  var _copied = false;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  void _copy() {
    HapticFeedback.selectionClick();
    unawaited(Clipboard.setData(ClipboardData(text: widget.textToCopy)));
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = Localizations.of<AppLocalizations>(context, AppLocalizations);
    final cs = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: _copied ? (l?.copied ?? 'Copied') : (l?.copy ?? 'Copy'),
      onPressed: _copy,
      icon: Icon(_copied ? Icons.check : Icons.copy_outlined, size: 16),
      color: _copied ? cs.primary : cs.outline,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      visualDensity: VisualDensity.compact,
    );
  }
}
