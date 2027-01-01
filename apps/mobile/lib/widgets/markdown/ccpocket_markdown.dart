import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:markdown_kit/markdown_kit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/logger.dart';
import '../../features/file_peek/file_path_syntax.dart';
import '../../features/file_peek/markdown_link_handler.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/code_text_style.dart';
import '../../theme/markdown_style.dart';
import '../../utils/platform_helper.dart';
import '../bubbles/markdown_image_chip.dart';
import 'markdown_math.dart';
import 'markdown_mermaid.dart';

/// Resolves Sozoro's Material selection highlight color (with alpha) from
/// [ThemeData], preserving high contrast on both light/dark surfaces and
/// `UserBubble`.
Color ccpocketSelectionHighlightColor(BuildContext context) {
  final theme = Theme.of(context);
  return theme.textSelectionTheme.selectionColor ??
      theme.colorScheme.primary.withValues(alpha: 0.40);
}

/// Resolves Sozoro's solid opaque handle accent color.
Color ccpocketSelectionHandleColor(BuildContext context) {
  final theme = Theme.of(context);
  return theme.textSelectionTheme.selectionHandleColor ??
      theme.colorScheme.primary;
}

/// Context menu builder for [CcpocketSelectionScope], [CcpocketMarkdown], and
/// [CcpocketSelectableText].
///
/// Renders Material's [AdaptiveTextSelectionToolbar] with:
/// - **Copy** (plain text)
/// - **Copy as Markdown** (when [showCopyAsMarkdown] is `true` and the active
///   document is not classified as plain text by [isPlainTextDocument])
/// - **Search with Google** (native macOS only)
/// - **Select All**
Widget ccpocketSelectionContextMenuBuilder(
  BuildContext context,
  MarkdownSelectionScopeState state, {
  bool showCopyAsMarkdown = true,
  bool Function(String documentId)? isPlainTextDocument,
}) {
  final plainText = state.selectedPlainText;
  final trimmed = plainText.trim();
  final markdown = state.selectedMarkdown;
  final activeDocId = state.controller.selection?.base.documentId;
  final includeCopyAsMarkdown =
      showCopyAsMarkdown &&
      markdown.isNotEmpty &&
      (activeDocId == null ||
          !(isPlainTextDocument?.call(activeDocId) ?? false));

  final l = Localizations.of<AppLocalizations>(context, AppLocalizations);
  final copyAsMarkdownLabel =
      l?.copyAsMarkdownSelectionAction ?? 'Copy as Markdown';
  final googleSearchLabel =
      l?.googleSearchSelectionAction ?? 'Search with Google';

  final items = <ContextMenuButtonItem>[
    if (plainText.isNotEmpty)
      ContextMenuButtonItem(
        type: ContextMenuButtonType.copy,
        onPressed: () {
          unawaited(state.copySelection());
        },
      ),
    if (includeCopyAsMarkdown)
      ContextMenuButtonItem(
        label: copyAsMarkdownLabel,
        onPressed: () {
          unawaited(state.copySelectionAsMarkdown());
        },
      ),
    if (isMacOSPlatform && trimmed.isNotEmpty)
      ContextMenuButtonItem(
        label: googleSearchLabel,
        onPressed: () {
          state.hideToolbar();
          unawaited(_openGoogleSearch(trimmed));
        },
      ),
    ContextMenuButtonItem(
      type: ContextMenuButtonType.selectAll,
      onPressed: state.selectAll,
    ),
  ];

  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: state.contextMenuAnchors,
    buttonItems: items,
  );
}

Future<void> _openGoogleSearch(String query) async {
  if (query.isEmpty) return;
  final uri = Uri.https('www.google.com', '/search', {'q': query});
  try {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      logger.error('Failed to open Google search: $uri');
    }
  } catch (error, stackTrace) {
    logger.error('Failed to open Google search', error, stackTrace);
  }
}

/// Custom solid-colored selection handle builder matching iOS pin / Android
/// teardrop shapes while keeping the opaque 44x44 hit target from
/// `markdown_kit`.
Widget ccpocketSelectionHandleBuilder(
  BuildContext context,
  MarkdownSelectionHandleType type,
  double lineHeight,
  Color color,
) {
  final solidColor = ccpocketSelectionHandleColor(context);
  final isApple =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
  return CustomPaint(
    size: const Size(kMarkdownHandleMinHitSize, kMarkdownHandleMinHitSize),
    painter: isApple
        ? _CcpocketAppleHandlePainter(
            type: type,
            lineHeight: lineHeight,
            color: solidColor,
          )
        : _CcpocketTeardropHandlePainter(type: type, color: solidColor),
  );
}

class _CcpocketAppleHandlePainter extends CustomPainter {
  const _CcpocketAppleHandlePainter({
    required this.type,
    required this.lineHeight,
    required this.color,
  });

  final MarkdownSelectionHandleType type;
  final double lineHeight;
  final Color color;

  static const double _ballRadius = 5.5;
  static const double _stemWidth = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final cx = size.width / 2;

    if (type == MarkdownSelectionHandleType.start) {
      final caretTopY = size.height - 14.0;
      final caretBottomY = caretTopY + lineHeight;
      final ballCenterY = caretTopY - _ballRadius;
      canvas.drawRect(
        Rect.fromLTRB(
          cx - _stemWidth / 2,
          caretTopY,
          cx + _stemWidth / 2,
          caretBottomY,
        ),
        paint,
      );
      canvas.drawCircle(Offset(cx, ballCenterY), _ballRadius, paint);
    } else {
      const caretBottomY = 6.0;
      final caretTopY = caretBottomY - lineHeight;
      final ballCenterY = caretBottomY + _ballRadius;
      canvas.drawRect(
        Rect.fromLTRB(
          cx - _stemWidth / 2,
          caretTopY,
          cx + _stemWidth / 2,
          caretBottomY,
        ),
        paint,
      );
      canvas.drawCircle(Offset(cx, ballCenterY), _ballRadius, paint);
    }
  }

  @override
  bool shouldRepaint(_CcpocketAppleHandlePainter oldDelegate) {
    return oldDelegate.type != type ||
        oldDelegate.lineHeight != lineHeight ||
        oldDelegate.color != color;
  }
}

