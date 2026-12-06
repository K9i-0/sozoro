import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart' hide TerminalState;

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/workspace_pane_chrome.dart';
import 'state/terminal_cubit.dart';
import 'state/terminal_state.dart';
import 'widgets/terminal_accessory_bar.dart';
import 'widgets/terminal_error_view.dart';
import 'widgets/terminal_tab_bar.dart';
import 'widgets/terminal_view_pane.dart';

const _kNarrowAccessoryThreshold = 600.0;

/// Interactive remote terminal connected to a Bridge PTY session.
///
/// Renders as a compact embedded pane (no full [AppBar]) in the desktop
/// workspace bottom slot, or as a full-screen [Scaffold] on compact/mobile
/// viewports.
class TerminalScreen extends StatefulWidget {
  const TerminalScreen({
    super.key,
    this.projectPath,
    this.sessionId,
    this.embedded = false,
    this.onClose,
    this.onFocusChanged,
  });

  final String? projectPath;
  final String? sessionId;
  final bool embedded;
  final VoidCallback? onClose;
  final ValueChanged<bool>? onFocusChanged;

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  late final TerminalCubit _cubit;
  late final FocusNode _focusNode;
  late final TerminalController _terminalController;
  StreamSubscription<TerminalOpenFailure>? _openFailureSub;
  bool _ownsCubit = false;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode();
    _terminalController = TerminalController();
    final provided = _maybeProvidedCubit(context);
    if (provided != null) {
      _cubit = provided;
    } else {
      final bridge = context.read<BridgeService>();
      _cubit = TerminalCubit.fromBridge(
        bridge,
        projectPath: widget.projectPath,
        sessionId: widget.sessionId,
      );
      _ownsCubit = true;
      _cubit.loadOrOpen();
    }
    _openFailureSub = _cubit.openFailures.listen(_showOpenFailure);
  }

  void _showOpenFailure(TerminalOpenFailure failure) {
    if (!mounted) return;
    AppToast.maybeOf(context)
      ?..hide()
      ..show(terminalFailureTitle(AppLocalizations.of(context), failure.kind));
  }

  void _handleFocusChanged(bool hasFocus) {
    // Using this client again: take the shared PTY back to this size.
    if (hasFocus) _cubit.reassertActiveSize();
    widget.onFocusChanged?.call(hasFocus);
  }

  static TerminalCubit? _maybeProvidedCubit(BuildContext context) {
    try {
      return BlocProvider.of<TerminalCubit>(context);
    } catch (_) {
      // flutter_bloc reports a missing provider as a FlutterError.
      return null;
    }
  }

  @override
  void didUpdateWidget(TerminalScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectPath != widget.projectPath ||
        oldWidget.sessionId != widget.sessionId) {
      _cubit.updateContext(
        projectPath: widget.projectPath,
        sessionId: widget.sessionId,
      );
    }
  }

  @override
  void dispose() {
    unawaited(_openFailureSub?.cancel());
    _focusNode.dispose();
    _terminalController.dispose();
    if (_ownsCubit) {
      unawaited(_cubit.close());
    }
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    final terminal = _cubit.activeTerminal;
    if (terminal != null) {
      terminal.paste(text);
    } else {
      _cubit.sendRawText(text);
    }
  }

  void _hideKeyboard() {
    _focusNode.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider<TerminalCubit>.value(
      value: _cubit,
      child: BlocBuilder<TerminalCubit, TerminalState>(
        builder: (context, state) {
          final activeTerminal = _cubit.activeTerminal;
          final activeSummary = _cubit.activeSummary;
          final platform = Theme.of(context).platform;
          final isTouchPlatform =
              platform == TargetPlatform.iOS ||
              platform == TargetPlatform.android;
          final isNarrow =
              MediaQuery.sizeOf(context).width < _kNarrowAccessoryThreshold;
          final showAccessoryBar =
              (isTouchPlatform || isNarrow) &&
              activeTerminal != null &&
              (state.failureKind == null ||
                  state.failureKind == TerminalFailureKind.disconnected);

          final content = _TerminalScreenContent(
            state: state,
            activeTerminal: activeTerminal,
            activeExited: activeSummary?.exited ?? false,
            embedded: widget.embedded,
            showAccessoryBar: showAccessoryBar,
            focusNode: _focusNode,
            terminalController: _terminalController,
            onClose: widget.onClose,
            onFocusChanged: _handleFocusChanged,
            onSelectTab: _cubit.selectTerminal,
            onCloseTab: _cubit.closeTerminal,
            onNewTab: _cubit.openNewTerminal,
            onRestart: _cubit.restartActiveTerminal,
            onRetry: _cubit.loadOrOpen,
            onToggleCtrl: _cubit.toggleCtrl,
            onToggleAlt: _cubit.toggleAlt,
            onVirtualKey: _cubit.sendVirtualKey,
            onRawText: _cubit.sendRawText,
            onControlChar: _cubit.sendControlChar,
            onPaste: () => unawaited(_pasteFromClipboard()),
            onHideKeyboard: _hideKeyboard,
          );

          if (widget.embedded) {
            return Material(
              key: const ValueKey('terminal_embedded_pane'),
              color: Theme.of(context).colorScheme.surface,
              child: content,
            );
          }

          final chrome = resolveStandalonePaneChrome(context);
          return Scaffold(
            key: const ValueKey('terminal_scaffold'),
            appBar: chrome.wrapAppBar(
              _TerminalAppBar(
                chrome: chrome,
                isOpening: state.isOpening,
                onNewTab: _cubit.openNewTerminal,
                onClose: widget.onClose,
              ),
            ),
            body: SafeArea(top: false, child: content),
          );
        },
      ),
    );
  }
}

