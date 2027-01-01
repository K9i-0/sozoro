import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../settings/widgets/settings_tiles.dart';
import '../data/local_bridge_client.dart';
import '../data/local_bridge_models.dart';
import '../state/local_bridge_pairing_cubit.dart';
import 'pairing_requests_panel.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/qr_code_view.dart';

/// Pairing QR code for the addresses other devices can reach.
///
/// The QR code carries a one-time secret for the scanner inside the app. The
/// link, and the QR code for camera apps and older versions, carry only the
/// address; the phone then shows a code to enter here.
class LocalBridgePairingCard extends StatefulWidget {
  const LocalBridgePairingCard({
    super.key,
    required this.pairing,
    required this.client,
    required this.canRotateApiKey,
    required this.onRotateApiKey,
    this.initiallyShowQr = false,
  });

  final LocalBridgePairing pairing;
  final LocalBridgeClient Function() client;
  final bool canRotateApiKey;
  final VoidCallback? onRotateApiKey;

  /// When true, the pairing QR code is expanded right away (for example during
  /// first-run setup or immediately after starting the Bridge from the app).
  final bool initiallyShowQr;

  @override
  State<LocalBridgePairingCard> createState() => _LocalBridgePairingCardState();
}

class _LocalBridgePairingCardState extends State<LocalBridgePairingCard> {
  int _selected = 0;
  late bool _showQr;

  /// Show the address-only QR code instead of the one-time one.
  bool _linkQr = false;
  late final LocalBridgePairingCubit _cubit;

  @override
  void initState() {
    super.initState();
    _showQr = widget.initiallyShowQr;
    _cubit = LocalBridgePairingCubit(client: () => widget.client());
    _updateTicket();
  }

  @override
  void dispose() {
    unawaited(_cubit.close());
    super.dispose();
  }

  /// A one-time secret exists only while its QR code is on screen.
  void _updateTicket() {
    if (_showQr && !_linkQr && widget.pairing.token != null) {
      unawaited(_cubit.showTicket());
    } else {
      _cubit.hideTicket();
    }
  }

  void _toggleQr() {
    setState(() => _showQr = !_showQr);
    _updateTicket();
  }

  void _toggleLinkQr() {
    setState(() => _linkQr = !_linkQr);
    _updateTicket();
  }

