import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../data/local_bridge_models.dart';
import '../state/local_bridge_pairing_cubit.dart';

/// Devices that want to connect, and the field for the code they show.
///
/// The code itself is never on this screen: typing it from the device is what
/// shows that nobody sits in between.
class PairingRequestsPanel extends StatefulWidget {
  const PairingRequestsPanel({
    super.key,
    required this.state,
    required this.cubit,
  });

  final LocalBridgePairingState state;
  final LocalBridgePairingCubit cubit;

  @override
  State<PairingRequestsPanel> createState() => _PairingRequestsPanelState();
}

class _PairingRequestsPanelState extends State<PairingRequestsPanel> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  String get _digits => _code.text.replaceAll(' ', '');

  Future<void> _submit() async {
    if (_digits.length != 6) return;
    if (await widget.cubit.approve(_digits) && mounted) _code.clear();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final state = widget.state;
    final approved = state.approvedDevice;

    return Container(
      key: const ValueKey('local_bridge_pairing_requests'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (approved != null)
            Row(
              children: [
                Icon(Icons.check_circle_rounded, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l.localBridgePairingApproved(approved),
                    key: const ValueKey('local_bridge_pairing_approved'),
                  ),
                ),
              ],
            ),
          if (state.requests.isNotEmpty) ...[
            if (approved != null) const SizedBox(height: 12),
            Text(
              l.localBridgePairingRequestTitle,
              style: theme.textTheme.titleSmall,
            ),
            for (final request in state.requests)
              _RequestRow(
                request: request,
                onReject: () => widget.cubit.reject(request.id),
              ),
            const SizedBox(height: 4),
            Text(
              l.localBridgePairingRequestBody,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('local_bridge_pairing_code_input'),
                    controller: _code,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp('[0-9 ]')),
                      LengthLimitingTextInputFormatter(7),
                    ],
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: l.localBridgePairingCodeLabel,
                      errorText: state.mismatch
                          ? l.localBridgePairingMismatch
                          : null,
                      errorMaxLines: 3,
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey('local_bridge_pairing_approve_button'),
                  onPressed: state.submitting || _digits.length != 6
                      ? null
                      : _submit,
                  child: Text(l.localBridgePairingApprove),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _RequestRow extends StatelessWidget {
  const _RequestRow({required this.request, required this.onReject});

  final LocalBridgePairingRequest request;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            request.deviceName.isEmpty
                ? request.address
                : '${request.deviceName} · ${request.address}',
          ),
        ),
        TextButton(
          onPressed: onReject,
          child: Text(l.localBridgePairingReject),
        ),
      ],
    );
  }
}