class _CcpocketTeardropHandlePainter extends CustomPainter {
  const _CcpocketTeardropHandlePainter({
    required this.type,
    required this.color,
  });

  final MarkdownSelectionHandleType type;
  final Color color;

  static const double _radius = 10.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final isStart = type == MarkdownSelectionHandleType.start;
    final tipX = isStart ? size.width * 0.75 : size.width * 0.25;
    const tipY = 6.0;
    final centerX = isStart ? tipX - _radius : tipX + _radius;
    const centerY = tipY + _radius;

    final path = Path()
      ..addOval(
        Rect.fromCircle(center: Offset(centerX, centerY), radius: _radius),
      );
    if (isStart) {
      path.addRect(Rect.fromLTWH(centerX, tipY, _radius, _radius));
    } else {
      path.addRect(Rect.fromLTWH(tipX, tipY, _radius, _radius));
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_CcpocketTeardropHandlePainter oldDelegate) {
    return oldDelegate.type != type || oldDelegate.color != color;
  }
}

/// Sozoro-styled [MarkdownSelectionScope] wired with `material_ui` colors,
/// opaque solid handles, and [ccpocketSelectionContextMenuBuilder].
class CcpocketSelectionScope extends StatefulWidget {
  const CcpocketSelectionScope({
    super.key,
    required this.child,
    this.controller,
    this.focusNode,
    this.enabled = true,
    this.allowCrossDocumentSelection = false,
    this.showCopyAsMarkdown = true,
    this.isPlainTextDocument,
    this.selectionColor,
    this.autoscroll = const MarkdownSelectionAutoscrollConfig(),
    this.canStartSelectionAt,
    this.onSelectionChanged,
    this.onFileLinkContextMenu,
  });

  final Widget child;
  final MarkdownSelectionController? controller;
  final FocusNode? focusNode;
  final bool enabled;
  final bool allowCrossDocumentSelection;
  final bool showCopyAsMarkdown;
  final bool Function(String documentId)? isPlainTextDocument;
  final Color? selectionColor;
  final MarkdownSelectionAutoscrollConfig autoscroll;
  final MarkdownCanStartSelectionAt? canStartSelectionAt;
  final ValueChanged<MarkdownSelection?>? onSelectionChanged;
  final void Function(String filePath, Offset globalPosition)?
  onFileLinkContextMenu;

  @override
  State<CcpocketSelectionScope> createState() => _CcpocketSelectionScopeState();
}

class _CcpocketSelectionScopeState extends State<CcpocketSelectionScope> {
  MarkdownSelectionController? _ownedController;
  Offset? _suppressedContextMenuPosition;
  int? _pendingContextMenuPointer;
  String? _pendingContextMenuFilePath;

  MarkdownSelectionController get _effectiveController {
    if (widget.controller != null) return widget.controller!;
    return _ownedController ??= MarkdownSelectionController(
      allowCrossDocumentSelection: widget.allowCrossDocumentSelection,
    );
  }

  @override
  void didUpdateWidget(covariant CcpocketSelectionScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (widget.controller != null) {
        _ownedController?.dispose();
        _ownedController = null;
      }
    } else if (widget.controller == null &&
        oldWidget.allowCrossDocumentSelection !=
            widget.allowCrossDocumentSelection) {
      _ownedController?.dispose();
      _ownedController = MarkdownSelectionController(
        allowCrossDocumentSelection: widget.allowCrossDocumentSelection,
      );
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  Widget _buildContextMenu(
    BuildContext context,
    MarkdownSelectionScopeState state,
  ) {
    return ccpocketSelectionContextMenuBuilder(
      context,
      state,
      showCopyAsMarkdown: widget.showCopyAsMarkdown,
      isPlainTextDocument: widget.isPlainTextDocument,
    );
  }

  bool _canStartSelectionAt(Offset global) {
    final suppressed = _suppressedContextMenuPosition;
    if (suppressed != null && (suppressed - global).distance <= kTouchSlop) {
      return false;
    }
    return widget.canStartSelectionAt?.call(global) ?? true;
  }

  void _clearPendingContextMenu() {
    _suppressedContextMenuPosition = null;
    _pendingContextMenuPointer = null;
    _pendingContextMenuFilePath = null;
  }

  void _handlePointerDown(PointerDownEvent event) {
    _clearPendingContextMenu();
    if ((event.buttons & kSecondaryMouseButton) == 0) return;
    if (_effectiveController.hasSelection) return;
    final filePath = hitTestFilePathAtGlobal(context, event.position);
    if (filePath == null) return;
    _suppressedContextMenuPosition = event.position;
    _pendingContextMenuPointer = event.pointer;
    _pendingContextMenuFilePath = filePath;
  }

  void _handlePointerUp(PointerUpEvent event) {
    final startPosition = _suppressedContextMenuPosition;
    final filePath = _pendingContextMenuFilePath;
    if (_pendingContextMenuPointer != event.pointer ||
        startPosition == null ||
        filePath == null) {
      return;
    }
    final isTap = (event.position - startPosition).distance <= kTouchSlop;
    final upPosition = event.position;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _clearPendingContextMenu();
      if (!mounted || !isTap || _effectiveController.hasSelection) return;
      widget.onFileLinkContextMenu?.call(filePath, upPosition);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (_pendingContextMenuPointer == event.pointer) {
      _clearPendingContextMenu();
    }
  }

  @override
  Widget build(BuildContext context) {
    final highlightColor =
        widget.selectionColor ?? ccpocketSelectionHighlightColor(context);
    final enableFileContextMenu =
        isMacOSPlatform && widget.onFileLinkContextMenu != null;
    final child = enableFileContextMenu
        ? Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _handlePointerDown,
            onPointerUp: _handlePointerUp,
            onPointerCancel: _handlePointerCancel,
            child: widget.child,
          )
        : widget.child;
    return MarkdownSelectionScope(
      controller: _effectiveController,
      focusNode: widget.focusNode,
      enabled: widget.enabled,
      selectionColor: highlightColor,
      contextMenuBuilder: _buildContextMenu,
      handleBuilder: ccpocketSelectionHandleBuilder,
      autoscroll: widget.autoscroll,
      canStartSelectionAt:
          enableFileContextMenu || widget.canStartSelectionAt != null
          ? _canStartSelectionAt
          : null,
      onSelectionChanged: widget.onSelectionChanged,
      child: child,
    );
  }
}

