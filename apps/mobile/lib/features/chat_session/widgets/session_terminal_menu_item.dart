import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../session_list/workspace_shell_screen.dart';
import '../../terminal/terminal_screen.dart';

/// Value of [sessionTerminalMenuItem] in a chat's overflow menu.
const sessionTerminalMenuValue = 'remote_terminal';

/// Overflow menu entry of a session screen that shows or hides the built-in
/// terminal for the session's project.
PopupMenuItem<String> sessionTerminalMenuItem(BuildContext context) {
  final colorScheme = Theme.of(context).colorScheme;
  final shown =
      WorkspaceShellScreen.maybeOf(context)?.isTerminalPaneShown ?? false;

  return PopupMenuItem(
    key: const ValueKey('menu_remote_terminal'),
    value: sessionTerminalMenuValue,
    child: ListTile(
      leading: Icon(
        Icons.terminal,
        size: 20,
        color: shown ? colorScheme.primary : null,
      ),
      title: Text(AppLocalizations.of(context).terminalTitle),
      trailing: shown
          ? Icon(Icons.check, size: 18, color: colorScheme.primary)
          : null,
      dense: true,
      contentPadding: EdgeInsets.zero,
    ),
  );
}

/// Shows or hides the built-in terminal pane in [WorkspaceShellScreen], or
/// pushes a standalone [TerminalScreen] when no shell ancestor is present.
void toggleSessionTerminal(
  BuildContext context, {
  required String? projectPath,
  required String sessionId,
}) {
  final shell = WorkspaceShellScreen.maybeOf(context);
  if (shell != null) {
    shell.toggleTerminalPane(projectPath: projectPath, sessionId: sessionId);
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          TerminalScreen(projectPath: projectPath, sessionId: sessionId),
    ),
  );
}
