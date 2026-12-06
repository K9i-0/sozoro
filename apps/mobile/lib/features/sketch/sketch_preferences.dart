import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widgets/sketch_toolbar.dart';

/// Persisted drawing defaults for [SketchScreen] so users keep their preferred
/// tool, color, and stroke width across sessions.
class SketchPreferences {
  const SketchPreferences({
    this.tool = defaultTool,
    this.color = defaultColor,
    this.strokeWidth = defaultStrokeWidth,
  });

  static const defaultTool = SketchTool.pen;
  static const defaultColor = Colors.black;
  static const defaultStrokeWidth = 6.0;

  static const _toolKey = 'sketch_last_tool';
  static const _colorKey = 'sketch_last_color';
  static const _strokeWidthKey = 'sketch_last_stroke_width';

  /// Drawing tools remembered between sketch sessions. Non-drawing tools
  /// (select, eraser, text) are excluded so reopening always starts ready to
  /// draw.
  static const Set<SketchTool> persistableTools = {
    SketchTool.pen,
    SketchTool.arrow,
    SketchTool.rectangle,
    SketchTool.ellipse,
  };

  final SketchTool tool;
  final Color color;
  final double strokeWidth;

  static SketchPreferences read(SharedPreferences prefs) {
    final savedToolName = prefs.getString(_toolKey);
    final tool = persistableTools.firstWhere(
      (candidate) => candidate.name == savedToolName,
      orElse: () => defaultTool,
    );

    final savedColor = prefs.getInt(_colorKey);
    final color = SketchColorPalette.colors.firstWhere(
      (candidate) => candidate.toARGB32() == savedColor,
      orElse: () => defaultColor,
    );

    final savedStrokeWidth = prefs.getDouble(_strokeWidthKey);
    final strokeWidth =
        savedStrokeWidth != null &&
            savedStrokeWidth.isFinite &&
            savedStrokeWidth >= SketchToolbar.minStrokeWidth &&
            savedStrokeWidth <= SketchToolbar.maxStrokeWidth
        ? savedStrokeWidth
        : defaultStrokeWidth;

    return SketchPreferences(
      tool: tool,
      color: color,
      strokeWidth: strokeWidth,
    );
  }

  static Future<SketchPreferences> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return read(prefs);
    } catch (_) {
      return const SketchPreferences();
    }
  }

  static Future<void> saveTool(SketchTool tool) async {
    if (!persistableTools.contains(tool)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_toolKey, tool.name);
    } catch (_) {
      // Ignore persistence errors (e.g. unmocked test environments).
    }
  }

  static Future<void> saveColor(Color color) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_colorKey, color.toARGB32());
    } catch (_) {
      // Ignore persistence errors (e.g. unmocked test environments).
    }
  }

  static Future<void> saveStrokeWidth(double width) async {
    if (!width.isFinite ||
        width < SketchToolbar.minStrokeWidth ||
        width > SketchToolbar.maxStrokeWidth) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_strokeWidthKey, width);
    } catch (_) {
      // Ignore persistence errors (e.g. unmocked test environments).
    }
  }
}
