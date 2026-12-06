import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart' hide TerminalState;

import '../../../l10n/app_localizations.dart';
import '../../../theme/code_text_style.dart';
import '../../../widgets/app_toast.dart';

const _kTerminalFontFallbacks = <String>[
  'SF Mono',
  'Menlo',
  'Monaco',
  'JetBrains Mono',
  'Fira Code',
  'Cascadia Mono',
  'Consolas',
  'Noto Sans Mono CJK JP',
  'Noto Sans Mono CJK SC',
  'Noto Sans Mono CJK KR',
  'Apple Color Emoji',
  'Noto Color Emoji',
  'monospace',
];

const _kDarkTerminalTheme = TerminalTheme(
  cursor: Color(0xFFF97316),
  selection: Color(0x55F97316),
  foreground: Color(0xFFF4F4F5),
  background: Color(0xFF0A0A0A),
  black: Color(0xFF18181B),
  red: Color(0xFFF87171),
  green: Color(0xFF4ADE80),
  yellow: Color(0xFFFACC15),
  blue: Color(0xFF60A5FA),
  magenta: Color(0xFFC084FC),
  cyan: Color(0xFF2DD4BF),
  white: Color(0xFFE4E4E7),
  brightBlack: Color(0xFF71717A),
  brightRed: Color(0xFFFCA5A5),
  brightGreen: Color(0xFF86EFAC),
  brightYellow: Color(0xFFFDE047),
  brightBlue: Color(0xFF93C5FD),
  brightMagenta: Color(0xFFD8B4FE),
  brightCyan: Color(0xFF5EEAD4),
  brightWhite: Color(0xFFFFFFFF),
  searchHitBackground: Color(0x66FACC15),
  searchHitBackgroundCurrent: Color(0xAAF97316),
  searchHitForeground: Color(0xFF0A0A0A),
);

const _kLightTerminalTheme = TerminalTheme(
  cursor: Color(0xFFD4450A),
  selection: Color(0x44D4450A),
  foreground: Color(0xFF18181B),
  background: Color(0xFFFAFAFA),
  black: Color(0xFF18181B),
  red: Color(0xFFDC2626),
  green: Color(0xFF16A34A),
  yellow: Color(0xFFCA8A04),
  blue: Color(0xFF2563EB),
  magenta: Color(0xFF9333EA),
  cyan: Color(0xFF0D9488),
  white: Color(0xFF52525B),
  brightBlack: Color(0xFF71717A),
  brightRed: Color(0xFFEF4444),
  brightGreen: Color(0xFF22C55E),
  brightYellow: Color(0xFFEAB308),
  brightBlue: Color(0xFF3B82F6),
  brightMagenta: Color(0xFFA855F7),
  brightCyan: Color(0xFF14B8A6),
  brightWhite: Color(0xFF09090B),
  searchHitBackground: Color(0x55FACC15),
  searchHitBackgroundCurrent: Color(0x88D4450A),
  searchHitForeground: Color(0xFFFFFFFF),
);

enum _TerminalContextAction { copy, paste, clear }

/// Wraps [TerminalView] with Sozoro dark/light themes, monospace typography,
/// focus tracking, copy/paste handling, and mobile IME delete detection.
class TerminalViewPane extends StatefulWidget {
  final Terminal terminal;
  final FocusNode? focusNode;
  final TerminalController? controller;
  final ValueChanged<bool>? onFocusChanged;
  final bool autofocus;
  final bool readOnly;

  const TerminalViewPane({
    super.key,
    required this.terminal,
    this.focusNode,
    this.controller,
    this.onFocusChanged,
    this.autofocus = false,
    this.readOnly = false,
  });

  @override
  State<TerminalViewPane> createState() => _TerminalViewPaneState();
}

class _TerminalViewPaneState extends State<TerminalViewPane> {
  late FocusNode _focusNode;
  late TerminalController _controller;
  bool _lastReportedFocus = false;

  @override
  void initState() {
    super.initState();
    _focusNode = widget.focusNode ?? FocusNode();
    _focusNode.addListener(_handleFocusChange);
    _controller = widget.controller ?? TerminalController();
    _lastReportedFocus = _focusNode.hasFocus;
  }

