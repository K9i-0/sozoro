import 'dart:async';
import 'dart:convert';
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

  /// Settings already partitioned by URL must not be copied from a new
  /// endpoint into the previous endpoint's archive.
  bool get archiveOnSwitch => seedable;

  /// URL-partitioned values only need clearing if the endpoint is reused.
  bool get scopedByUrl => false;

  /// Every local entry, by shared key.
  Future<Map<String, Object>> readLocal();

  /// Take over the Bridge's value for [key]; null means the key is absent.
  /// Must not call [SharedStateSync.set].
  Future<void> applyRemote(String key, Object? value);

  Future<void> rollback(String key, Object? previous) =>
      applyRemote(key, previous);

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
///   ([localOwnerKey]). Only the owning Bridge can restore its archived settings,
///   so nothing one Bridge sent, or caused, reaches another.
class SharedStateSync {
  /// The app-wide instance, for the stores that are plain helpers.
  static SharedStateSync? instance;

  static const seededStoreIdsKey = 'shared_state_seeded_store_ids_v1';

  /// [BridgeService.bridgeIdentity] of the Bridge the local copies belong to.
  static const localOwnerKey = 'shared_state_local_owner_v1';

  /// Where [BridgeService.savePreferences] keeps the URL connected to last.
  static const _lastBridgeUrlKey = 'bridge_url';

  static const _archives = 'shared_state_inactive_v1';
  static const _ownerEndpoint = 'shared_state_owner_endpoint_v1';
  int _generation = 0;
  bool _transitioning = false;
  String? _announcedOwner;
  String? _announcedEndpoint;
  String? _initialEndpoint;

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

  // Snapshot the owner's copies before an unannounced socket can cause
  // local writes. Keep it through a failed handshake for late saves.
  Future<Map<String, Object>?>? _beforeHandshake;