final Expando<String> _filePathForTappableSpan = Expando<String>('filePath');

/// Hit-tests rendered markdown paragraphs at [globalPosition] and returns the
/// file path associated with the innermost file-link [TappableTextSpan], if any.
String? hitTestFilePathAtGlobal(BuildContext context, Offset globalPosition) {
  final view = View.maybeOf(context);
  if (view == null) return null;
  final result = HitTestResult();
  WidgetsBinding.instance.hitTestInView(result, globalPosition, view.viewId);
  for (final entry in result.path) {
    final target = entry.target;
    if (target is! RenderSelectableParagraph || !target.hasSize) continue;
    final local = target.globalToLocal(globalPosition);
    if (!(Offset.zero & target.size).contains(local)) continue;
    // Walk baseText rather than text because hover styling clones text.
    final hits = _collectFilePathRanges(target.baseText);
    for (final range in hits) {
      final boxes = target.getBoxesForSelection(
        TextSelection(baseOffset: range.start, extentOffset: range.end),
      );
      for (final box in boxes) {
        if (box.toRect().contains(local)) {
          return range.filePath;
        }
      }
    }
  }
  return null;
}

List<({int start, int end, String filePath})> _collectFilePathRanges(
  InlineSpan root,
) {
  final ranges = <({int start, int end, String filePath})>[];
  var cursor = 0;

  void walk(InlineSpan span) {
    final start = cursor;
    if (span is TextSpan) {
      if (span.text != null) {
        cursor += span.text!.length;
      }
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          walk(child);
        }
      }
    } else if (span is PlaceholderSpan) {
      cursor += 1;
    }
    final end = cursor;
    if (end > start && span is TappableTextSpan) {
      final filePath = _filePathForTappableSpan[span];
      if (filePath != null) {
        ranges.add((start: start, end: end, filePath: filePath));
      }
    }
  }

  walk(root);
  return ranges;
}

/// Shared helper constructing a tappable file-path [TappableTextSpan] with
/// monospace w600 primary styling, dotted underline, solid hover underline,
/// and click cursor.
TappableTextSpan buildCcpocketFilePathSpan({
  required BuildContext context,
  required String displayText,
  required String path,
  required FilePathTapCallback? onTap,
}) {
  final cs = Theme.of(context).colorScheme;
  final baseStyle = TextStyle(
    fontFamily: 'monospace',
    fontSize: 13,
    fontWeight: FontWeight.w600,
    color: cs.primary,
    decoration: TextDecoration.underline,
    decorationColor: cs.primary.withValues(alpha: 0.4),
    decorationStyle: TextDecorationStyle.dotted,
  );
  final hoverStyle = TextStyle(
    color: cs.primary,
    decoration: TextDecoration.underline,
    decorationColor: cs.primary,
    decorationStyle: TextDecorationStyle.solid,
  );
  final span = TappableTextSpan(
    text: displayText,
    style: baseStyle,
    hoverStyle: onTap != null ? hoverStyle : null,
    mouseCursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
    onTap: onTap != null ? () => onTap(path) : null,
  );
  _filePathForTappableSpan[span] = path;
  return span;
}

/// Shared inline-code builder supporting:
/// 1. Backtick file paths (matching `knownPathSuffixes` or explicit paths)
/// 2. Hex color codes (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`) with a
///    baseline-aligned circular swatch + monospace text
/// 3. Standard pill-decorated [CodeTextSpan]
InlineSpan _buildCcpocketInlineCode({
  required BuildContext context,
  required String code,
  required TextStyle style,
  required MarkdownInlineCodeStyle codeStyle,
  required FilePathTapCallback? onFileTap,
  required Set<String> knownPathSuffixes,
  required bool enableColorCodes,
}) {
  if (onFileTap != null &&
      FilePathSyntax.isBacktickFilePath(code, knownPathSuffixes)) {
    return buildCcpocketFilePathSpan(
      context: context,
      displayText: code,
      path: code,
      onTap: onFileTap,
    );
  }

  if (enableColorCodes) {
    final color = parseHexColor(code);
    if (color != null) {
      final cs = Theme.of(context).colorScheme;
      final swatchTextStyle = codeTextSettingsOf(context)
          .style(color: style.color);
      return TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: cs.outline.withValues(alpha: 0.3),
                    width: 0.5,
                  ),
                ),
              ),
            ),
          ),
          TextSpan(text: code, style: swatchTextStyle),
        ],
      );
    }
  }

  return CodeTextSpan(text: code, style: style, codeStyle: codeStyle);
}