class _TerminalAppBar extends StatelessWidget implements PreferredSizeWidget {
  final WorkspacePaneChrome chrome;
  final bool isOpening;
  final VoidCallback onNewTab;
  final VoidCallback? onClose;

  const _TerminalAppBar({
    required this.chrome,
    required this.isOpening,
    required this.onNewTab,
    this.onClose,
  });

  @override
  Size get preferredSize => Size.fromHeight(chrome.toolbarHeight);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final canPop = Navigator.canPop(context);
    final Widget? leading = !canPop && onClose != null
        ? IconButton(
            key: const ValueKey('terminal_back_button'),
            onPressed: onClose,
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            icon: const Icon(Icons.arrow_back),
          )
        : null;

    return AppBar(
      toolbarHeight: chrome.toolbarHeight,
      automaticallyImplyLeading: canPop,
      leading: chrome.wrapLeading(leading),
      leadingWidth: chrome.resolveLeadingWidth(
        hasLeading: leading != null || canPop,
        baseWidth: kToolbarHeight,
      ),
      title: Text(l.terminalTitle, overflow: TextOverflow.ellipsis),
      actions: chrome.padActions([
        IconButton(
          key: const ValueKey('terminal_new_tab_button'),
          onPressed: isOpening ? null : onNewTab,
          tooltip: l.terminalNewTab,
          icon: isOpening
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator.adaptive(strokeWidth: 2),
                )
              : const Icon(Icons.add),
        ),
      ]),
    );
  }
}

class _TerminalScreenContent extends StatelessWidget {
  final TerminalState state;
  final Terminal? activeTerminal;
  final bool activeExited;
  final bool embedded;
  final bool showAccessoryBar;
  final FocusNode focusNode;
  final TerminalController terminalController;
  final VoidCallback? onClose;
  final ValueChanged<bool>? onFocusChanged;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final VoidCallback onNewTab;
  final VoidCallback onRestart;
  final VoidCallback onRetry;
  final VoidCallback onToggleCtrl;
  final VoidCallback onToggleAlt;
  final ValueChanged<TerminalKey> onVirtualKey;
  final ValueChanged<String> onRawText;
  final ValueChanged<String> onControlChar;
  final VoidCallback onPaste;
  final VoidCallback onHideKeyboard;

