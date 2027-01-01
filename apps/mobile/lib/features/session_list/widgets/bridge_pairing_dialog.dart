import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/protocol_version.dart';
import '../../../services/pairing/bridge_key_proof.dart';
import '../../../services/pairing/bridge_pairing_client.dart';
import '../../../utils/network_endpoint.dart';

/// What came out of [showBridgePairingDialog]. Null means cancelled.
sealed class BridgePairingOutcome {
  const BridgePairingOutcome();
}

/// The Bridge handed over its API key.
class BridgePaired extends BridgePairingOutcome {
  const BridgePaired(this.apiKey);

  final String apiKey;
}

/// The user prefers to enter the key, or the Bridge is too old for anything
/// else. The caller goes on as it did before pairing existed.
class BridgePairingManual extends BridgePairingOutcome {
  const BridgePairingManual();
}

/// Gets the API key of the Bridge at [wsUrl].
///
/// With the one-time [secret] of a QR code this needs no further step. Without
/// one, or when it is no longer valid, the dialog shows a code to enter at the
/// Bridge and waits.
Future<BridgePairingOutcome?> showBridgePairingDialog(
  BuildContext context, {
  required String wsUrl,
  String? secret,
  Duration pollInterval = const Duration(seconds: 2),
}) => showDialog<BridgePairingOutcome>(
  context: context,
  barrierDismissible: false,
  builder: (_) => BridgePairingDialog(
    wsUrl: wsUrl,
    secret: secret,
    pollInterval: pollInterval,
  ),
);

class BridgePairingDialog extends StatefulWidget {
  const BridgePairingDialog({
    super.key,
    required this.wsUrl,
    this.secret,
    this.pollInterval = const Duration(seconds: 2),
  });

  final String wsUrl;
  final String? secret;
  final Duration pollInterval;

  @override
  State<BridgePairingDialog> createState() => _BridgePairingDialogState();
}