  @override
  void didUpdateWidget(TerminalViewPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      _focusNode.removeListener(_handleFocusChange);
      if (oldWidget.focusNode == null) {
        _focusNode.dispose();
      }
      _focusNode = widget.focusNode ?? FocusNode();
      _focusNode.addListener(_handleFocusChange);
      _handleFocusChange();
    }
    if (!identical(oldWidget.terminal, widget.terminal)) {
      // A selection is a range in the previous terminal's buffer.
      _controller.clearSelection();
    }
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller == null) {
        _controller.dispose();
      }
      _controller = widget.controller ?? TerminalController();
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    if (_lastReportedFocus) {
      _lastReportedFocus = false;
      widget.onFocusChanged?.call(false);
    }
    if (widget.focusNode == null) {
      _focusNode.dispose();
    }
    if (widget.controller == null) {
      _controller.dispose();
    }
    super.dispose();
  }

  void _handleFocusChange() {
    final hasFocus = _focusNode.hasFocus;
    if (hasFocus == _lastReportedFocus) return;
    _lastReportedFocus = hasFocus;
    widget.onFocusChanged?.call(hasFocus);
  }

  Future<void> _handleCopy(String text) async {
    final toast = AppToast.maybeOf(context);
    final copied = AppLocalizations.of(context).copied;
    await Clipboard.setData(ClipboardData(text: text));
    toast
      ?..hide()
      ..show(copied);
  }

  Future<void> _copySelection() async {
    final selection = _controller.selectionFor(widget.terminal.buffer);
    if (selection == null) return;
    await _handleCopy(widget.terminal.buffer.getText(selection, true));
    _controller.clearSelection();
  }

  Future<void> _handlePaste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    widget.terminal.paste(text);
  }

  Future<void> _showContextMenu(TapUpDetails details) async {
    final overlay =
        Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final l = AppLocalizations.of(context);
    final selection = _controller.selectionFor(widget.terminal.buffer);
    final hasSelection = selection != null;

    final action = await showMenu<_TerminalContextAction>(
      context: context,
      position: RelativeRect.fromRect(
        details.globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        if (hasSelection)
          PopupMenuItem(
            value: _TerminalContextAction.copy,
            child: Text(l.copy),
          ),
        PopupMenuItem(
          value: _TerminalContextAction.paste,
          child: Text(l.terminalPaste),
        ),
        PopupMenuItem(
          value: _TerminalContextAction.clear,
          child: Text(l.terminalClear),
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _TerminalContextAction.copy:
        await _copySelection();
      case _TerminalContextAction.paste:
        await _handlePaste();
      case _TerminalContextAction.clear:
        widget.terminal.buffer.clear();
        widget.terminal.buffer.setCursor(0, 0);
        // Ctrl+L: the program redraws at the top, so the local screen and
        // the remote one agree on where the cursor is.
        widget.terminal.onOutput?.call('\x0c');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final terminalTheme = isDark ? _kDarkTerminalTheme : _kLightTerminalTheme;
    final codeSettings = codeTextSettingsOf(context);
    final platform = theme.platform;
    final isMobile =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;

    final fontFamily = codeSettings.family.fontFamily;
    final fallbacks = fontFamily.isEmpty
        ? _kTerminalFontFallbacks
        : [fontFamily, ..._kTerminalFontFallbacks];

    final terminalStyle = TerminalStyle(
      fontFamily: fontFamily.isEmpty ? 'monospace' : fontFamily,
      fontFamilyFallback: fallbacks,
      fontSize: codeSettings.fontSize.clamp(11.0, 18.0),
      height: 1.25,
    );

    return ColoredBox(
      key: const ValueKey('terminal_view_pane'),
      color: terminalTheme.background,
      child: Stack(
        children: [
          Positioned.fill(
            child: TerminalView(
              widget.terminal,
              controller: _controller,
              focusNode: _focusNode,
              autofocus: widget.autofocus,
              readOnly: widget.readOnly,
              theme: terminalTheme,
              textStyle: terminalStyle,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              keyboardAppearance: theme.brightness,
              deleteDetection: isMobile,
              onCopy: _handleCopy,
              onPaste: _handlePaste,
              onSecondaryTapUp: (details, _) =>
                  unawaited(_showContextMenu(details)),
            ),
          ),
          // Touch has no right click or ⌘C; offer Copy while text is selected.
          // Bottom right: the rows there are the last to fill up, and the
          // right end of the prompt row is usually empty.
          if (isMobile)
            Positioned(
              bottom: 8,
              right: 8,
              child: ListenableBuilder(
                listenable: _controller,
                builder: (context, _) {
                  if (_controller.selection == null) {
                    return const SizedBox.shrink();
                  }
                  return FilledButton.tonalIcon(
                    key: const ValueKey('terminal_copy_selection_button'),
                    onPressed: () => unawaited(_copySelection()),
                    icon: const Icon(Icons.copy, size: 16),
                    label: Text(AppLocalizations.of(context).copy),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