  @override
  void didUpdateWidget(covariant LocalBridgePairingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initiallyShowQr && !oldWidget.initiallyShowQr) {
      _showQr = true;
      _updateTicket();
    }
  }

  Future<void> _copy(String link) async {
    final messenger = AppToast.maybeOf(context);
    final copied = AppLocalizations.of(context).copied;
    await Clipboard.setData(ClipboardData(text: link));
    messenger
      ?..hide()
      ..show(copied);
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<LocalBridgePairingCubit, LocalBridgePairingState>(
        bloc: _cubit,
        builder: _buildCard,
      );

  Widget _buildCard(BuildContext context, LocalBridgePairingState pairing) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final connections = widget.pairing.connections;
    final selected = connections.isEmpty
        ? null
        : connections[_selected.clamp(0, connections.length - 1)];

    return SettingsCard(
      key: const ValueKey('local_bridge_pairing_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.localBridgePairingBody,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            if (!widget.pairing.authRequired) ...[
              const SizedBox(height: 10),
              Text(
                l.localBridgeAuthDisabled,
                key: const ValueKey('local_bridge_auth_disabled_note'),
                style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
              ),
            ],
            const SizedBox(height: 12),
            if (selected == null)
              Text(
                l.localBridgePairingNoAddress,
                key: const ValueKey('local_bridge_no_address_note'),
              )
            else ...[
              if (connections.length > 1)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final (index, connection) in connections.indexed)
                        ChoiceChip(
                          key: ValueKey(
                            'local_bridge_address_chip:${connection.label}',
                          ),
                          label: Text(connection.label),
                          selected: index == _selected,
                          onSelected: (_) => setState(() => _selected = index),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              SelectableText(
                selected.wsUrl,
                key: const ValueKey('local_bridge_ws_url'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
              if (_showQr) ...[
                const SizedBox(height: 12),
                _PairingQr(
                  connection: selected,
                  pairing: pairing,
                  // Without a key, or with an older Bridge, there is nothing
                  // but the address.
                  linkOnly: _linkQr || widget.pairing.token == null,
                  onNewCode: () => unawaited(_cubit.showTicket()),
                ),
                if (pairing.supported == true && widget.pairing.token != null)
                  TextButton(
                    key: const ValueKey('local_bridge_qr_kind_button'),
                    onPressed: _toggleLinkQr,
                    child: Text(
                      _linkQr
                          ? l.localBridgePairingUseOneTimeQr
                          : l.localBridgePairingUseLinkQr,
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
              if (pairing.requests.isNotEmpty ||
                  pairing.approvedDevice != null) ...[
                const SizedBox(height: 12),
                PairingRequestsPanel(state: pairing, cubit: _cubit),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('local_bridge_toggle_qr_button'),
                    onPressed: _toggleQr,
                    icon: Icon(
                      _showQr
                          ? Icons.visibility_off_rounded
                          : Icons.qr_code_2_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _showQr ? l.localBridgeHideQr : l.localBridgeShowQr,
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('local_bridge_copy_link_button'),
                    onPressed: () => _copy(selected.deepLink),
                    icon: const Icon(Icons.link_rounded, size: 18),
                    label: Text(l.localBridgeCopyLink),
                  ),
                  if (widget.pairing.token case final token?)
                    OutlinedButton.icon(
                      onPressed: () => _copy(token),
                      icon: const Icon(Icons.key_rounded, size: 18),
                      label: Text('${l.copy} · ${l.machineEditApiKey}'),
                    ),
                  if (widget.canRotateApiKey)
                    TextButton.icon(
                      key: const ValueKey('local_bridge_rotate_key_button'),
                      onPressed: widget.onRotateApiKey,
                      icon: const Icon(Icons.key_rounded, size: 18),
                      label: Text(l.localBridgeRotateKey),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PairingQr extends StatelessWidget {
  const _PairingQr({
    required this.connection,
    required this.pairing,
    required this.linkOnly,
    required this.onNewCode,
  });

  final LocalBridgeConnection connection;
  final LocalBridgePairingState pairing;
  final bool linkOnly;
  final VoidCallback onNewCode;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final ticket = pairing.ticket;
    final showLink = linkOnly || pairing.supported == false;

    Widget note(String text) => Text(
      text,
      textAlign: TextAlign.center,
      style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
    );

    if (!showLink && (pairing.ticketRedeemed || pairing.ticketFailed)) {
      return Column(
        children: [
          if (pairing.ticketRedeemed) ...[
            Icon(Icons.check_circle_rounded, size: 40, color: cs.primary),
            const SizedBox(height: 8),
            Text(
              l.localBridgePairingUsed,
              key: const ValueKey('local_bridge_qr_used'),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            key: const ValueKey('local_bridge_new_qr_button'),
            onPressed: onNewCode,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(l.localBridgePairingNewQr),
          ),
        ],
      );
    }

    final data = showLink
        ? connection.deepLink
        : ticket == null
        ? null
        : connection.oneTimeQrText(ticket.secret);
    return Column(
      children: [
        Container(
          key: const ValueKey('local_bridge_qr_code'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: data == null
              ? const SizedBox.square(dimension: 220)
              : QrCodeView(data: data, size: 220),
        ),
        const SizedBox(height: 8),
        if (!showLink)
          note(l.localBridgePairingOneTime)
        else if (pairing.supported == true)
          note(l.localBridgePairingLinkHint)
        else
          note(l.localBridgePairingSensitive),
      ],
    );
  }
}
