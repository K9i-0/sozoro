import 'dart:ui' as ui;

import 'package:pele_dart/pele_dart.dart';

import '../../core/logger.dart';
import 'mermaid_renderer_types.dart';

const double _fontSize = 14;
const double _padding = 8;

/// Layout runs synchronously while the chat builds, so sources that could take
/// long enough to drop frames stay as code.
const int _maxSourceChars = 20000;
const int _maxEdges = 500;

/// Lays out [source], or returns `null` when it cannot be drawn: a syntax
/// error, an unsupported diagram type, or a diagram over the size limits.
MermaidDrawing? renderMermaid(String source, MermaidStyle style) {
  try {
    final base = style.dark ? PelePalette.dark : PelePalette.light;
    final result = render(
      source,
      RenderOptions(
        measurer: _FlutterTextMeasurer(
          fontFamily: style.fontFamily,
          monoFontFamily: style.monoFontFamily,
        ),
        fontSize: _fontSize,
        padding: _padding,
        maxWidth: style.maxWidth,
        limit: _maxSourceChars,
        maxEdges: _maxEdges,
        // Nothing in a diagram may load a remote image, and links inside a
        // static picture cannot be tapped.
        images: false,
        links: false,
        palette: PelePalette(
          bg: _hex(style.background),
          fg: _hex(style.foreground),
          surfaceAlt: base.surfaceAlt,
          critical: base.critical,
          colors: base.colors,
          fontFamily: style.fontFamily,
          monoFontFamily: style.monoFontFamily,
        ),
      ),
    );
    // A header without a body is valid Mermaid but draws an empty picture.
    const empty = _padding * 2 + 1;
    if (result.width <= empty || result.height <= empty) return null;
    return (
      svg: result.svg,
      size: ui.Size(result.width.toDouble(), result.height.toDouble()),
    );
  } on PeleError catch (error) {
    logger.info('[markdown] Mermaid not drawn: ${error.code}');
    return null;
  } on Object catch (error, stackTrace) {
    logger.warning('[markdown] Mermaid renderer failed', error, stackTrace);
    return null;
  }
}

String _hex(ui.Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// Measures labels with the engine that paints them. The package's built-in
/// width table assumes Helvetica, so boxes would not fit other fonts.
class _FlutterTextMeasurer implements TextMeasurer {
  _FlutterTextMeasurer({
    required this.fontFamily,
    required this.monoFontFamily,
  });

  final String fontFamily;
  final String monoFontFamily;
  final Map<(String, double, int), double> _widths = {};

  @override
  double width(String text, double size, [int style = 0]) {
    if (text.isEmpty) return 0;
    return _widths[(text, size, style)] ??= _measure(text, size, style);
  }

  double _measure(String text, double size, int style) {
    final small = style & (Style.sub | Style.sup) != 0;
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle())
      ..pushStyle(
        ui.TextStyle(
          fontFamily: style & Style.mono != 0 ? monoFontFamily : fontFamily,
          fontSize: small ? size / 1.2 : size,
          fontWeight: style & Style.bold != 0
              ? ui.FontWeight.bold
              : ui.FontWeight.normal,
          fontStyle: style & Style.italic != 0
              ? ui.FontStyle.italic
              : ui.FontStyle.normal,
        ),
      )
      ..addText(text);
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    final width = paragraph.maxIntrinsicWidth;
    paragraph.dispose();
    return width;
  }
}