  const _TerminalScreenContent({
    required this.state,
    required this.activeTerminal,
    required this.activeExited,
    required this.embedded,
    required this.showAccessoryBar,
    required this.focusNode,
    required this.terminalController,
    required this.onClose,
    required this.onFocusChanged,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onNewTab,
    required this.onRestart,
    required this.onRetry,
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
    final showTabBar = embedded || state.terminals.isNotEmpty;

    return Column(
      children: [
        if (showTabBar)
          TerminalTabBar(
            terminals: state.terminals,
            activeTerminalId: state.activeTerminalId,
            isOpening: state.isOpening,
            embedded: embedded,
            showNewTabButton: embedded,
            onSelectTab: onSelectTab,
            onCloseTab: onCloseTab,
            onNewTab: onNewTab,
            onRestart: onRestart,
            onClose: onClose,
          ),
        Expanded(
          child: _TerminalBody(
            state: state,
            activeTerminal: activeTerminal,
            activeExited: activeExited,
            embedded: embedded,
            focusNode: focusNode,
            terminalController: terminalController,
            onFocusChanged: onFocusChanged,
            onRetry: onRetry,
            onNewTab: onNewTab,
          ),
        ),
        if (showAccessoryBar)
          TerminalAccessoryBar(
            ctrlMode: state.ctrlMode,
            altMode: state.altMode,
            onToggleCtrl: onToggleCtrl,
            onToggleAlt: onToggleAlt,
            onVirtualKey: onVirtualKey,
            onRawText: onRawText,
            onControlChar: onControlChar,
            onPaste: onPaste,
            onHideKeyboard: onHideKeyboard,
          ),
      ],
    );
  }
}

class _TerminalBody extends StatelessWidget {
  final TerminalState state;
  final Terminal? activeTerminal;
  final bool activeExited;
  final bool embedded;
  final FocusNode focusNode;
  final TerminalController terminalController;
  final ValueChanged<bool>? onFocusChanged;
  final VoidCallback onRetry;
  final VoidCallback onNewTab;

  const _TerminalBody({
    required this.state,
    required this.activeTerminal,
    required this.activeExited,
    required this.embedded,
    required this.focusNode,
    required this.terminalController,
    required this.onFocusChanged,
    required this.onRetry,
    required this.onNewTab,
  });

  @override
  Widget build(BuildContext context) {
    final terminal = activeTerminal;
    // A dropped connection comes back on its own: keep what was on screen
    // readable (and the view focused) instead of replacing it with an error.
    final reconnecting =
        state.failureKind == TerminalFailureKind.disconnected &&
        terminal != null;
    if (state.failureKind != null && !reconnecting) {
      return TerminalErrorView(
        kind: state.failureKind!,
        message: state.errorMessage,
        onRetry: onRetry,
      );
    }
    if (terminal != null) {
      return Column(
        children: [
          if (reconnecting) const _TerminalReconnectingBanner(),
          Expanded(
            child: TerminalViewPane(
              terminal: terminal,
              focusNode: focusNode,
              controller: terminalController,
              onFocusChanged: onFocusChanged,
              autofocus: embedded,
              readOnly: activeExited || reconnecting,
            ),
          ),
        ],
      );
    }
    if (state.isLoading || state.isOpening) {
      return const Center(
        key: ValueKey('terminal_loading_indicator'),
        child: CircularProgressIndicator.adaptive(),
      );
    }
    return _TerminalEmptyView(onNewTerminal: onNewTab);
  }
}

class _TerminalReconnectingBanner extends StatelessWidget {
  const _TerminalReconnectingBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return ColoredBox(
      key: const ValueKey('terminal_reconnecting_banner'),
      color: colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 14,
              color: colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                AppLocalizations.of(context).terminalErrorDisconnectedTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TerminalEmptyView extends StatelessWidget {
  final VoidCallback onNewTerminal;

  const _TerminalEmptyView({required this.onNewTerminal});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          key: const ValueKey('terminal_empty_view'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.terminal, size: 36, color: colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              l.terminalEmptyHint,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              key: const ValueKey('terminal_empty_new_button'),
              onPressed: onNewTerminal,
              icon: const Icon(Icons.add, size: 18),
              label: Text(l.terminalNewTab),
            ),
          ],
        ),
      ),
    );
  }
}
