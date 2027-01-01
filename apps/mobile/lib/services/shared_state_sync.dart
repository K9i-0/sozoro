import 'dart:async';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/messages.dart';
import 'bridge_service.dart';
import 'bridge_service_helpers.dart';

/// Connects one kind of locally stored data to the Bridge's shared state.
///
/// The local copy stays the place the app reads from; the adapter only tells
/// [SharedStateSync] what is stored and takes over what the Bridge says.
abstract class SharedStateAdapter {
  /// Whether [key] belongs to this adapter.
  bool owns(String key);

  /// Whether local entries are offered to a Bridge that does not have them.
  bool get seedable => true;

  /// Every local entry, by shared key.
  Future<Map<String, Object>> readLocal();

  /// Take over the Bridge's value for [key]; null means the key is absent.
  /// Must not call [SharedStateSync.set].
  Future<void> applyRemote(String key, Object? value);

  /// Forget every local entry: they belong to another Bridge than the one
  /// now connected.
  Future<void> clearLocal() async {
    for (final key in (await readLocal()).keys) {
      await applyRemote(key, null);
    }
  }
}

typedef _PendingWrite = ({String id, Object? value, bool max});

/// Keeps settings and per-project / per-session data in step with the
/// Bridge, so every device connected to it sees the same values
/// (docs/shared-state.md).
///
/// - A local change goes through [set]: it is sent to the Bridge and kept as
///   pending until the Bridge echoes it; while pending, values from the
///   Bridge for that key are ignored.
/// - After each connect the Bridge's snapshot replaces the local copies.
/// - The first time a Bridge store is seen, local entries it does not have
///   are offered to it (the migration from device-only storage).
/// - The local copies and the pending writes belong to one Bridge
///   ([localOwnerKey]). They are dropped when another Bridge is connected,
///   so nothing one Bridge sent, or caused, reaches another.
class SharedStateSync {
  /// The app-wide instance, for the stores that are plain helpers.
  static SharedStateSync? instance;

  static const seededStoreIdsKey = 'shared_state_seeded_store_ids_v1';

  /// [BridgeService.bridgeIdentity] of the Bridge the local copies belong to.
  static const localOwnerKey = 'shared_state_local_owner_v1';

  /// Where [BridgeService.savePreferences] keeps the URL connected to last.
  static const _lastBridgeUrlKey = 'bridge_url';

  final BridgeService _bridge;
  final SharedPreferences _prefs;
  final _adapters = <SharedStateAdapter>[];
  final _pending = <String, _PendingWrite>{};
  final _random = Random();
  late final StreamSubscription<bool> _readySub;
  late final StreamSubscription<ServerMessage> _messageSub;
  late final StreamSubscription<BridgeConnectionState> _connectionSub;

  bool _active = false;
  bool _unsupported = false;
  bool _disposed = false;
  int _sequence = 0;
  String? _storeId;
  String? _awaitingSeedFor;
  Future<void> _work = Future.value();

  /// The connection whose Bridge has announced itself and owns the copies.
  int? _boundEpoch;

  /// Keys written while a socket was open to a Bridge that had not announced
  /// itself yet.
  final _unattributed = <String>{};

  /// A socket was opened whose Bridge has not announced itself. Stays set
  /// after that socket has closed, until a Bridge announces itself: a write
  /// its messages caused can land after the close.
  bool _unannounced = false;

  SharedStateSync({
    required BridgeService bridge,
    required SharedPreferences prefs,
  }) : _bridge = bridge,
       _prefs = prefs {
    // Copies made before the owner was recorded belong to the Bridge the
    // app connected to last.
    final lastUrl = Uri.tryParse(prefs.getString(_lastBridgeUrlKey) ?? '');
    if (!prefs.containsKey(localOwnerKey) &&
        lastUrl != null &&
        lastUrl.host.isNotEmpty) {
      unawaited(
        prefs.setString(localOwnerKey, bridgeEndpointIdentity(lastUrl)),
      );
    }
    _readySub = bridge.sharedStateReady.listen(_onReady);
    _messageSub = bridge.sharedStateMessages.listen(_onMessage);
    _connectionSub = bridge.connectionStatus.listen((status) {
      if (status == BridgeConnectionState.connected) {
        if (_boundEpoch != _bridge.connectionEpoch) _unannounced = true;
        return;
      }
      _active = false;
      _unsupported = false;
      _awaitingSeedFor = null;
      _boundEpoch = null;
      _discardUnattributed();
    });
  }

