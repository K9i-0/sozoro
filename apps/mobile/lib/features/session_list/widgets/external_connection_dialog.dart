import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/connection_url_parser.dart';
import '../../../utils/network_endpoint.dart';

/// What the user chose in [ExternalConnectionDialog]. Dismissing the dialog
/// returns null, which means "do nothing".
enum ExternalConnectionChoice {
  /// Connect. A saved machine keeps the settings listed as kept.
  connect,

  /// Ask to replace the saved API key with the one from the link.
  replaceApiKey,
}

/// Asks before the app acts on connection parameters that came from outside
/// it: a `sozoro://connect` link, a scanned QR code or a copied link.
///
/// Names the host and port, and the transport when the parameters name one.
/// The API key is never shown.
class ExternalConnectionDialog extends StatelessWidget {
  const ExternalConnectionDialog({
    super.key,
    required this.origin,
    required this.host,
    required this.port,
    required this.useSsl,
    required this.savesApiKey,
    this.savedMachineName,
    this.keepsSavedTransport = false,
    this.keepsSavedApiKey = false,
    this.canReplaceApiKey = false,
  });

  final ConnectionParamsOrigin origin;
  final String host;
  final int port;

  /// Null for an address without a scheme, whose transport is found by
  /// probing.
  final bool? useSsl;

  /// The link carries an API key that will be stored for this machine.
  final bool savesApiKey;

  /// Display name of the saved machine with this host and port, if any.
  final String? savedMachineName;

  /// The link asks for a weaker transport than the saved machine has.
  final bool keepsSavedTransport;

  /// The link carries a different API key from the saved one.
  final bool keepsSavedApiKey;

  /// Whether replacing the saved key may be offered (never for a deep link).
  final bool canReplaceApiKey;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final name = savedMachineName;
    final details = [
      if (name != null) l.externalConnectSavedMachine(name),
      if (name != null && keepsSavedTransport)
        l.externalConnectKeepsTransport(name),
      if (name != null && keepsSavedApiKey) l.externalConnectKeepsApiKey(name),
      if (keepsSavedApiKey && !canReplaceApiKey) l.externalConnectRepairHint,
      if (savesApiKey) l.externalConnectIncludesApiKey,
      l.externalConnectConsequence,
    ];

    return AlertDialog(
      key: const ValueKey('external_connect_dialog'),
      title: Text(l.externalConnectTitle),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (origin == ConnectionParamsOrigin.deepLink) ...[
              Text(l.externalConnectFromLink),
              const SizedBox(height: 8),
            ],
            SelectableText(
              formatHostPort(host, port),
              key: const ValueKey('external_connect_endpoint'),
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.primary,
              ),
            ),
            if (useSsl case final useSsl?) ...[
              const SizedBox(height: 4),
              Text(
                useSsl
                    ? l.settingsBridgeTransportSecure
                    : l.externalConnectTransportPlain,
                key: const ValueKey('external_connect_transport'),
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: useSsl ? cs.onSurface : cs.error,
                ),
              ),
            ],
            for (final detail in details) ...[
              const SizedBox(height: 12),
              Text(detail, style: TextStyle(color: cs.onSurfaceVariant)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('external_connect_cancel_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
        if (canReplaceApiKey)
          TextButton(
            key: const ValueKey('external_connect_replace_key_button'),
            onPressed: () =>
                Navigator.of(context)
                    .pop(ExternalConnectionChoice.replaceApiKey),
            child: Text(l.externalConnectReplaceKey),
          ),
        FilledButton(
          key: const ValueKey('external_connect_confirm_button'),
          onPressed: () =>
              Navigator.of(context).pop(ExternalConnectionChoice.connect),
          child: Text(l.connect),
        ),
      ],
    );
  }
}

/// Second, separate confirmation before a saved API key is replaced by one
/// from a scanned QR code or a copied link.
class ReplaceSavedApiKeyDialog extends StatelessWidget {
  const ReplaceSavedApiKeyDialog({super.key, required this.machineName});

  final String machineName;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      key: const ValueKey('external_connect_replace_key_dialog'),
      title: Text(l.externalConnectReplaceKeyTitle),
      content: Text(l.externalConnectReplaceKeyBody(machineName)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l.cancel),
        ),
        FilledButton(
          key: const ValueKey('external_connect_replace_key_confirm_button'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.externalConnectReplaceKey),
        ),
      ],
    );
  }
}
