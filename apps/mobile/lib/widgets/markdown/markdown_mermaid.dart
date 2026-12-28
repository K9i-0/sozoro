import 'dart:collection';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:markdown_kit/markdown_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../theme/code_text_style.dart';
import '../../theme/markdown_style.dart';
import '../zoomable_image_viewer.dart';
import 'mermaid_renderer.dart';

/// Draws ` ```mermaid ` code blocks as diagrams with pele_dart and flutter_svg.
///
/// Only a finished block is drawn: an unclosed one is still streaming and would
/// flicker between errors and half a diagram. Whatever cannot be drawn stays an
/// ordinary code block, so if pele_dart ever stops building, wire
/// `buildCcpocketCodeBlock` back into `ccpocket_markdown.dart`, delete this file
/// with the `mermaid_renderer*` files and tests, and remove the dependency.

/// Tallest a diagram is drawn in the chat, as a share of the window height.
const double _maxHeightFactor = 0.7;
const int _maxCachedDrawings = 50;
const int _maxRememberedSources = 200;

/// Layout results including failures (`null`), most recently used last.
final LinkedHashMap<(String, MermaidStyle), MermaidDrawing?> _drawings =
    LinkedHashMap<(String, MermaidStyle), MermaidDrawing?>();

/// Sources the user switched to code. Kept outside the widget because the chat
/// list disposes blocks that scroll out of view.
final LinkedHashSet<String> _shownAsCode = LinkedHashSet<String>();

@visibleForTesting
int mermaidRenderCountForTesting = 0;

@visibleForTesting
void resetMermaidForTesting() {
  _drawings.clear();
  _shownAsCode.clear();
  mermaidRenderCountForTesting = 0;
}

MermaidDrawing? _draw(String source, MermaidStyle style) {
  final key = (source, style);
  final MermaidDrawing? drawing;
  if (_drawings.containsKey(key)) {
    drawing = _drawings.remove(key);
  } else {
    mermaidRenderCountForTesting++;
    drawing = renderMermaid(source, style);
  }
  _drawings[key] = drawing;
  if (_drawings.length > _maxCachedDrawings) {
    _drawings.remove(_drawings.keys.first);
  }
  return drawing;
}

MermaidStyle _styleOf(BuildContext context, double maxWidth) {
  final theme = Theme.of(context);
  return (
    dark: theme.brightness == Brightness.dark,
    background: Color.alphaBlend(
      theme.extension<AppColors>()!.codeBackground,
      theme.colorScheme.surface,
    ),
    foreground: theme.colorScheme.onSurface,
    fontFamily: theme.textTheme.bodyMedium?.fontFamily ?? 'Helvetica',
    monoFontFamily: codeTextSettingsOf(context).style().fontFamily ?? 'Menlo',
    maxWidth: maxWidth.floorToDouble(),
  );
}

/// `MarkdownBuilders.codeBlockBuilder` for chat Markdown: Mermaid diagrams, and
/// [buildCcpocketCodeBlock] for every other code block.
Widget buildCcpocketCodeBlockWithMermaid(
  BuildContext context,
  CodeBlock block,
  Widget codeContent,
  MarkdownThemeData markdownTheme,
) {
  if (!block.closed ||
      block.language?.toLowerCase() != 'mermaid' ||
      block.code.trim().isEmpty) {
    return buildCcpocketCodeBlock(context, block, codeContent, markdownTheme);
  }
  return _MermaidBlock(
    block: block,
    codeContent: codeContent,
    markdownTheme: markdownTheme,
  );
}

class _MermaidBlock extends StatefulWidget {
  const _MermaidBlock({
    required this.block,
    required this.codeContent,
    required this.markdownTheme,
  });

  final CodeBlock block;
  final Widget codeContent;
  final MarkdownThemeData markdownTheme;

  @override
  State<_MermaidBlock> createState() => _MermaidBlockState();
}

class _MermaidBlockState extends State<_MermaidBlock> {
  static const double _padding = 8;

  String get _source => widget.block.code;

  void _toggleCode() {
    setState(() {
      if (_shownAsCode.remove(_source)) return;
      _shownAsCode.add(_source);
      if (_shownAsCode.length > _maxRememberedSources) {
        _shownAsCode.remove(_shownAsCode.first);
      }
    });
  }

  void _openFullscreen() {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => MermaidFullscreenPage(source: _source),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final drawing = constraints.hasBoundedWidth
            // The frame has a 1px border on each side.
            ? _draw(
                _source,
                _styleOf(context, constraints.maxWidth - 2 * _padding - 2),
              )
            : null;
        if (drawing == null) {
          return buildCcpocketCodeBlock(
            context,
            widget.block,
            widget.codeContent,
            widget.markdownTheme,
          );
        }
        final l = AppLocalizations.of(context);
        final showCode = _shownAsCode.contains(_source);
        final toggle = CodeBlockToolbarButton(
          key: const ValueKey('mermaid_toggle_button'),
          tooltip: showCode
              ? l.filePreviewShowPreview
              : l.filePreviewShowSource,
          icon: showCode ? Icons.account_tree_outlined : Icons.code,
          onPressed: _toggleCode,
        );
        if (showCode) {
          return buildCcpocketCodeBlock(
            context,
            widget.block,
            widget.codeContent,
            widget.markdownTheme,
            actions: [toggle],
          );
        }
        return CcpocketCodeBlockFrame(
          language: 'mermaid',
          source: _source.trimRight(),
          actions: [
            toggle,
            CodeBlockToolbarButton(
              key: const ValueKey('mermaid_fullscreen_button'),
              tooltip: l.filePreviewFullscreen,
              icon: Icons.open_in_full,
              onPressed: _openFullscreen,
            ),
          ],
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _openFullscreen,
            child: Padding(
              padding: const EdgeInsets.all(_padding),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight:
                        MediaQuery.sizeOf(context).height * _maxHeightFactor,
                  ),
                  child: _MermaidPicture(drawing: drawing),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The diagram at its natural size, scaled down when there is less room.
class _MermaidPicture extends StatelessWidget {
  const _MermaidPicture({required this.drawing});

  final MermaidDrawing drawing;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SvgPicture.string(
        drawing.svg,
        key: const ValueKey('mermaid_diagram'),
        width: drawing.size.width,
        height: drawing.size.height,
        semanticsLabel: AppLocalizations.of(context).mermaidDiagram,
      ),
    );
  }
}

/// One diagram on its own page, with pinch and double-tap zoom.
@visibleForTesting
class MermaidFullscreenPage extends StatelessWidget {
  const MermaidFullscreenPage({super.key, required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: _styleOf(context, 0).background,
      appBar: AppBar(
        title: Text(l.mermaidDiagram),
        actions: [
          IconButton(
            key: const ValueKey('mermaid_copy_button'),
            tooltip: l.copy,
            icon: const Icon(Icons.content_copy_rounded),
            onPressed: () => copyCodeBlock(context, source.trimRight()),
          ),
        ],
      ),
      body: SafeArea(
        // A zoomed diagram runs to the bottom edge of the screen.
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final drawing = _draw(
              source,
              _styleOf(context, constraints.maxWidth),
            );
            if (drawing == null) return const SizedBox.shrink();
            return ZoomableImageViewer(
              minScale: 1,
              child: _MermaidPicture(drawing: drawing),
            );
          },
        ),
      ),
    );
  }
}