  Future<Map<String, Object>> _capture() async {
    final values = await Future.wait([
      for (final adapter in _adapters.where((a) => a.archiveOnSwitch))
        adapter.readLocal(),
    ]);
    return {for (final map in values) ...map};
  }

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
    final owner = prefs.getString(localOwnerKey);
    _initialEndpoint = owner != null && owner.startsWith('legacy-endpoint:')
        ? owner
        : lastUrl != null &&
              lastUrl.host.isNotEmpty &&
              lastUrl.host != '127.0.0.1'
        ? bridgeEndpointIdentity(lastUrl)
        : null;
    _readySub = bridge.sharedStateReady.listen(_onReady);
    _messageSub = bridge.sharedStateMessages.listen(_onMessage);
    _connectionSub = bridge.connectionStatus.listen((status) {
      if (status == BridgeConnectionState.connected) {
        if (_boundEpoch != _bridge.connectionEpoch) {
          // A previous bind can still be clearing another peer's values.
          // In that case use the serialized copies instead of a stale read.
          if (!_transitioning && _prefs.getString(localOwnerKey) != '') {
            _beforeHandshake ??= _capture().then<Map<String, Object>?>(
              (values) => values,
              onError: (Object _) => null,
            );
          }
          _unannounced = true;
        }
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

  /// The identity is announced by the peer. Scope archives to the endpoint
  /// too, so a different host cannot select a previous owner's settings.
  void _bind(String identity) {
    _boundEpoch = _bridge.connectionEpoch;
    _unannounced = false;
    final before = _beforeHandshake;
    _beforeHandshake = null;
    final excluded = Set.of(_unattributed);
    _unattributed.clear();
    final endpoint = _bridge.endpointBridgeIdentity;
    final last = _announcedOwner ?? _prefs.getString(localOwnerKey);
    final lastEndpoint =
        _announcedEndpoint ??
        _prefs.getString(_ownerEndpoint) ??
        _initialEndpoint;
    if (!_matches(last, lastEndpoint, identity, endpoint)) {
      _pending.clear();
      _storeId = null;
    }
    _announcedOwner = identity;
    _announcedEndpoint = endpoint;
    final generation = ++_generation;
    _transitioning = true;
    _work = _work
        .then((_) async {
          if (_disposed) return;
          // A queued transition may have failed. Only use committed ownership.
          final owner = _prefs.getString(localOwnerKey);
          final previous = _prefs.getString(_ownerEndpoint) ?? _initialEndpoint;
          if (!_matches(owner, previous, identity, endpoint)) {
            await _switchCopies(
              owner,
              previous,
              identity,
              endpoint,
              excluded,
              await before,
            );
          }
          if (endpoint != null) {
            await _save(_ownerEndpoint, endpoint);
            await _save(
              'shared_state_url_owner_v1:${jsonEncode(endpoint)}',
              identity,
            );
          }
          await _save(localOwnerKey, identity);
        })
        .catchError((Object _) {
          if (generation != _generation) return;
          _active = false;
          _announcedOwner = '';
          _pending.clear();
        })
        .whenComplete(() {
          if (generation == _generation) _transitioning = false;
        });
  }

  bool _matches(
    String? owner,
    String? previous,
    String identity,
    String? endpoint,
  ) =>
      owner == null ||
      ((owner == identity || owner == endpoint) &&
          (previous == null || previous == endpoint));

  Future<void> _save(String key, String value) async {
    if (_prefs.getString(key) == value) return;
    if (!await _prefs.setString(key, value)) {
      await _prefs.reload();
      throw StateError('Could not save shared state');
    }
  }

  Future<void> _switchCopies(
    String? owner,
    String? previousEndpoint,
    String identity,
    String? endpoint,
    Set<String> excluded,
    Map<String, Object>? before,
  ) async {
    final archives = <String, dynamic>{};
    final raw = jsonDecode(_prefs.getString(_archives) ?? '{}');
    if (raw is Map<String, dynamic>) archives.addAll(raw);
    final target = jsonEncode([endpoint, identity]);
    final legacy = jsonEncode([endpoint, endpoint]);
    final incoming = endpoint == null
        ? null
        : archives[target] ?? archives[legacy];
    final urlOwnerKey = 'shared_state_url_owner_v1:${jsonEncode(endpoint)}';
    final urlOwner = _prefs.getString(urlOwnerKey);
    final adapters = List.of(_adapters);
    final outgoing = before ?? await _capture();
    if (before == null) {
      outgoing.removeWhere((key, _) => excluded.contains(key));
    }
    if (owner != null && owner.isNotEmpty) {
      final key = jsonEncode([previousEndpoint, owner]);
      archives.remove(key);
      if (outgoing.isNotEmpty) archives[key] = outgoing;
    }
    // Retain the restore source through a crash or a failed adapter write.
    // The next departure replaces it. An older endpoint-only record may
    // migrate once, never again to another identity.
    if (incoming != null) {
      archives.remove(legacy);
      archives.remove(target);
      archives[target] = incoming;
    }
    // Bound device storage even if a peer changes identity on every connect.
    while (archives.length > 12 ||
        (archives.isNotEmpty &&
            utf8.encode(jsonEncode(archives)).length > 4194304)) {
      archives.remove(archives.keys.first);
    }
    await _save(_archives, jsonEncode(archives));
    await _save(localOwnerKey, '');
    for (final adapter in adapters) {
      if (adapter.scopedByUrl &&
          (urlOwner == identity || urlOwner == endpoint)) {
        continue;
      }
      await adapter.clearLocal();
      if (!adapter.archiveOnSwitch || incoming is! Map<String, dynamic>) {
        continue;
      }
      for (final entry in incoming.entries) {
        if (adapter.owns(entry.key)) {
          await adapter.applyRemote(entry.key, entry.value);
        }
      }
    }
  }

  /// Drops the writes made on a connection that ended before its Bridge
  /// announced itself, and the local values they left.
  void _discardUnattributed() {
    if (_unattributed.isEmpty) return;
    final before = _beforeHandshake;
    final keys = _unattributed.toList();
    _unattributed.clear();
    keys.forEach(_pending.remove);
    _work = _work.then((_) async {
      if (_disposed) return;
      final original = await before;
      for (final adapter in List.of(_adapters)) {
        for (final key in keys.where(adapter.owns)) {
          try {
            await adapter.rollback(key, original?[key]);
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
