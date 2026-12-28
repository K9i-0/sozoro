import 'package:flutter/painting.dart';

/// A diagram laid out as a static SVG, with its natural size.
typedef MermaidDrawing = ({String svg, Size size});

/// Everything besides the source that changes how a diagram is drawn.
typedef MermaidStyle = ({
  bool dark,
  Color background,
  Color foreground,
  String fontFamily,
  String monoFontFamily,

  /// Width the diagram should try to fit. Wide horizontal flowcharts are
  /// turned vertical when this is narrow.
  double maxWidth,
});