  void register(SharedStateAdapter adapter) => _adapters.add(adapter);

  void unregister(SharedStateAdapter adapter) => _adapters.remove(adapter);

  /// Whether the connected Bridge shares state between devices.
  bool get isActive => _active;

  /// Share a local change. [value] must be JSON; null deletes the key. With
  /// [max], the Bridge keeps a stored string that is not smaller.
  void set(String key, Object? value, {bool max = false}) {
    if (_disposed || _unsupported) return;
    final id = '${_sequence++}-${_random.nextInt(1 << 32).toRadixString(16)}';
    _pending[key] = (id: id, value: value, max: max);
    // Whatever is on the other end of an open socket can make the app write
    // (a session it announces opens a chat). Until it has said which Bridge
    // it is, the write is not known to be for the owner of the copies.
    if (_bridge.isConnected
        ? _boundEpoch != _bridge.connectionEpoch
        : _unannounced) {
      _unattributed.add(key);
      // The socket that could have caused it is gone, so no Bridge will
      // announce itself for this write.
      if (!_bridge.isConnected) _discardUnattributed();
    }
    if (_active) _send(key);
  }

  /// Completes when the messages received so far are applied.
  Future<void> get settled => _work;

  void _send(String key) {
    final write = _pending[key];
    if (write == null || _boundEpoch != _bridge.connectionEpoch) return;
    _bridge.send(
      ClientMessage.setSharedState(
        key: key,
        value: write.value,
        mutationId: write.id,
        max: write.max,
      ),
    );
  }

  void _onReady(bool supported) {
    if (_disposed) return;
    // Nothing is exchanged with a Bridge that cannot be told apart.
    final identity = _bridge.bridgeIdentity;
    if (identity == null) return;
    _bind(identity);
    if (!supported) {
      // The data stays on this device, as before shared state existed.
      _active = false;
      _unsupported = true;
      _pending.clear();
      return;
    }
    _unsupported = false;
    _active = true;
    _bridge.send(ClientMessage.getSharedState());
  }

  /// The connected Bridge has announced itself as [identity]. Copies and
  /// pending writes that belong to another Bridge are dropped before
  /// anything is exchanged with this one.
  void _bind(String identity) {
    _boundEpoch = _bridge.connectionEpoch;
    _unannounced = false;
    _unattributed.clear();
    final owner = _prefs.getString(localOwnerKey);
    if (owner == identity) return;
    // No owner yet, or the Bridge at this endpoint used to announce no
    // instance id (an older Bridge, or copies from before the owner was
    // recorded): still the same Bridge.
    final sameBridge = owner == null || owner == _bridge.endpointBridgeIdentity;
    if (!sameBridge) {
      _pending.clear();
      // Until the copies are gone they are nobody's, so an interrupted
      // cleanup starts over with whichever Bridge comes next.
      unawaited(_prefs.setString(localOwnerKey, ''));
    }
    _work = _work.then((_) async {
      if (_disposed) return;
      if (!sameBridge) {
        for (final adapter in List.of(_adapters)) {
          try {
            await adapter.clearLocal();
          } catch (_) {
            // One unreadable store must not keep the others.
          }
        }
      }
      await _prefs.setString(localOwnerKey, identity);
    });
  }

  /// Drops the writes made on a connection that ended before its Bridge
  /// announced itself, and the local values they left.
  void _discardUnattributed() {
    if (_unattributed.isEmpty) return;
    final keys = _unattributed.toList();
    _unattributed.clear();
    keys.forEach(_pending.remove);
    _work = _work.then((_) async {
      if (_disposed) return;
      for (final adapter in List.of(_adapters)) {
        for (final key in keys.where(adapter.owns)) {
          try {
            await adapter.applyRemote(key, null);
          } catch (_) {
            // The next snapshot replaces the entry anyway.
          }
        }
      }
    });
  }

