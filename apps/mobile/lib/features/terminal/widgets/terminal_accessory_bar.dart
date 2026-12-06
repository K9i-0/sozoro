import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart' hide TerminalState;

import '../../../l10n/app_localizations.dart';
import '../state/terminal_state.dart';

/// 1-row horizontally scrollable mobile extra-keys bar positioned above the
/// on-screen keyboard.
///
/// Key widgets disable focus acquisition so tapping modifiers or arrows does
/// not dismiss the software keyboard attached to the terminal.
class TerminalAccessoryBar extends StatelessWidget {
  final TerminalModifierMode ctrlMode;
  final TerminalModifierMode altMode;
  final VoidCallback onToggleCtrl;
  final VoidCallback onToggleAlt;
  final ValueChanged<TerminalKey> onVirtualKey;
  final ValueChanged<String> onRawText;
  final ValueChanged<String> onControlChar;
  final VoidCallback onPaste;
  final VoidCallback onHideKeyboard;

  const TerminalAccessoryBar({
    super.key,
    required this.ctrlMode,
    required this.altMode,
    required this.onToggleCtrl,
    required this.onToggleAlt,
    required this.onVirtualKey,
    required this.onRawText,
    required this.onControlChar,
    required this.onPaste,
    required this.onHideKeyboard,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: DecoratedBox(
        key: const ValueKey('terminal_accessory_bar'),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          border: Border(
            top: BorderSide(color: colorScheme.outlineVariant, width: 1),
          ),
        ),
        child: SizedBox(
          height: 42,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_esc_button'),
                  label: 'Esc',
                  onTap: () => onVirtualKey(TerminalKey.escape),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_tab_button'),
                  label: 'Tab',
                  onTap: () => onVirtualKey(TerminalKey.tab),
                ),
                _AccessoryModifierButton(
                  key: const ValueKey('terminal_key_ctrl_toggle'),
                  label: 'Ctrl',
                  mode: ctrlMode,
                  onTap: onToggleCtrl,
                ),
                _AccessoryModifierButton(
                  key: const ValueKey('terminal_key_alt_toggle'),
                  label: 'Alt',
                  mode: altMode,
                  onTap: onToggleAlt,
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_ctrl_c_button'),
                  label: '^C',
                  onTap: () => onControlChar('c'),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_ctrl_d_button'),
                  label: '^D',
                  onTap: () => onControlChar('d'),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_up_button'),
                  label: '↑',
                  onTap: () => onVirtualKey(TerminalKey.arrowUp),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_down_button'),
                  label: '↓',
                  onTap: () => onVirtualKey(TerminalKey.arrowDown),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_left_button'),
                  label: '←',
                  onTap: () => onVirtualKey(TerminalKey.arrowLeft),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_right_button'),
                  label: '→',
                  onTap: () => onVirtualKey(TerminalKey.arrowRight),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_pipe_button'),
                  label: '|',
                  onTap: () => onRawText('|'),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_dash_button'),
                  label: '-',
                  onTap: () => onRawText('-'),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_slash_button'),
                  label: '/',
                  onTap: () => onRawText('/'),
                ),
                _AccessoryKeyButton(
                  key: const ValueKey('terminal_key_tilde_button'),
                  label: '~',
                  onTap: () => onRawText('~'),
                ),
                _AccessoryIconButton(
                  key: const ValueKey('terminal_key_paste_button'),
                  icon: Icons.content_paste_rounded,
                  tooltip: l.terminalPaste,
                  onTap: onPaste,
                ),
                _AccessoryIconButton(
                  key: const ValueKey('terminal_key_hide_keyboard_button'),
                  icon: Icons.keyboard_hide_rounded,
                  tooltip: l.terminalHideKeyboard,
                  onTap: onHideKeyboard,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AccessoryKeyButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _AccessoryKeyButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Material(
        color: colorScheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: colorScheme.outlineVariant, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 36, minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AccessoryModifierButton extends StatelessWidget {
  final String label;
  final TerminalModifierMode mode;
  final VoidCallback onTap;

  const _AccessoryModifierButton({
    super.key,
    required this.label,
    required this.mode,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final (background, foreground, borderColor) = switch (mode) {
      TerminalModifierMode.off => (
        colorScheme.surfaceContainerHigh,
        colorScheme.onSurface,
        colorScheme.outlineVariant,
      ),
      TerminalModifierMode.armed => (
        colorScheme.primaryContainer,
        colorScheme.onPrimaryContainer,
        colorScheme.primary,
      ),
      TerminalModifierMode.locked => (
        colorScheme.primary,
        colorScheme.onPrimary,
        colorScheme.primary,
      ),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Semantics(
        button: true,
        enabled: true,
        toggled: mode != TerminalModifierMode.off,
        label: label,
        onTap: onTap,
        child: Material(
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: BorderSide(color: borderColor, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            excludeFromSemantics: true,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 42, minHeight: 32),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                        color: foreground,
                      ),
                    ),
                    if (mode == TerminalModifierMode.locked) ...[
                      const SizedBox(width: 3),
                      Icon(Icons.lock, size: 11, color: foreground),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AccessoryIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _AccessoryIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: colorScheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: BorderSide(color: colorScheme.outlineVariant, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 36, minHeight: 32),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Center(
                  child: Icon(icon, size: 17, color: colorScheme.onSurface),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
