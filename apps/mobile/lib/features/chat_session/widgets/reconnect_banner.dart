import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../providers/bridge_cubits.dart';
import '../../../services/bridge_service.dart';

/// How long a transient [BridgeConnectionState.reconnecting] state must persist
/// before reconnect banners and status labels become visible.
///
/// Short background resumes over LAN or Tailscale typically finish within
/// ~50–200ms, so delaying the indicator avoids brief visual flashes while
/// slower reconnects still report progress promptly.
const kReconnectIndicatorDelay = Duration(milliseconds: 400);

/// Displays [ReconnectBanner] from [ConnectionCubit] while suppressing flashes
/// during background suspension and brief foreground reconnects.
class BridgeReconnectBanner extends StatefulWidget {
  final Duration reconnectingDelay;

  const BridgeReconnectBanner({
    super.key,
    this.reconnectingDelay = kReconnectIndicatorDelay,
  });

  @override
  State<BridgeReconnectBanner> createState() => _BridgeReconnectBannerState();
}

class _BridgeReconnectBannerState extends State<BridgeReconnectBanner> {
  Timer? _delayTimer;
  BridgeConnectionState? _visibleState;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final state = context.read<ConnectionCubit>().state;
    _syncConnectionState(state, notify: false);
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _delayTimer = null;
    super.dispose();
  }

  bool _isBackgroundConnectionPaused() {
    try {
      return context.read<BridgeService>().isBackgroundConnectionPaused;
    } on ProviderNotFoundException {
      return false;
    }
  }

  void _setVisibleState(BridgeConnectionState? next, {required bool notify}) {
    if (_visibleState == next) return;
    if (notify) {
      setState(() => _visibleState = next);
    } else {
      _visibleState = next;
    }
  }

  void _syncConnectionState(
    BridgeConnectionState state, {
    required bool notify,
  }) {
    switch (state) {
      case BridgeConnectionState.connected:
      case BridgeConnectionState.connecting:
        _delayTimer?.cancel();
        _delayTimer = null;
        _setVisibleState(null, notify: notify);
      case BridgeConnectionState.disconnected:
        _delayTimer?.cancel();
        _delayTimer = null;
        _setVisibleState(
          _isBackgroundConnectionPaused()
              ? null
              : BridgeConnectionState.disconnected,
          notify: notify,
        );
      case BridgeConnectionState.reconnecting:
        if (_visibleState != null ||
            widget.reconnectingDelay <= Duration.zero) {
          _delayTimer?.cancel();
          _delayTimer = null;
          _setVisibleState(BridgeConnectionState.reconnecting, notify: notify);
          return;
        }
        if (_delayTimer != null) return;
        _delayTimer = Timer(widget.reconnectingDelay, () {
          _delayTimer = null;
          if (!mounted) return;
          if (context.read<ConnectionCubit>().state ==
              BridgeConnectionState.reconnecting) {
            _setVisibleState(BridgeConnectionState.reconnecting, notify: true);
          }
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<ConnectionCubit, BridgeConnectionState>(
      listener: (context, state) => _syncConnectionState(state, notify: true),
      child: _visibleState == null
          ? const SizedBox.shrink()
          : ReconnectBanner(bridgeState: _visibleState!),
    );
  }
}

class ReconnectBanner extends StatelessWidget {
  final BridgeConnectionState bridgeState;
  const ReconnectBanner({super.key, required this.bridgeState});

  @override
  Widget build(BuildContext context) {
    final isReconnecting = bridgeState == BridgeConnectionState.reconnecting;
    final errorColor = Theme.of(context).colorScheme.error;
    final l = AppLocalizations.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: errorColor.withValues(alpha: 0.12),
      child: Row(
        children: [
          if (isReconnecting)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(Icons.cloud_off, size: 16, color: errorColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isReconnecting
                  ? l.reconnectingQueuedMessages
                  : l.disconnectedMessagesQueued,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: errorColor,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