/// Renders a [LinkInline] while unwrapping any nested file-path
/// [TappableTextSpan] produced by [_buildCcpocketInlineCode] so tapping a
/// markdown link like `` [`lib/main.dart`](https://github.com/...) `` always
/// activates the outer link destination instead of opening File Peek.
InlineSpan _buildCcpocketInlineLink(
  BuildContext context,
  LinkInline link,
  List<InlineSpan> labelSpans,
  TextStyle style,
  VoidCallback? onTap, {
  Set<String> knownPathSuffixes = const {},
}) {
  final theme = MarkdownTheme.maybeOf(context) ?? buildMarkdownTheme(context);
  final unwrapped = _unwrapNestedTappableSpans(
    labelSpans,
    linkStyle: style,
    codeStyle: theme.inlineCodeStyle,
  );
  final span = TappableTextSpan(
    children: unwrapped,
    style: style,
    hoverStyle: theme.linkHoverStyle,
    mouseCursor: onTap != null ? SystemMouseCursors.click : null,
    onTap: onTap,
  );
  final target = classifyMarkdownLink(
    link.destination,
    knownPathSuffixes: knownPathSuffixes,
  );
  if (target.kind == MarkdownLinkTargetKind.file) {
    _filePathForTappableSpan[span] = target.value;
  }
  return span;
}

List<InlineSpan> _unwrapNestedTappableSpans(
  List<InlineSpan> spans, {
  required TextStyle linkStyle,
  required MarkdownInlineCodeStyle codeStyle,
}) {
  List<InlineSpan>? mutated;
  for (var i = 0; i < spans.length; i++) {
    final original = spans[i];
    final next = _unwrapNestedTappableSpan(
      original,
      linkStyle: linkStyle,
      codeStyle: codeStyle,
    );
    if (!identical(next, original)) {
      mutated ??= spans.sublist(0, i);
    }
    mutated?.add(next);
  }
  return mutated ?? spans;
}

InlineSpan _unwrapNestedTappableSpan(
  InlineSpan span, {
  required TextStyle linkStyle,
  required MarkdownInlineCodeStyle codeStyle,
}) {
  if (span is TappableTextSpan) {
    final resolvedCodeStyle = codeStyle.resolveTextStyle(linkStyle);
    final children = span.children;
    return CodeTextSpan(
      text: span.text,
      style: resolvedCodeStyle,
      codeStyle: codeStyle,
      children: children != null
          ? _unwrapNestedTappableSpans(
              children,
              linkStyle: linkStyle,
              codeStyle: codeStyle,
            )
          : null,
    );
  }
  if (span is TextSpan && span.children != null) {
    final children = span.children!;
    final unwrapped = _unwrapNestedTappableSpans(
      children,
      linkStyle: linkStyle,
      codeStyle: codeStyle,
    );
    if (identical(unwrapped, children)) return span;
    if (span is CodeTextSpan) {
      return CodeTextSpan(
        text: span.text,
        style: span.style,
        codeStyle: span.codeStyle,
        children: unwrapped,
      );
    }
    return TextSpan(text: span.text, style: span.style, children: unwrapped);
  }
  return span;
}

const int _maxSharedMarkdownParsers = 8;
final LinkedHashMap<MarkdownParserOptions, GfmMarkdownParser>
_sharedMarkdownParsers =
    LinkedHashMap<MarkdownParserOptions, GfmMarkdownParser>();

/// Returns a shared [GfmMarkdownParser] pooled by [options] so virtualized
/// scroll-ins and streaming-to-final handoffs reuse parsed AST/block LRU caches
/// instead of allocating an empty per-widget parser on every mount.
GfmMarkdownParser sharedCcpocketMarkdownParser(MarkdownParserOptions options) {
  final existing = _sharedMarkdownParsers.remove(options);
  if (existing != null) {
    _sharedMarkdownParsers[options] = existing;
    return existing;
  }
  final created = GfmMarkdownParser(options: options);
  _sharedMarkdownParsers[options] = created;
  while (_sharedMarkdownParsers.length > _maxSharedMarkdownParsers) {
    _sharedMarkdownParsers.remove(_sharedMarkdownParsers.keys.first);
  }
  return created;
}

@visibleForTesting
int get sharedMarkdownParserCountForTesting => _sharedMarkdownParsers.length;

@visibleForTesting
void resetSharedMarkdownParserCacheForTesting() {
  _sharedMarkdownParsers.clear();
}

/// Isolates every top-level block in its own [RepaintBoundary] while streaming
/// so 30fps tail updates do not re-rasterize completed sibling blocks.
Widget _wrapStreamingMarkdownBlock(int _, MarkdownBlock _, Widget child) {
  return RepaintBoundary(child: child);
}

/// Isolates heavy non-streaming blocks (syntax-highlighted code, tables, and
/// display LaTeX) in their own [RepaintBoundary] without allocating per-block
/// GPU layers for lightweight paragraphs inside already-bounded list items.
Widget _wrapHeavyMarkdownBlock(int _, MarkdownBlock block, Widget child) {
  if (block is CodeBlock || block is TableBlock || block is BlockLatexBlock) {
    return RepaintBoundary(child: child);
  }
  return child;
}

const int _maxRetainedSelectionDocuments = 64;
const int _targetRetainedUnmountedDocuments = 32;
const int _selectionPruneDisposeInterval = 16;

