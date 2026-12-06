import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../widgets/app_toast.dart';
import '../state/terminal_state.dart';

const kTerminalBridgeUpdateCommand = 'npm install -g sozoro-bridge@latest';
const kTerminalBridgeDoctorCommand = 'sozoro-bridge doctor';

/// One-line description of [kind], for a toast.
String terminalFailureTitle(AppLocalizations l, TerminalFailureKind kind) {
  return switch (kind) {
    TerminalFailureKind.unsupportedBridge => l.terminalErrorUnsupportedTitle,
    TerminalFailureKind.disabled => l.terminalErrorDisabledTitle,
    TerminalFailureKind.unavailable => l.terminalErrorUnavailableTitle,
    TerminalFailureKind.notAllowed => l.terminalErrorNotAllowedTitle,
    TerminalFailureKind.limitReached => l.terminalErrorLimitTitle,
    TerminalFailureKind.disconnected => l.terminalErrorDisconnectedTitle,
    TerminalFailureKind.failed => l.terminalErrorFailedTitle,
  };
}

/// Explains why Remote Terminal is unavailable and offers recovery actions.
///
/// Mirrors [GitHubErrorView] so older Bridges (`unsupportedBridge`) present an
/// in-screen update prompt with a copyable upgrade command instead of relying
/// on the chat stream's unsupported-message notices.
class TerminalErrorView extends StatelessWidget {
  final TerminalFailureKind kind;
  final String? message;
  final VoidCallback? onRetry;

  const TerminalErrorView({
    super.key,
    required this.kind,
    this.message,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final (icon, title, body, detail, command, canRetry) = switch (kind) {
      TerminalFailureKind.unsupportedBridge => (
        Icons.system_update_alt,
        l.terminalErrorUnsupportedTitle,
        l.terminalErrorUnsupportedBody,
        null,
        kTerminalBridgeUpdateCommand,
        false,
      ),
      TerminalFailureKind.disabled => (
        Icons.block_outlined,
        l.terminalErrorDisabledTitle,
        l.terminalErrorDisabledBody,
        null,
        null,
        false,
      ),
      TerminalFailureKind.unavailable => (
        Icons.terminal,
        l.terminalErrorUnavailableTitle,
        l.terminalErrorUnavailableBody,
        message,
        kTerminalBridgeDoctorCommand,
        true,
      ),
      TerminalFailureKind.notAllowed => (
        Icons.folder_off_outlined,
        l.terminalErrorNotAllowedTitle,
        l.terminalErrorNotAllowedBody,
        message,
        null,
        true,
      ),
      TerminalFailureKind.limitReached => (
        Icons.layers_clear_outlined,
        l.terminalErrorLimitTitle,
        l.terminalErrorLimitBody,
        null,
        null,
        true,
      ),
      TerminalFailureKind.disconnected => (
        Icons.cloud_off,
        l.terminalErrorDisconnectedTitle,
        l.terminalErrorDisconnectedBody,
        null,
        null,
        true,
      ),
      TerminalFailureKind.failed => (
        Icons.error_outline,
        l.terminalErrorFailedTitle,
        message ?? '',
        null,
        null,
        true,
      ),
    };

    final showDetail =
        detail != null && detail.isNotEmpty && detail.trim() != body.trim();

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            key: ValueKey('terminal_error_${kind.name}'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              if (body.isNotEmpty) ...[
                const SizedBox(height: 8),
                SelectableText(
                  body,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (showDetail) ...[
                const SizedBox(height: 6),
                SelectableText(
                  detail,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
              if (command != null) ...[
                const SizedBox(height: 12),
                _TerminalCommandBox(command: command),
              ],
              if (canRetry && onRetry != null) ...[
                const SizedBox(height: 16),
                FilledButton.tonalIcon(
                  key: const ValueKey('terminal_retry_button'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(l.retry),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TerminalCommandBox extends StatelessWidget {
  final String command;

  const _TerminalCommandBox({required this.command});

  Future<void> _copy(BuildContext context) async {
    final toast = AppToast.maybeOf(context);
    final copiedText = AppLocalizations.of(context).terminalCommandCopied;
    await Clipboard.setData(ClipboardData(text: command));
    toast
      ?..hide()
      ..show(copiedText);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SelectableText(
              command,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
                color: colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('terminal_copy_command_button'),
            visualDensity: VisualDensity.compact,
            tooltip: l.terminalCopyCommand,
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () => _copy(context),
          ),
        ],
      ),
    );
  }
}
