import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/ssh_host_keys.dart';
import '../../../utils/network_endpoint.dart';
import '../../../widgets/app_toast.dart';

/// Prints the fingerprint of every host key of an SSH server, to compare
/// with the one the app shows.
const sshHostKeyFingerprintCommand =
    'for f in /etc/ssh/ssh_host_*_key.pub; do ssh-keygen -lf "\$f"; done';

/// Runs [action], which connects over SSH on behalf of the user.
///
/// When it stops on a server whose host key is not saved yet, the key is
/// shown; if the user accepts it, it is saved with [trust] and [action] runs
/// again. A key that differs from the saved one is shown as well, but cannot
/// be accepted here.
///
/// Throws the [SshHostKeyProblem] when it kept [action] from completing. The
/// user has been told by then, so callers only need to stop.
Future<T> runWithSshHostKeyApproval<T>(
  BuildContext context, {
  required Future<void> Function(SshHostKeyUnknown offer) trust,
  required Future<T> Function() action,
}) async {
  // One connection passes two servers at most: the jump host and the target.
  for (var accepted = 0; ; accepted++) {
    try {
      return await action();
    } on SshHostKeyUnknown catch (offer) {
      if (accepted >= 2 || !context.mounted) rethrow;
      final trusted = await showDialog<bool>(
        context: context,
        builder: (_) => SshHostKeyUnknownDialog(offer: offer),
      );
      if (trusted != true) rethrow;
      await trust(offer);
    } on SshHostKeyChanged catch (problem) {
      if (context.mounted) {
        await showDialog<void>(
          context: context,
          builder: (_) => SshHostKeyChangedDialog(problem: problem),
        );
      }
      rethrow;
    }
  }
}

/// Asks whether to trust the key of an SSH server seen for the first time.
/// Pops with true when the user accepts it.
class SshHostKeyUnknownDialog extends StatelessWidget {
  const SshHostKeyUnknownDialog({super.key, required this.offer});

  final SshHostKeyUnknown offer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('ssh_host_key_unknown_dialog'),
      title: Text(l.sshHostKeyUnknownTitle),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.sshHostKeyUnknownBody(offer.endpoint)),
            const SizedBox(height: 16),
            _LabeledValue(label: l.sshHostKeyTypeLabel, value: offer.keyType),
            const SizedBox(height: 12),
            _LabeledValue(
              label: l.sshHostKeyFingerprintLabel,
              value: offer.fingerprint,
            ),
            const SizedBox(height: 16),
            Text(
              l.sshHostKeyCompareHint,
              style: TextStyle(color: colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            const _MonospaceText(sshHostKeyFingerprintCommand),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('ssh_host_key_cancel_button'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l.cancel),
        ),
        FilledButton(
          key: const ValueKey('ssh_host_key_trust_button'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.sshHostKeyTrust),
        ),
      ],
    );
  }
}

/// Tells the user that an SSH server presented another key than the saved
/// one. There is deliberately no way to go on from here.
class SshHostKeyChangedDialog extends StatelessWidget {
  const SshHostKeyChangedDialog({super.key, required this.problem});

  final SshHostKeyChanged problem;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('ssh_host_key_changed_dialog'),
      icon: Icon(Icons.gpp_bad_outlined, color: colorScheme.error),
      title: Text(l.sshHostKeyChangedTitle),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.sshHostKeyChangedBody(problem.endpoint)),
            const SizedBox(height: 16),
            _LabeledValue(
              label: l.sshHostKeySavedLabel,
              value: problem.savedFingerprints.join('\n'),
            ),
            const SizedBox(height: 12),
            _LabeledValue(
              label: l.sshHostKeyPresentedLabel,
              value: '${problem.keyType} ${problem.fingerprint}',
            ),
            const SizedBox(height: 16),
            Text(
              l.sshHostKeyChangedHint,
              style: TextStyle(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const ValueKey('ssh_host_key_changed_close_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}

/// Removes the SSH host key saved for [host] on [port] after the user has
/// confirmed it. This is the only way to replace a saved key.
class SshHostKeyRemoveButton extends StatelessWidget {
  const SshHostKeyRemoveButton({
    super.key,
    required this.host,
    required this.port,
    required this.onRemove,
  });

  final String host;
  final int port;
  final Future<void> Function(String host, int port) onRemove;

  Future<void> _confirmAndRemove(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final toast = AppToast.maybeOf(context);
    final endpoint = formatHostPort(host, port);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.sshHostKeyRemoveTitle),
        content: Text(l.sshHostKeyRemoveBody(endpoint)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.cancel),
          ),
          FilledButton(
            key: const ValueKey('ssh_host_key_remove_confirm_button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l.remove),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await onRemove(host, port);
    toast?.show(l.sshHostKeyRemoved);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: () => _confirmAndRemove(context),
        icon: const Icon(Icons.key_off),
        label: Text(l.sshHostKeyRemove(formatHostPort(host, port))),
      ),
    );
  }
}

class _LabeledValue extends StatelessWidget {
  const _LabeledValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        _MonospaceText(value),
      ],
    );
  }
}

class _MonospaceText extends StatelessWidget {
  const _MonospaceText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return SelectableText(
      text,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
    );
  }
}