class _SelectionPruneState {
  int disposesSinceCheck = 0;
  bool scheduled = false;
}

final Expando<_SelectionPruneState> _selectionPruneStates =
    Expando<_SelectionPruneState>('ccpocket selection document prune');

void _trackSelectionDocumentDispose(MarkdownSelectionController? controller) {
  if (controller == null || controller.allowCrossDocumentSelection) return;
  final state = _selectionPruneStates[controller] ??= _SelectionPruneState();
  state.disposesSinceCheck++;
  if (state.scheduled ||
      state.disposesSinceCheck < _selectionPruneDisposeInterval) {
    return;
  }
  state.disposesSinceCheck = 0;
  state.scheduled = true;
  SchedulerBinding.instance.addPostFrameCallback((_) {
    state.scheduled = false;
    _pruneUnmountedSelectionDocuments(controller);
  });
}

void _pruneUnmountedSelectionDocuments(MarkdownSelectionController controller) {
  if (controller.allowCrossDocumentSelection) return;
  final docs = controller.documents;
  if (docs.length <= _maxRetainedSelectionDocuments) return;

  final mountedDocIds = <String>{
    for (final surface in controller.mountedSurfaces) surface.documentId,
  };
  final selection = controller.selection;
  final selectedBaseId = selection?.base.documentId;
  final selectedExtentId = selection?.extent.documentId;

  var minMountedOrder = 0;
  var maxMountedOrder = 0;
  var hasMountedOrder = false;
  final evictable = <MarkdownDocumentRef>[];
  for (final ref in docs) {
    final id = ref.id;
    if (mountedDocIds.contains(id)) {
      if (!hasMountedOrder) {
        minMountedOrder = ref.order;
        maxMountedOrder = ref.order;
        hasMountedOrder = true;
      } else {
        if (ref.order < minMountedOrder) minMountedOrder = ref.order;
        if (ref.order > maxMountedOrder) maxMountedOrder = ref.order;
      }
      continue;
    }
    if (id == selectedBaseId || id == selectedExtentId) {
      continue;
    }
    evictable.add(ref);
  }

  final excess = evictable.length - _targetRetainedUnmountedDocuments;
  if (excess <= 0) return;
  if (hasMountedOrder) {
    int distanceFromViewport(MarkdownDocumentRef ref) {
      if (ref.order < minMountedOrder) return minMountedOrder - ref.order;
      if (ref.order > maxMountedOrder) return ref.order - maxMountedOrder;
      return 0;
    }

    evictable.sort((a, b) {
      final byDistance = distanceFromViewport(b)
          .compareTo(distanceFromViewport(a));
      if (byDistance != 0) return byDistance;
      return a.order.compareTo(b.order);
    });
  }
  for (var i = 0; i < excess; i++) {
    controller.removeDocument(evictable[i].id);
  }
}

@visibleForTesting
void pruneSelectionDocumentsForTesting(MarkdownSelectionController controller) {
  _pruneUnmountedSelectionDocuments(controller);
}

MarkdownParserOptions _buildCcpocketParserOptions({
  required bool enableLocalhostAutolink,
  required bool enableBareFilePaths,
  required Set<String> knownPathSuffixes,
}) {
  final rules = <MarkdownInlineRule>[
    if (enableLocalhostAutolink) ...localhostAutolinkInlineRules,
    if (enableBareFilePaths && knownPathSuffixes.isNotEmpty)
      BareFilePathRule(knownPathSuffixes: knownPathSuffixes),
  ];
  return MarkdownParserOptions(inlineRules: rules);
}

/// Sozoro Markdown widget backed by `markdown_kit`'s [MarkdownView].
///
/// Caches [MarkdownParserOptions] and [MarkdownBuilders] across rebuilds so
/// `MarkdownView`'s block-level cache preserves unchanged widgets during
/// streaming and theme-stable rebuilds.
class CcpocketMarkdown extends StatefulWidget {
  const CcpocketMarkdown({
    super.key,
    required this.data,
    this.document,
    this.documentId,
    this.documentOrder = 0,
    this.isStreaming = false,
    this.selectable = true,
    this.onFileTap,
    this.knownPathSuffixes = const {},
    this.onLinkTap,
    this.useChatLinkHandler = false,
    this.useChatImageBuilder = false,
    this.enableColorCodes = true,
    this.enableLocalhostAutolink = true,
    this.selectionColor,
    this.onSelectionChanged,
    this.onBlockBuilt,
    this.onBlockReused,
    this.shrinkWrap = true,
    this.keepDocumentOnDispose = true,
  });

  final String data;
  final MarkdownDocument? document;
  final String? documentId;
  final int documentOrder;
  final bool isStreaming;
  final bool selectable;
  final FilePathTapCallback? onFileTap;
  final Set<String> knownPathSuffixes;
  final MarkdownLinkTapCallback? onLinkTap;
  final bool useChatLinkHandler;
  final bool useChatImageBuilder;
  final bool enableColorCodes;
  final bool enableLocalhostAutolink;
  final Color? selectionColor;
  final ValueChanged<MarkdownSelection?>? onSelectionChanged;
  final MarkdownBlockBuildCallback? onBlockBuilt;
  final MarkdownBlockBuildCallback? onBlockReused;
  final bool shrinkWrap;
  final bool keepDocumentOnDispose;

  @override
  State<CcpocketMarkdown> createState() => _CcpocketMarkdownState();
}

class _CcpocketMarkdownState extends State<CcpocketMarkdown> {
  late MarkdownParserOptions _parserOptions;
  late GfmMarkdownParser _parser;
  late MarkdownBuilders _builders;
  MarkdownSelectionController? _selectionController;

