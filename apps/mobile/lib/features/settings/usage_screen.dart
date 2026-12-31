import 'package:auto_route/auto_route.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import '../../widgets/workspace_pane_chrome.dart';
import '../session_list/workspace_shell_screen.dart';
import 'widgets/settings_category_body.dart';
import 'widgets/usage_section.dart';

/// Plan limits and the tokens used through the connected Bridge. Opened from
/// the summary next to the Running header, and from the settings list.
@RoutePage()
class UsageScreen extends StatelessWidget {
  const UsageScreen({super.key, this.embedded = false, this.onBack});

  /// Shown in the workspace center instead of on its own route.
  final bool embedded;
  final VoidCallback? onBack;

  /// Below this width the tools share one card with compact rows.
  static const _compactBreakpoint = 600.0;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final shell = WorkspaceShellScreen.maybeOf(context);
    final chrome = resolveWorkspacePaneChrome(
      platform: Theme.of(context).platform,
      isAdaptiveWorkspace: shell != null && !shell.isSinglePane,
      isLeftPaneVisible: shell?.isLeftPaneVisible ?? false,
      slot: WorkspacePaneSlot.center,
      isFullScreen: MacOSWindowChromeScope.isFullScreenOf(context),
    );
    final leading = IconButton(
      key: const ValueKey('usage_back_button'),
      onPressed: onBack ?? () => Navigator.of(context).maybePop(),
      style: chrome.useMacOSAdaptiveChrome ? chrome.compactButtonStyle() : null,
      icon: const Icon(Icons.arrow_back),
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
    );
    final bridge = context.read<BridgeService>();
    return Scaffold(
      appBar: chrome.wrapAppBar(
        AppBar(
          toolbarHeight: chrome.toolbarHeight,
          title: chrome.wrapTitle(Text(l.settingsUsageSectionTitle)),
          automaticallyImplyLeading: !embedded,
          leading: chrome.wrapLeading(leading),
          leadingWidth: chrome.resolveLeadingWidth(
            hasLeading: true,
            baseWidth: chrome.useMacOSAdaptiveChrome
                ? kWorkspaceMacOSToolbarLeadingSlotWidth
                : kToolbarHeight,
          ),
          titleSpacing: chrome.resolveTitleSpacing(hasLeading: true),
        ),
      ),
      body: StreamBuilder<BridgeConnectionState>(
        stream: bridge.connectionStatus,
        builder: (context, _) {
          if (!bridge.isConnected) return const SettingsCategoryUnavailable();
          return LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              key: const PageStorageKey('usage_screen'),
              padding: EdgeInsets.only(
                bottom: 32 + MediaQuery.paddingOf(context).bottom,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: constraints.maxWidth < _compactBreakpoint
                      ? _CompactUsage(bridge: bridge)
                      : UsageSection(bridgeService: bridge, showTitle: false),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CompactUsage extends StatelessWidget {
  const _CompactUsage({required this.bridge});

  final BridgeService bridge;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      elevation: 0,
      color: cs.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: UsageSection(
          bridgeService: bridge,
          showTitle: false,
          embedded: true,
        ),
      ),
    );
  }
}
