import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import '../theme/provider_style.dart';
import 'slash_command_sheet.dart';

class FileMentionOverlay extends StatefulWidget {
  final List<SlashCommand> filteredPlugins;
  final List<String> filteredFiles;
  final List<List<int>> matchIndices;
  final bool isTruncated;
  final int selectedIndex;
  final void Function(SlashCommand plugin)? onSelectPlugin;
  final void Function(String filePath) onSelect;
  final VoidCallback onDismiss;

  const FileMentionOverlay({
    super.key,
    this.filteredPlugins = const [],
    required this.filteredFiles,
    this.matchIndices = const [],
    this.isTruncated = false,
    this.selectedIndex = 0,
    this.onSelectPlugin,
    required this.onSelect,
    required this.onDismiss,
  });

  @override
  State<FileMentionOverlay> createState() => _FileMentionOverlayState();
}

class _FileMentionOverlayState extends State<FileMentionOverlay> {
  static const _itemExtent = 52.0;
  final _scrollController = ScrollController();

  @override
  void didUpdateWidget(covariant FileMentionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.filteredFiles.length != widget.filteredFiles.length) {
      _ensureSelectedVisible();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _ensureSelectedVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      final itemTop = widget.selectedIndex * _itemExtent;
      final itemBottom = itemTop + _itemExtent;
      final visibleTop = position.pixels;
      final visibleBottom = visibleTop + position.viewportDimension;
      final target = itemTop < visibleTop
          ? itemTop
          : itemBottom > visibleBottom
          ? itemBottom - position.viewportDimension
          : null;
      if (target == null) return;
      _scrollController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    });
  }

  bool _isDirectoryPath(String path) => path.endsWith('/');

  String _displayPath(String path) =>
      _isDirectoryPath(path) ? path.substring(0, path.length - 1) : path;

  IconData _fileIcon(String path) {
    if (_isDirectoryPath(path)) return Icons.folder_outlined;
    if (path.endsWith('.dart')) return Icons.code;
    if (path.endsWith('.ts') || path.endsWith('.tsx')) return Icons.javascript;
    if (path.endsWith('.json')) return Icons.data_object;
    if (path.endsWith('.yaml') || path.endsWith('.yml')) return Icons.settings;
    if (path.endsWith('.md')) return Icons.description;
    if (path.contains('/test/')) return Icons.science;
    return Icons.insert_drive_file_outlined;
  }

  Widget _buildHighlightedText({
    required String text,
    required Set<int> matchedOffsets,
    required TextStyle baseStyle,
    required TextStyle highlightStyle,
  }) {
    if (matchedOffsets.isEmpty) {
      return Text(text, style: baseStyle, overflow: TextOverflow.ellipsis);
    }
    final spans = <TextSpan>[];
    var runStart = 0;
    var runMatched = matchedOffsets.contains(0);
    for (var i = 1; i <= text.length; i++) {
      final isEnd = i == text.length;
      final matched = !isEnd && matchedOffsets.contains(i);
      if (isEnd || matched != runMatched) {
        spans.add(
          TextSpan(
            text: text.substring(runStart, i),
            style: runMatched ? highlightStyle : baseStyle,
          ),
        );
        runStart = i;
        runMatched = matched;
      }
    }
    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      overflow: TextOverflow.ellipsis,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final appColors = Theme.of(context).extension<AppColors>();
    final subtleText = appColors?.subtleText ?? cs.onSurfaceVariant;
    final itemCount =
        widget.filteredPlugins.length + widget.filteredFiles.length;
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(12),
      color: cs.surfaceContainer,
      child: Container(
        constraints: const BoxConstraints(maxHeight: 220),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: cs.outlineVariant, width: 0.5),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView.builder(
                controller: _scrollController,
                shrinkWrap: true,
                itemExtent: _itemExtent,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: itemCount,
                itemBuilder: (context, index) {
                  final pluginCount = widget.filteredPlugins.length;
                  if (index < pluginCount) {
                    final plugin = widget.filteredPlugins[index];
                    final isSelected = index == widget.selectedIndex;
                    // A session looks the same before and after it is picked.
                    final provider = plugin.sessionProvider;
                    final color = provider == null
                        ? cs.primary
                        : providerStyleFor(context, provider).foreground;
                    return InkWell(
                      key: ValueKey('plugin_completion_item_$index'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => widget.onSelectPlugin?.call(plugin),
                      child: Container(
                        decoration: BoxDecoration(
                          color: isSelected
                              ? cs.primaryContainer.withValues(alpha: 0.55)
                              : null,
                          border: Border(
                            left: BorderSide(
                              color: isSelected
                                  ? cs.primary
                                  : Colors.transparent,
                              width: 3,
                            ),
                          ),
                        ),
                        padding: const EdgeInsets.fromLTRB(9, 6, 12, 6),
                        child: Row(
                          children: [
                            if (provider == null)
                              Icon(plugin.icon, size: 16, color: color)
                            else
                              ProviderIcon(provider, size: 16, color: color),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    plugin.command,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: color,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    plugin.description,
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: subtleText,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  final fileIndex = index - pluginCount;
                  final file = widget.filteredFiles[fileIndex];
                  final displayPath = _displayPath(file);
                  final lastSlash = displayPath.lastIndexOf('/');
                  final fileNameStart = lastSlash < 0 ? 0 : lastSlash + 1;
                  final fileName = displayPath.substring(fileNameStart);
                  final dirPath = lastSlash < 0
                      ? ''
                      : displayPath.substring(0, lastSlash);
                  final indices = fileIndex < widget.matchIndices.length
                      ? widget.matchIndices[fileIndex]
                      : const <int>[];
                  final fileNameMatches = <int>{};
                  final dirMatches = <int>{};
                  for (final matchIdx in indices) {
                    if (matchIdx >= 0 && matchIdx < lastSlash) {
                      dirMatches.add(matchIdx);
                    } else if (matchIdx >= fileNameStart &&
                        matchIdx < displayPath.length) {
                      fileNameMatches.add(matchIdx - fileNameStart);
                    }
                  }
                  final isDir = _isDirectoryPath(file);
                  final accentColor = isDir ? cs.secondary : cs.primary;
                  final fileNameStyle = TextStyle(
                    fontSize: 13,
                    fontWeight: fileNameMatches.isEmpty
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: accentColor,
                  );
                  final fileNameHighlightStyle = fileNameStyle.copyWith(
                    fontWeight: FontWeight.w800,
                    color: accentColor,
                    backgroundColor: accentColor.withValues(alpha: 0.14),
                  );
                  final dirStyle = TextStyle(fontSize: 10, color: subtleText);
                  final dirHighlightStyle = dirStyle.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.primary,
                    backgroundColor: cs.primary.withValues(alpha: 0.12),
                  );
                  final isSelected = index == widget.selectedIndex;
                  return InkWell(
                    key: ValueKey('file_completion_item_$index'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => widget.onSelect(file),
                    child: Container(
                      decoration: BoxDecoration(
                        color: isSelected
                            ? cs.primaryContainer.withValues(alpha: 0.55)
                            : null,
                        border: Border(
                          left: BorderSide(
                            color: isSelected ? cs.primary : Colors.transparent,
                            width: 3,
                          ),
                        ),
                      ),
                      padding: const EdgeInsets.fromLTRB(9, 6, 12, 6),
                      child: Row(
                        children: [
                          Icon(_fileIcon(file), size: 16, color: subtleText),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildHighlightedText(
                                  text: fileName,
                                  matchedOffsets: fileNameMatches,
                                  baseStyle: fileNameStyle,
                                  highlightStyle: fileNameHighlightStyle,
                                ),
                                if (dirPath.isNotEmpty)
                                  _buildHighlightedText(
                                    text: dirPath,
                                    matchedOffsets: dirMatches,
                                    baseStyle: dirStyle,
                                    highlightStyle: dirHighlightStyle,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            if (widget.isTruncated)
              Container(
                key: const ValueKey('file_mention_truncated_footer'),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: cs.outlineVariant, width: 0.5),
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 13, color: subtleText),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        AppLocalizations.of(context).fileMentionIndexTruncated,
                        style: TextStyle(fontSize: 11, color: subtleText),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