  @override
  void initState() {
    super.initState();
    _rebuildConfig();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _selectionController = MarkdownSelectionScope.maybeOf(context);
  }

  @override
  void dispose() {
    if (widget.selectable && widget.keepDocumentOnDispose) {
      _trackSelectionDocumentDispose(_selectionController);
    }
    _selectionController = null;
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CcpocketMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    final suffixesChanged =
        !identical(oldWidget.knownPathSuffixes, widget.knownPathSuffixes) &&
        !setEquals(oldWidget.knownPathSuffixes, widget.knownPathSuffixes);
    if (oldWidget.onFileTap != widget.onFileTap ||
        suffixesChanged ||
        oldWidget.onLinkTap != widget.onLinkTap ||
        oldWidget.useChatLinkHandler != widget.useChatLinkHandler ||
        oldWidget.useChatImageBuilder != widget.useChatImageBuilder ||
        oldWidget.enableColorCodes != widget.enableColorCodes ||
        oldWidget.enableLocalhostAutolink != widget.enableLocalhostAutolink) {
      _rebuildConfig();
    }
  }

  void _rebuildConfig() {
    final onFileTap = widget.onFileTap;
    final suffixes = widget.knownPathSuffixes;
    final enableColorCodes = widget.enableColorCodes;

    _parserOptions = _buildCcpocketParserOptions(
      enableLocalhostAutolink: widget.enableLocalhostAutolink,
      enableBareFilePaths: onFileTap != null,
      knownPathSuffixes: suffixes,
    );
    _parser = sharedCcpocketMarkdownParser(_parserOptions);

    final MarkdownLinkTapCallback effectiveOnLinkTap;
    if (widget.onLinkTap != null) {
      effectiveOnLinkTap = widget.onLinkTap!;
    } else if (widget.useChatLinkHandler) {
      effectiveOnLinkTap = (url, title) {
        if (!mounted) return;
        buildChatMarkdownLinkHandler(
          context,
          onFileTap: onFileTap,
          knownPathSuffixes: suffixes,
        )(url, title);
      };
    } else {
      effectiveOnLinkTap = handleMarkdownLink;
    }

    _builders = MarkdownBuilders(
      codeHighlighter: highlightCcpocketCodeBlock,
      codeBlockBuilder: buildCcpocketCodeBlockWithMermaid,
      inlineLatexBuilder: buildCcpocketInlineLatex,
      blockLatexBuilder: buildCcpocketBlockLatex,
      inlineCodeBuilder: (ctx, code, style, codeStyle) =>
          _buildCcpocketInlineCode(
            context: ctx,
            code: code,
            style: style,
            codeStyle: codeStyle,
            onFileTap: onFileTap,
            knownPathSuffixes: suffixes,
            enableColorCodes: enableColorCodes,
          ),
      inlineLinkBuilder: onFileTap != null
          ? (ctx, link, labelSpans, style, onTap) => _buildCcpocketInlineLink(
              ctx,
              link,
              labelSpans,
              style,
              onTap,
              knownPathSuffixes: suffixes,
            )
          : null,
      customInlineBuilder: onFileTap != null
          ? (ctx, inline, style) {
              if (inline.kind == kFilePathInlineKind) {
                final path = inline.data['path'] as String? ?? inline.text;
                return buildCcpocketFilePathSpan(
                  context: ctx,
                  displayText: inline.text,
                  path: path,
                  onTap: onFileTap,
                );
              }
              return TextSpan(text: inline.text, style: style);
            }
          : null,
      // Always set: the package default fetches `http(s)` images while
      // rendering, before the user has chosen to load them.
      imageBuilder: chatMarkdownImageBuilder(
        onFileTap: widget.useChatImageBuilder ? onFileTap : null,
      ),
      onLinkTap: effectiveOnLinkTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final markdownTheme = buildMarkdownTheme(context);
    final effectiveSelectionColor =
        widget.selectionColor ?? markdownTheme.selectionColor;

    return MarkdownView(
      data: widget.data,
      document: widget.document,
      documentId: widget.documentId,
      documentOrder: widget.documentOrder,
      parser: _parser,
      parserOptions: _parserOptions,
      theme: markdownTheme,
      builders: _builders,
      isStreaming: widget.isStreaming,
      selectable: widget.selectable,
      selectionColor: effectiveSelectionColor,
      contextMenuBuilder: ccpocketSelectionContextMenuBuilder,
      handleBuilder: ccpocketSelectionHandleBuilder,
      onSelectionChanged: widget.onSelectionChanged,
      onBlockBuilt: widget.onBlockBuilt,
      onBlockReused: widget.onBlockReused,
      blockWrapper: widget.isStreaming
          ? _wrapStreamingMarkdownBlock
          : _wrapHeavyMarkdownBlock,
      shrinkWrap: widget.shrinkWrap,
      keepDocumentOnDispose: widget.keepDocumentOnDispose,
    );
  }
}

/// Viewport-lazy sliver Markdown widget for single long-document screens
/// (`FilePeekMarkdown`, `PlanDetailSheet`, `AuthHelpScreen`,
/// `ChangelogScreen`).
///
/// Must be placed inside a [CustomScrollView] wrapped in a
/// [CcpocketSelectionScope].
class CcpocketSliverMarkdown extends StatefulWidget {
  const CcpocketSliverMarkdown({
    super.key,
    required this.data,
    this.document,
    this.documentId,
    this.documentOrder = 0,
    this.isStreaming = false,
    this.selectable = true,
    this.onFileTap,
    this.knownPathSuffixes = const {},
    this.onLinkTap,
    this.useChatLinkHandler = false,
    this.useChatImageBuilder = false,
    this.enableColorCodes = true,
    this.enableLocalhostAutolink = true,
    this.selectionColor,
    this.onBlockBuilt,
    this.keepDocumentOnDispose = true,
  });

