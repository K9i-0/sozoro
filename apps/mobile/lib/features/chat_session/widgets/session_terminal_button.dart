import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../session_list/workspace_shell_screen.dart';
import '../../terminal/terminal_screen.dart';

/// App bar action of a session screen that shows or hides the terminal for
/// the session's project.
class SessionTerminalButton extends StatelessWidget {
  final String? projectPath;
  final String sessionId;

  const SessionTerminalButton({
    super.key,
    required this.projectPath,
    required this.sessionId,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final shell = WorkspaceShellScreen.maybeOf(context);
    final shown = shell?.isTerminalPaneShown ?? false;

    return IconButton(
      key: const ValueKey('appbar_terminal_button'),
      icon: Icon(
        Icons.terminal,
        size: 18,
        color: shown ? colorScheme.primary : colorScheme.onSurfaceVariant,
      ),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      tooltip: AppLocalizations.of(context).terminalToggleTooltip,
      onPressed: () {
        if (shell != null) {
          shell.toggleTerminalPane(
            projectPath: projectPath,
            sessionId: sessionId,
          );
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                TerminalScreen(projectPath: projectPath, sessionId: sessionId),
          ),
        );
      },
    );
  }
}
