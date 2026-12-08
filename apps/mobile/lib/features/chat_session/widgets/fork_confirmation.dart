import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';

/// Confirms branching the conversation from a specific response into a new
/// session.
Future<bool> confirmForkConversation(BuildContext context) async {
  final l = AppLocalizations.of(context);
  return _confirmForkDialog(
    context,
    title: l.forkConversationTitle,
    body: l.forkConversationBody,
  );
}

/// Confirms branching the session from the current end of the conversation
/// (tail fork).
Future<bool> confirmForkSession(BuildContext context) async {
  final l = AppLocalizations.of(context);
  return _confirmForkDialog(
    context,
    title: l.forkSessionTitle,
    body: l.forkSessionBody,
  );
}

Future<bool> _confirmForkDialog(
  BuildContext context, {
  required String title,
  required String body,
}) async {
  final l = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.cancel),
          ),
          FilledButton(
            key: const ValueKey('fork_confirm_button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l.fork),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}