  final String data;
  final MarkdownDocument? document;
  final String? documentId;
  final int documentOrder;
  final bool isStreaming;
  final bool selectable;
  final FilePathTapCallback? onFileTap;
  final Set<String> knownPathSuffixes;
  final MarkdownLinkTapCallback? onLinkTap;
  final bool useChatLinkHandler;
  final bool useChatImageBuilder;
  final bool enableColorCodes;
  final bool enableLocalhostAutolink;
  final Color? selectionColor;
  final MarkdownBlockBuildCallback? onBlockBuilt;
  final bool keepDocumentOnDispose;

  @override
  State<CcpocketSliverMarkdown> createState() => _CcpocketSliverMarkdownState();
}

class _CcpocketSliverMarkdownState extends State<CcpocketSliverMarkdown> {
  late MarkdownParserOptions _parserOptions;
  late GfmMarkdownParser _parser;
  late MarkdownBuilders _builders;

  @override
  void initState() {
    super.initState();
    _rebuildConfig();
  }

  @override
  void didUpdateWidget(covariant CcpocketSliverMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    final suffixesChanged =
        !identical(oldWidget.knownPathSuffixes, widget.knownPathSuffixes) &&
        !setEquals(oldWidget.knownPathSuffixes, widget.knownPathSuffixes);
    if (oldWidget.onFileTap != widget.onFileTap ||
        suffixesChanged ||
        oldWidget.onLinkTap != widget.onLinkTap ||
        oldWidget.useChatLinkHandler != widget.useChatLinkHandler ||
        oldWidget.useChatImageBuilder != widget.useChatImageBuilder ||
        oldWidget.enableColorCodes != widget.enableColorCodes ||
        oldWidget.enableLocalhostAutolink != widget.enableLocalhostAutolink) {
      _rebuildConfig();
    }
  }

  void _rebuildConfig() {
    final onFileTap = widget.onFileTap;
    final suffixes = widget.knownPathSuffixes;
    final enableColorCodes = widget.enableColorCodes;

    _parserOptions = _buildCcpocketParserOptions(
      enableLocalhostAutolink: widget.enableLocalhostAutolink,
      enableBareFilePaths: onFileTap != null,
      knownPathSuffixes: suffixes,
    );
    _parser = sharedCcpocketMarkdownParser(_parserOptions);

    final MarkdownLinkTapCallback effectiveOnLinkTap;
    if (widget.onLinkTap != null) {
      effectiveOnLinkTap = widget.onLinkTap!;
    } else if (widget.useChatLinkHandler) {
      effectiveOnLinkTap = (url, title) {
        if (!mounted) return;
        buildChatMarkdownLinkHandler(
          context,
          onFileTap: onFileTap,
          knownPathSuffixes: suffixes,
        )(url, title);
      };
    } else {
      effectiveOnLinkTap = handleMarkdownLink;
    }

    _builders = MarkdownBuilders(
      codeHighlighter: highlightCcpocketCodeBlock,
      codeBlockBuilder: buildCcpocketCodeBlockWithMermaid,
      inlineLatexBuilder: buildCcpocketInlineLatex,
      blockLatexBuilder: buildCcpocketBlockLatex,
      inlineCodeBuilder: (ctx, code, style, codeStyle) =>
          _buildCcpocketInlineCode(
            context: ctx,
            code: code,
            style: style,
            codeStyle: codeStyle,
            onFileTap: onFileTap,
            knownPathSuffixes: suffixes,
            enableColorCodes: enableColorCodes,
          ),
      inlineLinkBuilder: onFileTap != null
          ? (ctx, link, labelSpans, style, onTap) => _buildCcpocketInlineLink(
              ctx,
              link,
              labelSpans,
              style,
              onTap,
              knownPathSuffixes: suffixes,
            )
          : null,
      customInlineBuilder: onFileTap != null
          ? (ctx, inline, style) {
              if (inline.kind == kFilePathInlineKind) {
                final path = inline.data['path'] as String? ?? inline.text;
                return buildCcpocketFilePathSpan(
                  context: ctx,
                  displayText: inline.text,
                  path: path,
                  onTap: onFileTap,
                );
              }
              return TextSpan(text: inline.text, style: style);
            }
          : null,
      // Always set: the package default fetches `http(s)` images while
      // rendering, before the user has chosen to load them.
      imageBuilder: chatMarkdownImageBuilder(
        onFileTap: widget.useChatImageBuilder ? onFileTap : null,
      ),
      onLinkTap: effectiveOnLinkTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final markdownTheme = buildMarkdownTheme(context);
    final effectiveSelectionColor =
        widget.selectionColor ?? markdownTheme.selectionColor;

    return SliverMarkdownView(
      data: widget.data,
      document: widget.document,
      documentId: widget.documentId,
      documentOrder: widget.documentOrder,
      parser: _parser,
      parserOptions: _parserOptions,
      theme: markdownTheme,
      builders: _builders,
      isStreaming: widget.isStreaming,
      selectable: widget.selectable,
      selectionColor: effectiveSelectionColor,
      onBlockBuilt: widget.onBlockBuilt,
      keepDocumentOnDispose: widget.keepDocumentOnDispose,
    );
  }
}

/// Sozoro selectable plain-text widget participating in the same
/// [MarkdownSelectionScope] / [MarkdownSelectionController] as
/// [CcpocketMarkdown] (used by `UserBubble` and `AssistantBubble` plain-text
/// mode).
class CcpocketSelectableText extends StatelessWidget {
  const CcpocketSelectableText(
    this.text, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
    this.maxLines,
    this.softWrap = true,
    this.overflow = TextOverflow.clip,
    this.documentId,
    this.documentOrder = 0,
    this.selectable = true,
    this.selectionColor,
    this.onSelectionChanged,
    this.keepDocumentOnDispose = true,
  });