class _BridgePairingDialogState extends State<BridgePairingDialog> {
  late final _client = BridgePairingClient(widget.wsUrl);
  late String? _secret = widget.secret;
  PairingRequest? _request;
  PairingFailure? _failure;
  bool _ticketFailed = false;
  Timer? _poll;
  DateTime? _deadline;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _failure = null;
      _request = null;
    });
    try {
      if (_secret case final secret?) {
        try {
          await _finish(await _client.redeem(secret));
          return;
        } on PairingException catch (error) {
          if (error.failure != PairingFailure.ticketInvalid) rethrow;
          if (!mounted) return;
          setState(() {
            _secret = null;
            _ticketFailed = true;
          });
        }
      }
      final request = await _client.request();
      if (!mounted) return;
      _deadline = DateTime.now().add(request.expiresIn);
      setState(() => _request = request);
      _schedulePoll(request);
    } on PairingException catch (error) {
      _fail(error.failure);
    }
  }

  void _schedulePoll(PairingRequest request) {
    _poll = Timer(widget.pollInterval, () => unawaited(_check(request)));
  }

  Future<void> _check(PairingRequest request) async {
    try {
      final apiKey = await _client.result(request);
      if (apiKey != null) {
        await _finish(apiKey);
        return;
      }
    } on PairingException catch (error) {
      // The phone may have been locked while the code was entered elsewhere.
      if (error.failure != PairingFailure.unreachable) {
        _fail(error.failure);
        return;
      }
    }
    if (!mounted) return;
    if (DateTime.now().isAfter(_deadline!)) {
      _fail(PairingFailure.expired);
    } else {
      _schedulePoll(request);
    }
  }

  Future<void> _finish(String apiKey) async {
    await BridgeKeyProof.require(Uri.parse(widget.wsUrl));
    if (mounted) Navigator.of(context).pop(BridgePaired(apiKey));
  }

  void _fail(PairingFailure failure) {
    if (!mounted) return;
    // A Bridge that showed a one-time QR code does support pairing, so then
    // this is not an old Bridge and the key must not be typed in here.
    final isOldBridge =
        failure == PairingFailure.unsupported && widget.secret == null;
    if (isOldBridge) {
      Navigator.of(context).pop(const BridgePairingManual());
      return;
    }
    setState(() {
      _request = null;
      _failure = failure == PairingFailure.unsupported
          ? PairingFailure.untrusted
          : failure;
    });
  }

  String _failureText(AppLocalizations l, PairingFailure failure) =>
      switch (failure) {
        PairingFailure.unreachable => l.bridgePairingUnreachable,
        PairingFailure.ticketInvalid => l.bridgePairingTicketUsed,
        PairingFailure.expired => l.bridgePairingExpired,
        PairingFailure.rejected => l.bridgePairingRejected,
        PairingFailure.busy => l.bridgePairingBusy,
        PairingFailure.unsupported ||
        PairingFailure.untrusted => l.bridgePairingUntrusted,
      };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final uri = Uri.parse(widget.wsUrl);
    final failure = _failure;
    final request = _request;

    return AlertDialog(
      key: const ValueKey('bridge_pairing_dialog'),
      title: Text(
        l.bridgePairingTitle(
          uri.hasPort ? formatHostPort(uri.host, uri.port) : uri.host,
        ),
      ),
      content: SingleChildScrollView(
        child: failure != null
            ? Text(
                _failureText(l, failure),
                key: const ValueKey('bridge_pairing_error'),
                style: TextStyle(color: cs.error),
              )
            : request != null
            ? _CodeInstructions(
                code: request.code,
                port: uri.hasPort ? uri.port : null,
                ticketFailed: _ticketFailed,
              )
            : _Progress(text: l.bridgePairingConnecting),
      ),
      actions: [
        TextButton(
          key: const ValueKey('bridge_pairing_cancel_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
        // Not after a scan: see _fail.
        if (widget.secret == null &&
            failure != PairingFailure.untrusted &&
            (request != null || failure != null))
          TextButton(
            key: const ValueKey('bridge_pairing_enter_key_button'),
            onPressed: () =>
                Navigator.of(context).pop(const BridgePairingManual()),
            child: Text(l.bridgePairingEnterKey),
          ),
        if (failure != null)
          FilledButton(
            key: const ValueKey('bridge_pairing_retry_button'),
            onPressed: () => unawaited(_start()),
            child: Text(l.retry),
          ),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox.square(
        dimension: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(text)),
    ],
  );
}

class _CodeInstructions extends StatelessWidget {
  const _CodeInstructions({
    required this.code,
    required this.port,
    required this.ticketFailed,
  });

  final String code;
  final int? port;
  final bool ticketFailed;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final command = bridgeStableMajorApproveCommand(port);
    final muted = TextStyle(color: cs.onSurfaceVariant);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (ticketFailed) ...[
          Text(l.bridgePairingTicketUsed, style: muted),
          const SizedBox(height: 12),
        ],
        Text(l.bridgePairingCodeBody),
        const SizedBox(height: 12),
        Center(
          child: Text(
            '${code.substring(0, 3)} ${code.substring(3)}',
            key: const ValueKey('bridge_pairing_code'),
            semanticsLabel: code.split('').join(' '),
            style: theme.textTheme.displaySmall?.copyWith(
              fontFamily: 'monospace',
              fontWeight: FontWeight.w700,
              color: cs.primary,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(l.bridgePairingCodeApp, style: muted),
        const SizedBox(height: 8),
        Text(l.bridgePairingCodeTerminal, style: muted),
        Row(
          children: [
            Expanded(
              child: SelectableText(
                command,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
            IconButton(
              tooltip: l.copy,
              onPressed: () => Clipboard.setData(ClipboardData(text: command)),
              icon: const Icon(Icons.copy, size: 18),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _Progress(text: l.bridgePairingWaiting),
      ],
    );
  }
}