  void _onMessage(ServerMessage message) {
    if (_disposed) return;
    final epoch = _bridge.connectionEpoch;
    _work = _work.then((_) async {
      // Only a Bridge that has announced itself is synchronised with.
      if (!_current(epoch)) return;
      try {
        switch (message) {
          case SharedStateMessage():
            await _applySnapshot(message, epoch);
          case SharedStateChangedMessage():
            await _applyChange(message);
          case SharedStateSeededMessage(:final storeId):
            if (_awaitingSeedFor == storeId) {
              _awaitingSeedFor = null;
              await _markSeeded(storeId);
            }
          default:
            break;
        }
      } catch (_) {
        // One unreadable entry must not stop the following messages.
      }
    });
  }

  bool _isSeeded(String storeId) =>
      (_prefs.getStringList(seededStoreIdsKey) ?? const []).contains(storeId);

  Future<void> _markSeeded(String storeId) async {
    final ids = _prefs.getStringList(seededStoreIdsKey) ?? const [];
    if (ids.contains(storeId)) return;
    // A device meets few Bridges; keep the list from growing forever anyway.
    final next = [...ids, storeId];
    await _prefs.setStringList(
      seededStoreIdsKey,
      next.length > 50 ? next.sublist(next.length - 50) : next,
    );
  }

  bool _current(int epoch) =>
      !_disposed &&
      _active &&
      _boundEpoch == epoch &&
      _bridge.connectionEpoch == epoch;

  Future<void> _applySnapshot(SharedStateMessage message, int epoch) async {
    // Writes made for another Bridge do not belong to this one.
    if (_storeId != null && _storeId != message.storeId) _pending.clear();
    _storeId = message.storeId;
    final seeded = _isSeeded(message.storeId);
    final remote = message.entries;
    final seed = <String, Object>{};

    for (final adapter in List.of(_adapters)) {
      final local = await adapter.readLocal();
      if (!_current(epoch)) return;
      for (final entry in remote.entries) {
        final key = entry.key;
        if (!adapter.owns(key) || _pending.containsKey(key)) continue;
        if (_sameValue(local[key], entry.value)) continue;
        await adapter.applyRemote(key, entry.value);
        if (!_current(epoch)) return;
      }
      for (final entry in local.entries) {
        final key = entry.key;
        if (remote.containsKey(key) || _pending.containsKey(key)) continue;
        if (seeded) {
          // Removed on another device while this one was away.
          await adapter.applyRemote(key, null);
          if (!_current(epoch)) return;
        } else if (adapter.seedable) {
          seed[key] = entry.value;
        }
      }
    }

    if (!seeded && _awaitingSeedFor != message.storeId) {
      if (seed.isEmpty) {
        await _markSeeded(message.storeId);
      } else if (_active) {
        // Marked as seeded only when the Bridge confirms, so a connection
        // lost here offers the entries again.
        _awaitingSeedFor = message.storeId;
        _bridge.send(ClientMessage.seedSharedState(seed));
      }
    }

    // Writes that never reached the Bridge (made offline, or sent on a
    // connection that broke) go out again.
    if (_current(epoch)) {
      for (final key in _pending.keys.toList()) {
        _send(key);
      }
    }
  }

  Future<void> _applyChange(SharedStateChangedMessage message) async {
    final pending = _pending[message.key];
    if (pending != null) {
      // An echo of an older write, or another device's write that the
      // pending one is about to replace.
      if (message.mutationId != pending.id) return;
      _pending.remove(message.key);
      // The Bridge may have kept another value (`max`, or a full store).
      if (_sameValue(pending.value, message.value)) return;
    }
    for (final adapter in List.of(_adapters)) {
      if (adapter.owns(message.key)) {
        await adapter.applyRemote(message.key, message.value);
      }
    }
  }

  bool _sameValue(Object? a, Object? b) => canonicalJson(a) == canonicalJson(b);

  void dispose() {
    _disposed = true;
    _readySub.cancel();
    _messageSub.cancel();
    _connectionSub.cancel();
    if (identical(instance, this)) instance = null;
  }
}