  final String text;
  final TextStyle? style;
  final TextAlign textAlign;
  final int? maxLines;
  final bool softWrap;
  final TextOverflow overflow;
  final String? documentId;
  final int documentOrder;
  final bool selectable;
  final Color? selectionColor;
  final ValueChanged<MarkdownSelection?>? onSelectionChanged;
  final bool keepDocumentOnDispose;

  static Widget _plainTextContextMenuBuilder(
    BuildContext context,
    MarkdownSelectionScopeState state,
  ) {
    return ccpocketSelectionContextMenuBuilder(
      context,
      state,
      showCopyAsMarkdown: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final highlightColor =
        selectionColor ?? ccpocketSelectionHighlightColor(context);
    return SelectablePlainText(
      text,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      softWrap: softWrap,
      overflow: overflow,
      documentId: documentId,
      documentOrder: documentOrder,
      selectable: selectable,
      selectionColor: highlightColor,
      contextMenuBuilder: _plainTextContextMenuBuilder,
      handleBuilder: ccpocketSelectionHandleBuilder,
      onSelectionChanged: onSelectionChanged,
      keepDocumentOnDispose: keepDocumentOnDispose,
    );
  }
}

/// Styled command-text variant for `UserBubble`'s `/command args` display,
/// participating in the same [MarkdownSelectionScope] engine.
///
/// Caches [MarkdownDocument] and [MarkdownBuilders] in state so parent rebuilds
/// keep `MarkdownView`'s block widget cache valid.
class CcpocketSelectableCommandText extends StatefulWidget {
  const CcpocketSelectableCommandText({
    super.key,
    required this.commandName,
    this.args,
    required this.textColor,
    this.documentId,
    this.documentOrder = 0,
    this.selectionColor,
    this.onSelectionChanged,
    this.keepDocumentOnDispose = true,
  });

  final String commandName;
  final String? args;
  final Color textColor;
  final String? documentId;
  final int documentOrder;
  final Color? selectionColor;
  final ValueChanged<MarkdownSelection?>? onSelectionChanged;
  final bool keepDocumentOnDispose;

  static const _commandInlineKind = 'userCommand';

  static Widget _plainTextContextMenuBuilder(
    BuildContext context,
    MarkdownSelectionScopeState state,
  ) {
    return ccpocketSelectionContextMenuBuilder(
      context,
      state,
      showCopyAsMarkdown: false,
    );
  }

  @override
  State<CcpocketSelectableCommandText> createState() =>
      _CcpocketSelectableCommandTextState();
}

class _CcpocketSelectableCommandTextState
    extends State<CcpocketSelectableCommandText> {
  late MarkdownDocument _document;
  late MarkdownBuilders _builders;
  MarkdownSelectionController? _selectionController;

  @override
  void initState() {
    super.initState();
    _rebuildDocument();
    _rebuildBuilders();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _selectionController = MarkdownSelectionScope.maybeOf(context);
  }

  @override
  void didUpdateWidget(covariant CcpocketSelectableCommandText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.commandName != widget.commandName ||
        oldWidget.args != widget.args) {
      _rebuildDocument();
    }
    if (oldWidget.textColor != widget.textColor) {
      _rebuildBuilders();
    }
  }

  @override
  void dispose() {
    if (widget.keepDocumentOnDispose) {
      _trackSelectionDocumentDispose(_selectionController);
    }
    _selectionController = null;
    super.dispose();
  }

  void _rebuildDocument() {
    final args = widget.args;
    final hasArgs = args != null && args.isNotEmpty;
    final fullText = hasArgs
        ? '${widget.commandName} $args'
        : widget.commandName;
    _document = MarkdownDocument(
      blocks: [
        ParagraphBlock(
          inlines: [
            CustomInline(
              kind: CcpocketSelectableCommandText._commandInlineKind,
              text: widget.commandName,
            ),
            if (hasArgs) TextInline(' $args'),
          ],
        ),
      ],
      source: fullText,
    );
  }

  void _rebuildBuilders() {
    final color = widget.textColor;
    _builders = MarkdownBuilders(
      customInlineBuilder: (ctx, inline, style) {
        if (inline.kind == CcpocketSelectableCommandText._commandInlineKind) {
          return TextSpan(
            text: inline.text,
            style: style.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
              fontFamily: 'monospace',
            ),
          );
        }
        return TextSpan(text: inline.text, style: style);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = (DefaultTextStyle.of(
      context,
    ).style).copyWith(color: widget.textColor);
    final highlightColor =
        widget.selectionColor ?? ccpocketSelectionHighlightColor(context);

    return MarkdownView(
      document: _document,
      documentId: widget.documentId,
      documentOrder: widget.documentOrder,
      theme: MarkdownThemeData(
        bodyStyle: baseStyle,
        selectionColor: highlightColor,
      ),
      builders: _builders,
      selectionColor: highlightColor,
      contextMenuBuilder:
          CcpocketSelectableCommandText._plainTextContextMenuBuilder,
      handleBuilder: ccpocketSelectionHandleBuilder,
      onSelectionChanged: widget.onSelectionChanged,
      keepDocumentOnDispose: widget.keepDocumentOnDispose,
    );
  }
}
