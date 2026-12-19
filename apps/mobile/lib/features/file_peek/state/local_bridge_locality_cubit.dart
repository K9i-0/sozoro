import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import '../../../utils/platform_helper.dart';
import '../../../utils/uuid_v4.dart';
import '../finder_local_proof.dart';
import 'local_bridge_locality_state.dart';

class LocalBridgeLocalityCubit extends Cubit<LocalBridgeLocalityState> {
  final BridgeService bridge;
  final bool Function() _isMacOS;
  final Duration timeout;

  StreamSubscription<BridgeConnectionState>? _connectionSub;
  StreamSubscription<List<SessionInfo>>? _sessionListSub;
  StreamSubscription<ServerMessage>? _messageSub;
  Completer<LocalBridgeLocality>? _response;
  Future<void>? _operation;
  int _lastEpoch;
  int? _checkingEpoch;
  int _probeGeneration = 0;

  LocalBridgeLocalityCubit(
    this.bridge, {
    bool Function()? isMacOS,
    this.timeout = const Duration(seconds: 5),
  }) : _isMacOS = isMacOS ?? (() => isMacOSPlatform),
       _lastEpoch = bridge.connectionEpoch,
       super(const LocalBridgeLocalityState()) {
    _connectionSub = bridge.connectionStatus.listen(_handleConnectionStatus);
    _sessionListSub = bridge.sessionList.listen(_handleSessionList);
    _maybeCheck();
  }

  bool get isLocalMac => state.locality == LocalBridgeLocality.localMac;

  Future<LocalBridgeLocality> ensureChecked() async {
    if (isClosed || !_isMacOS()) return state.locality;
    final epoch = bridge.connectionEpoch;
    if (state.checkedEpoch == epoch &&
        state.locality != LocalBridgeLocality.unknown &&
        state.locality != LocalBridgeLocality.checking) {
      return state.locality;
    }
    if (_checkingEpoch == epoch && _operation != null) {
      await _operation;
      return state.locality;
    }
    _maybeCheck();
    if (_checkingEpoch == epoch && _operation != null) {
      await _operation;
    }
    return state.locality;
  }

  void _handleConnectionStatus(BridgeConnectionState status) {
    if (isClosed) return;
    if (status != BridgeConnectionState.connected) {
      _resetForEpoch(bridge.connectionEpoch);
      return;
    }
    final epoch = bridge.connectionEpoch;
    if (epoch != _lastEpoch) {
      _resetForEpoch(epoch);
    }
    _maybeCheck();
  }

  void _handleSessionList(List<SessionInfo> _) {
    if (isClosed) return;
    final epoch = bridge.connectionEpoch;
    if (epoch != _lastEpoch) {
      _resetForEpoch(epoch);
    }
    _maybeCheck();
  }

  void _resetForEpoch(int epoch) {
    _lastEpoch = epoch;
    _cancelActiveProbe();
    if (!isClosed) emit(const LocalBridgeLocalityState());
  }

  void _cancelActiveProbe() {
    _probeGeneration++;
    _checkingEpoch = null;
    final response = _response;
    if (response != null && !response.isCompleted) {
      response.complete(LocalBridgeLocality.unknown);
    }
  }

  void _maybeCheck() {
    if (isClosed || !_isMacOS()) return;
    if (!bridge.isConnected) return;
    if (bridge.protocolCompatibility?.isCompatible != true) return;
    final epoch = bridge.connectionEpoch;
    if (epoch != _lastEpoch) {
      _resetForEpoch(epoch);
    }
    if (state.checkedEpoch == epoch &&
        state.locality != LocalBridgeLocality.unknown) {
      return;
    }
    if (_checkingEpoch == epoch) return;
    _operation = _runCheck(epoch);
  }

  Future<void> _runCheck(int epoch) async {
    final generation = ++_probeGeneration;
    _checkingEpoch = epoch;
    emit(
      const LocalBridgeLocalityState(locality: LocalBridgeLocality.checking),
    );

    FinderLocalProof? proof;
    StreamSubscription<ServerMessage>? messageSub;
    LocalBridgeLocality result = LocalBridgeLocality.unknown;
    try {
      proof = await FinderLocalProof.create();
      if (isClosed || generation != _probeGeneration) return;
      final requestId = generateUuidV4();
      final response = _response = Completer<LocalBridgeLocality>();
      messageSub = _messageSub = bridge.messages.listen((message) {
        if (response.isCompleted) return;
        if (message is LocalBridgeCheckResultMessage &&
            message.requestId == requestId) {
          final isLocalMac = message.isLocal && message.platform == 'darwin';
          response.complete(
            isLocalMac
                ? LocalBridgeLocality.localMac
                : LocalBridgeLocality.remote,
          );
        } else if (message is ErrorMessage &&
            message.errorCode == 'unsupported_message' &&
            message.message == 'check_local_bridge') {
          response.complete(LocalBridgeLocality.unsupported);
        }
      });
      bridge.send(
        ClientMessage.checkLocalBridge(
          requestId: requestId,
          proofPort: proof.port,
          proofToken: proof.token,
        ),
      );
      result = await response.future.timeout(timeout);
    } catch (_) {
      // Transient failures (timeout, proof socket error, send error) stay
      // retryable instead of latching `remote` for the whole connection epoch.
      result = LocalBridgeLocality.unknown;
    } finally {
      await messageSub?.cancel();
      if (identical(_messageSub, messageSub)) _messageSub = null;
      if (generation == _probeGeneration) _response = null;
      try {
        await proof?.dispose();
      } catch (_) {
        // Ignore socket disposal errors during cleanup.
      }
      if (_checkingEpoch == epoch && generation == _probeGeneration) {
        _checkingEpoch = null;
      }
    }

    if (!isClosed &&
        generation == _probeGeneration &&
        bridge.isConnected &&
        bridge.connectionEpoch == epoch) {
      emit(
        LocalBridgeLocalityState(
          locality: result,
          checkedEpoch: result == LocalBridgeLocality.unknown ? null : epoch,
        ),
      );
    }
  }

  @override
  Future<void> close() async {
    _cancelActiveProbe();
    await _connectionSub?.cancel();
    await _sessionListSub?.cancel();
    await _messageSub?.cancel();
    await super.close();
    await _operation;
  }
}
