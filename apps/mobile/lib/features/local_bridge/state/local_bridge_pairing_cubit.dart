import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../data/local_bridge_client.dart';
import '../data/local_bridge_models.dart';

@immutable
class LocalBridgePairingState {
  const LocalBridgePairingState({
    this.supported,
    this.ticket,
    this.ticketRedeemed = false,
    this.ticketFailed = false,
    this.requests = const [],
    this.submitting = false,
    this.mismatch = false,
    this.approvedDevice,
  });

  /// Null until the Bridge answered; false for one that is too old or has no
  /// API key to hand out.
  final bool? supported;

  /// One-time secret for the QR code on screen.
  final LocalBridgePairingTicket? ticket;
  final bool ticketRedeemed;
  final bool ticketFailed;

  /// Devices that show a code and wait for it to be entered here.
  final List<LocalBridgePairingRequest> requests;
  final bool submitting;
  final bool mismatch;

  /// Name of the device allowed last.
  final String? approvedDevice;

  LocalBridgePairingState copyWith({
    bool? supported,
    ValueGetter<LocalBridgePairingTicket?>? ticket,
    bool? ticketRedeemed,
    bool? ticketFailed,
    List<LocalBridgePairingRequest>? requests,
    bool? submitting,
    bool? mismatch,
    ValueGetter<String?>? approvedDevice,
  }) => LocalBridgePairingState(
    supported: supported ?? this.supported,
    ticket: ticket == null ? this.ticket : ticket(),
    ticketRedeemed: ticketRedeemed ?? this.ticketRedeemed,
    ticketFailed: ticketFailed ?? this.ticketFailed,
    requests: requests ?? this.requests,
    submitting: submitting ?? this.submitting,
    mismatch: mismatch ?? this.mismatch,
    approvedDevice: approvedDevice == null
        ? this.approvedDevice
        : approvedDevice(),
  );

  @override
  bool operator ==(Object other) =>
      other is LocalBridgePairingState &&
      other.supported == supported &&
      other.ticket == ticket &&
      other.ticketRedeemed == ticketRedeemed &&
      other.ticketFailed == ticketFailed &&
      listEquals(other.requests, requests) &&
      other.submitting == submitting &&
      other.mismatch == mismatch &&
      other.approvedDevice == approvedDevice;

  @override
  int get hashCode => Object.hash(
    supported,
    ticket,
    ticketRedeemed,
    ticketFailed,
    Object.hashAll(requests),
    submitting,
    mismatch,
    approvedDevice,
  );
}

/// Pairs new devices with the Bridge on this machine: one-time QR codes, and
/// codes that devices show. See docs/design/secure-pairing.md.
class LocalBridgePairingCubit extends Cubit<LocalBridgePairingState> {
  LocalBridgePairingCubit({
    required this._client,
    this.pollInterval = const Duration(seconds: 2),
    this._now = DateTime.now,
  }) : super(const LocalBridgePairingState()) {
    unawaited(_poll());
  }

  /// The managed Bridge may move to another port meanwhile.
  final LocalBridgeClient Function() _client;
  final Duration pollInterval;
  final DateTime Function() _now;

  /// Replace a QR code this long before it stops working.
  static const _renewBefore = Duration(seconds: 30);

  Timer? _timer;
  bool _wantsTicket = false;
  int _ticketGeneration = 0;

  /// Show a one-time QR code until [hideTicket], renewing it as it expires.
  Future<void> showTicket() async {
    _wantsTicket = true;
    final generation = ++_ticketGeneration;
    try {
      final ticket = await _client().createPairingTicket();
      if (isClosed || generation != _ticketGeneration) return;
      emit(
        state.copyWith(
          supported: true,
          ticket: () => ticket,
          ticketRedeemed: false,
          ticketFailed: false,
        ),
      );
    } on LocalBridgeException catch (error) {
      if (isClosed || generation != _ticketGeneration) return;
      emit(
        _isUnsupported(error)
            ? state.copyWith(supported: false, ticket: () => null)
            : state.copyWith(ticket: () => null, ticketFailed: true),
      );
    }
  }

  void hideTicket() {
    _wantsTicket = false;
    _ticketGeneration += 1;
    if (isClosed) return;
    emit(
      state.copyWith(
        ticket: () => null,
        ticketRedeemed: false,
        ticketFailed: false,
      ),
    );
  }

  /// Allow the device that shows [code].
  Future<bool> approve(String code) async {
    if (state.submitting) return false;
    emit(
      state.copyWith(
        submitting: true,
        mismatch: false,
        approvedDevice: () => null,
      ),
    );
    try {
      final device = await _client().approvePairing(code);
      if (isClosed) return true;
      emit(
        state.copyWith(
          submitting: false,
          approvedDevice: () =>
              device.deviceName.isEmpty ? device.address : device.deviceName,
          requests: [
            for (final request in state.requests)
              if (request.id != device.id) request,
          ],
        ),
      );
      return true;
    } on LocalBridgeException {
      if (!isClosed) emit(state.copyWith(submitting: false, mismatch: true));
      return false;
    }
  }

  Future<void> reject(String id) async {
    try {
      await _client().rejectPairing(id);
    } on LocalBridgeException {
      // It expires on its own.
    }
    if (isClosed) return;
    emit(
      state.copyWith(
        mismatch: false,
        requests: [
          for (final request in state.requests)
            if (request.id != id) request,
        ],
      ),
    );
  }

  Future<void> _poll() async {
    final ticket = state.ticket;
    var lost = false;
    try {
      final activity = await _client().pairingActivity(ticketId: ticket?.id);
      if (isClosed) return;
      lost = activity.ticketUnknown;
      emit(
        state.copyWith(
          supported: true,
          requests: activity.requests,
          mismatch: activity.requests.isEmpty ? false : null,
          ticketRedeemed: ticket != null && ticket == state.ticket
              ? state.ticketRedeemed || activity.ticketRedeemed
              : null,
        ),
      );
    } on LocalBridgeException catch (error) {
      if (isClosed) return;
      if (_isUnsupported(error)) {
        emit(state.copyWith(supported: false, requests: const []));
      }
    }
    final current = state.ticket;
    if (_wantsTicket &&
        !state.ticketRedeemed &&
        current != null &&
        ((lost && current == ticket) ||
            current.expiresAt.difference(_now()) < _renewBefore)) {
      await showTicket();
    }
    if (isClosed) return;
    // Also for an old Bridge: it may be updated while the screen is open.
    _timer = Timer(
      state.supported == false ? pollInterval * 10 : pollInterval,
      () => unawaited(_poll()),
    );
  }

  static bool _isUnsupported(LocalBridgeException error) =>
      error.failure == LocalBridgeFailure.unsupported ||
      error.failure == LocalBridgeFailure.conflict;

  @override
  Future<void> close() {
    _timer?.cancel();
    return super.close();
  }
}
