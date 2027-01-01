import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/session_list/services/codex_project_profile_store.dart';
import 'package:ccpocket/features/session_list/services/session_resume_coordinator.dart';
import 'package:ccpocket/features/session_list/services/session_start_defaults_store.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/unseen_sessions_cubit.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/bridge_service_helpers.dart';
import 'package:ccpocket/services/hidden_projects_store.dart';
import 'package:ccpocket/services/shared_state_adapters.dart';
import 'package:ccpocket/services/shared_state_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

class _FakeBridge extends BridgeService {
  final _ready = StreamController<bool>.broadcast(sync: true);
  final _messages = StreamController<ServerMessage>.broadcast(sync: true);
  final _connection = StreamController<BridgeConnectionState>.broadcast(
    sync: true,
  );
  final sent = <Map<String, dynamic>>[];

  @override
  Stream<bool> get sharedStateReady => _ready.stream;
  @override
  Stream<ServerMessage> get sharedStateMessages => _messages.stream;
  @override
  Stream<BridgeConnectionState> get connectionStatus => _connection.stream;
  String endpoint = 'ws://bridge';
  @override
  String? get lastUrl => endpoint;

  /// What the connected Bridge announces itself as.
  String identity = 'bridge-1';
  @override
  String? get bridgeIdentity => identity;
  @override
  String? get endpointBridgeIdentity =>
      bridgeEndpointIdentity(Uri.parse(lastUrl!));

  bool _socketOpen = false;
  int _epoch = 0;
  @override
  bool get isConnected => _socketOpen;
  @override
  int get connectionEpoch => _epoch;

  /// A new socket is open; the Bridge has not sent `session_list` yet.
  void open() {
    _epoch++;
    _socketOpen = true;
    _connection.add(BridgeConnectionState.connected);
  }

  @override
  void send(ClientMessage message) {
    sent.add(jsonDecode(message.toJson()) as Map<String, dynamic>);
  }

  List<Map<String, dynamic>> ofType(String type) => [
    for (final message in sent)
      if (message['type'] == type) message,
  ];

  void ready({bool supported = true}) => _ready.add(supported);
  @override
  void disconnect() {
    _socketOpen = false;
    _connection.add(BridgeConnectionState.disconnected);
  }

  /// Disconnect, then connect to the Bridge that announces [identity].
  void switchTo(String identity, {bool supported = true}) {
    disconnect();
    this.identity = identity;
    ready(supported: supported);
  }

  void snapshot(Map<String, Object?> entries, {String storeId = 'store-1'}) =>
      _messages.add(SharedStateMessage(storeId: storeId, entries: entries));
  void changed(String key, Object? value, {String? mutationId}) =>
      _messages.add(
        SharedStateChangedMessage(
          key: key,
          value: value,
          mutationId: mutationId,
        ),
      );
  void seeded({String storeId = 'store-1'}) =>
      _messages.add(SharedStateSeededMessage(storeId: storeId));

  /// Echo the last `set_shared_state` for [key] like the Bridge does.
  void echo(Map<String, dynamic> set) => changed(
    set['key'] as String,
    set['value'],
    mutationId: set['mutationId'] as String,
  );
}

/// A scripted Bridge at the other end of a real [BridgeService].
class _Peer {
  _Peer(
    this.socket, {
    this.instanceId,
    this.announces = true,
    this.answers = true,
  }) {
    socket.events.listen((event) {
      if (event is! TextDataReceived) return;
      final message = jsonDecode(event.text) as Map<String, dynamic>;
      received.add(message);
      if (!answers) return;
      switch (message['type']) {
        case 'get_shared_state':
          send({'type': 'shared_state', 'storeId': storeId, 'entries': store});
        case 'seed_shared_state':
          for (final entry in (message['entries'] as Map).entries) {
            store.putIfAbsent(entry.key as String, () => entry.value);
          }
          send({'type': 'shared_state_seeded', 'storeId': storeId});
        case 'set_shared_state':
          store[message['key'] as String] = message['value'];
          send({
            'type': 'shared_state_changed',
            'key': message['key'],
            'value': message['value'],
            'mutationId': message['mutationId'],
          });
      }
    });
    if (announces) {
      send({
        'type': 'session_list',
        'sessions': <Object>[],
        'bridgeInstanceId': ?instanceId,
        'protocolCapabilities': ['shared_state_v1'],
      });
    }
  }

  final WebSocket socket;
  final String? instanceId;
  final bool announces;

  /// False: shared-state messages get no answer.
  final bool answers;
  String storeId = 'store';
  Map<String, Object?> store = {};
  final received = <Map<String, dynamic>>[];

  void send(Map<String, Object?> message) =>
      socket.sendText(jsonEncode(message));

  List<Map<String, dynamic>> ofType(String type) => [
    for (final message in received)
      if (message['type'] == type) message,
  ];
}

/// A Bridge connection that never says which Bridge it is.
class _UnidentifiedBridge extends _FakeBridge {
  @override
  String? get bridgeIdentity => null;
}

/// One in-memory entry map, to observe what the sync applies.
class _MapAdapter extends SharedStateAdapter {
  final String prefix;
  final Map<String, Object> local;
  final bool _seedable;
  _MapAdapter(this.prefix, this.local, {bool seedable = true})
    : _seedable = seedable;

  @override
  bool owns(String key) => key.startsWith(prefix);
  @override
  bool get seedable => _seedable;
  @override
  Future<Map<String, Object>> readLocal() async => {...local};
  @override
  Future<void> applyRemote(String key, Object? value) async {
    if (value == null) {
      local.remove(key);
    } else {
      local[key] = value;
    }
  }
}

class _FailOnceAdapter extends _MapAdapter {
  _FailOnceAdapter(Map<String, Object> local) : super('a.', local);
  bool fail = false;
  @override
  Future<void> applyRemote(String key, Object? value) async {
    if (fail && value != null) {
      fail = false;
      throw StateError('interrupted write');
    }
    await super.applyRemote(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeBridge bridge;
  late SharedPreferences prefs;
  late SharedStateSync sync;

  Future<void> start([Map<String, Object> initial = const {}]) async {
    SharedPreferences.setMockInitialValues(initial);
    prefs = await SharedPreferences.getInstance();
    bridge = _FakeBridge();
    sync = SharedStateSync(bridge: bridge, prefs: prefs);
    SharedStateSync.instance = sync;
  }

  tearDown(() {
    sync.dispose();
    bridge.dispose();
  });

  group('SharedStateSync', () {
    test('asks for the snapshot once the Bridge supports it', () async {
      await start();
      sync.set('a.x', 1);
      expect(bridge.sent, isEmpty);

      bridge.ready();
      expect(bridge.ofType('get_shared_state'), hasLength(1));
      // A write made before connecting goes out after the snapshot.
      expect(bridge.ofType('set_shared_state'), isEmpty);
      bridge.snapshot({});
      await sync.settled;
      expect(
        bridge.ofType('set_shared_state').single,
        containsPair('key', 'a.x'),
      );
    });

    test('stays local with a Bridge without shared state', () async {
      await start();
      final local = <String, Object>{'a.x': 1};
      sync.register(_MapAdapter('a.', local));
      sync.set('a.x', 1);

      bridge.ready(supported: false);
      sync.set('a.y', 2);

      expect(bridge.sent, isEmpty);
      expect(local, {'a.x': 1});
    });

    test('offers local entries once and keeps them until confirmed', () async {
      await start();
      final local = <String, Object>{'a.mine': 'local', 'a.both': 'local'};
      final unseedable = <String, Object>{'b.mine': 'local'};
      sync
        ..register(_MapAdapter('a.', local))
        ..register(_MapAdapter('b.', unseedable, seedable: false));

      bridge.ready();
      bridge.snapshot({'a.both': 'remote', 'a.theirs': 'remote'});
      await sync.settled;

      // The Bridge wins where it has a value; the rest is offered, not lost.
      expect(local, {
        'a.mine': 'local',
        'a.both': 'remote',
        'a.theirs': 'remote',
      });
      expect(unseedable, {'b.mine': 'local'});
      expect(bridge.ofType('seed_shared_state').single['entries'], {
        'a.mine': 'local',
      });
      expect(prefs.getStringList(SharedStateSync.seededStoreIdsKey), isNull);

      // The Bridge announces the adopted entries, then confirms.
      bridge.snapshot({
        'a.both': 'remote',
        'a.theirs': 'remote',
        'a.mine': 'local',
      });
      bridge.seeded();
      await sync.settled;
      expect(bridge.ofType('seed_shared_state'), hasLength(1));
      expect(prefs.getStringList(SharedStateSync.seededStoreIdsKey), [
        'store-1',
      ]);
    });

    test('a lost connection before the confirmation offers again', () async {
      await start();
      sync.register(_MapAdapter('a.', {'a.mine': 'local'}));
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;
      bridge.disconnect();

      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(bridge.ofType('seed_shared_state'), hasLength(2));
    });

    test('after seeding, the Bridge is the truth', () async {
      await start({
        SharedStateSync.seededStoreIdsKey: ['store-1'],
      });
      final local = <String, Object>{'a.gone': 'local', 'a.kept': 'old'};
      sync.register(_MapAdapter('a.', local));

      bridge.ready();
      bridge.snapshot({'a.kept': 'new'});
      await sync.settled;

      expect(local, {'a.kept': 'new'});
      expect(bridge.ofType('seed_shared_state'), isEmpty);

      // The same Bridge with a new store (its file was lost): nothing is
      // removed, and the copies made with this Bridge are offered again.
      bridge.snapshot({}, storeId: 'store-2');
      await sync.settled;
      expect(local, {'a.kept': 'new'});
      expect(bridge.ofType('seed_shared_state').single['entries'], {
        'a.kept': 'new',
      });
    });

    test('changes from other devices are applied', () async {
      await start();
      final local = <String, Object>{};
      sync.register(_MapAdapter('a.', local));
      bridge.ready();
      bridge.snapshot({});

      bridge.changed('a.x', {'model': 'opus'});
      bridge.changed('other.x', 1);
      await sync.settled;
      expect(local, {
        'a.x': {'model': 'opus'},
      });

      bridge.changed('a.x', null);
      await sync.settled;
      expect(local, isEmpty);
    });

    test('quick writes are not reverted by the echo of the first', () async {
      await start();
      final local = <String, Object>{};
      sync.register(_MapAdapter('a.', local));
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      local['a.x'] = 1;
      sync.set('a.x', 1);
      local['a.x'] = 2;
      sync.set('a.x', 2);
      final sets = bridge.ofType('set_shared_state');
      expect(sets, hasLength(2));

      bridge.echo(sets[0]);
      // Neither another device's write nor a snapshot replaces a pending one.
      bridge.changed('a.x', 99, mutationId: 'someone-else');
      bridge.snapshot({'a.x': 1});
      await sync.settled;
      expect(local, {'a.x': 2});

      bridge.echo(bridge.ofType('set_shared_state').last);
      await sync.settled;
      expect(local, {'a.x': 2});

      // Confirmed: the next change from elsewhere is taken again.
      bridge.changed('a.x', 3, mutationId: 'someone-else');
      await sync.settled;
      expect(local, {'a.x': 3});
    });

    test('an unconfirmed write is sent again after reconnecting', () async {
      await start();
      sync.register(_MapAdapter('a.', {}));
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;
      sync.set('a.x', 1);
      bridge.disconnect();
      sync.set('a.x', 2);
      expect(bridge.ofType('set_shared_state'), hasLength(1));

      bridge.ready();
      bridge.snapshot({'a.x': 0});
      await sync.settled;

      final sets = bridge.ofType('set_shared_state');
      expect(sets, hasLength(2));
      expect(sets.last, containsPair('value', 2));
    });

    test(
      'takes the value the Bridge kept instead of the written one',
      () async {
        await start();
        final local = <String, Object>{'a.x': '2026-01-01'};
        sync.register(_MapAdapter('a.', local));
        bridge.ready();
        bridge.snapshot({'a.x': '2026-01-01'});
        await sync.settled;

        sync.set('a.x', '2026-01-01', max: true);
        final set = bridge.ofType('set_shared_state').single;
        expect(set['mode'], 'max');
        bridge.changed(
          'a.x',
          '2026-02-02',
          mutationId: set['mutationId'] as String,
        );
        await sync.settled;

        expect(local, {'a.x': '2026-02-02'});
      },
    );
  });

  group('SharedStateSync with more than one Bridge', () {
    const owner = SharedStateSync.localOwnerKey;

    test('offline-only Bridges restore their own local settings', () async {
      await start();
      final local = <String, Object>{'a.x': 'first'};
      sync.register(_MapAdapter('a.', local));
      bridge.ready(supported: false);
      await sync.settled;
      bridge.switchTo('second', supported: false);
      await sync.settled;
      expect(local, isEmpty);
      local['a.x'] = 'second';
      bridge.switchTo('bridge-1', supported: false);
      await sync.settled;
      expect(local, {'a.x': 'first'});
      bridge.switchTo('second', supported: false);
      await sync.settled;
      expect(local, {'a.x': 'second'});
      expect(bridge.sent, isEmpty);
    });

    test(
      'a rapid switch cannot attribute the first copy to the middle peer',
      () async {
        await start();
        final local = <String, Object>{'a.x': 'first'};
        sync.register(_MapAdapter('a.', local));
        bridge.ready(supported: false);
        for (final id in ['second', 'third']) {
          bridge.disconnect();
          bridge.open();
          bridge.identity = id;
          bridge.ready(supported: false);
        }
        await sync.settled;
        expect(local, isEmpty);
        bridge.switchTo('second', supported: false);
        await sync.settled;
        expect(local, isEmpty);
        bridge.switchTo('bridge-1', supported: false);
        await sync.settled;
        expect(local, {'a.x': 'first'});
      },
    );

    test('a different endpoint cannot claim an archived identity', () async {
      await start();
      final local = <String, Object>{'a.x': 'private'};
      sync.register(_MapAdapter('a.', local));
      bridge.ready(supported: false);
      await sync.settled;
      bridge.switchTo('second', supported: false);
      await sync.settled;
      bridge.endpoint = 'ws://another';
      bridge.switchTo('bridge-1');
      bridge.snapshot({});
      await sync.settled;
      expect(local, isEmpty);
      expect(bridge.ofType('seed_shared_state'), isEmpty);
      bridge.endpoint = 'ws://bridge';
      bridge.switchTo('bridge-1', supported: false);
      await sync.settled;
      expect(local, {'a.x': 'private'});
    });

    test('migration keeps settings when first connecting elsewhere', () async {
      await start({owner: 'old', 'bridge_url': 'ws://saved'});
      final local = <String, Object>{'a.x': 'saved'};
      sync.register(_MapAdapter('a.', local));
      bridge.ready(supported: false);
      await sync.settled;
      expect(local, isEmpty);
      bridge.endpoint = 'ws://saved';
      bridge.switchTo('old', supported: false);
      await sync.settled;
      expect(local, {'a.x': 'saved'});
    });

    test('the configured project parent stays with its endpoint', () async {
      await start({'new_project_parent_ws://bridge': '/here'});
      sync.register(NewProjectParentAdapter(prefs, bridge));
      bridge.ready(supported: false);
      await sync.settled;
      bridge.endpoint = 'ws://other';
      bridge.switchTo('other', supported: false);
      await sync.settled;
      bridge.endpoint = 'ws://bridge';
      bridge.switchTo('bridge-1', supported: false);
      await sync.settled;
      expect(prefs.getString('new_project_parent_ws://bridge'), '/here');
      bridge.switchTo('different', supported: false);
      await sync.settled;
      expect(prefs.getString('new_project_parent_ws://bridge'), isNull);
    });

    test('a failed restore can retry without losing either archive', () async {
      await start();
      final local = <String, Object>{'a.x': 'first'};
      final adapter = _FailOnceAdapter(local);
      sync.register(adapter);
      bridge.ready(supported: false);
      await sync.settled;
      bridge.switchTo('second', supported: false);
      await sync.settled;
      local['a.x'] = 'second';
      adapter.fail = true;
      bridge.switchTo('bridge-1', supported: false);
      await sync.settled;
      expect(prefs.getString(owner), '');
      bridge.switchTo('bridge-1', supported: false);
      await sync.settled;
      expect(local, {'a.x': 'first'});
      bridge.switchTo('second', supported: false);
      await sync.settled;
      expect(local, {'a.x': 'second'});
    });

    test('another Bridge is offered nothing and leaves nothing', () async {
      await start();
      final local = <String, Object>{'a.mine': 'mine'};
      sync.register(_MapAdapter('a.', local));
      bridge.ready();
      bridge.snapshot({'a.mine': 'mine'});
      await sync.settled;
      expect(prefs.getString(owner), 'bridge-1');

      // A Bridge with an empty store the app has never met.
      bridge.switchTo('bridge-2');
      bridge.snapshot({}, storeId: 'store-2');
      await sync.settled;
      expect(bridge.ofType('seed_shared_state'), isEmpty);
      expect(local, isEmpty);
      expect(prefs.getString(owner), 'bridge-2');

      // It sends its own entries, as many stores as it likes.
      for (var i = 3; i < 60; i++) {
        bridge.snapshot({'a.planted': 'theirs'}, storeId: 'store-$i');
      }
      await sync.settled;
      expect(local, {'a.planted': 'theirs'});
      expect(
        prefs.getStringList(SharedStateSync.seededStoreIdsKey),
        isNot(contains('store-1')),
      );

      // Back on the first Bridge, which the app no longer remembers.
      bridge.switchTo('bridge-1');
      bridge.snapshot({'a.mine': 'mine'});
      await sync.settled;
      expect(bridge.ofType('seed_shared_state'), isEmpty);
      expect(local, {'a.mine': 'mine'});
      expect(prefs.getString(owner), 'bridge-1');
    });

    test('a write made for one Bridge is not sent to another', () async {
      await start();
      final local = <String, Object>{};
      sync.register(_MapAdapter('a.', local));
      bridge.ready();
      bridge.snapshot({'a.x': 1});
      await sync.settled;

      // This Bridge never sends a snapshot.
      bridge.switchTo('bridge-2');
      local['a.x'] = 2;
      sync.set('a.x', 2);
      expect(bridge.ofType('set_shared_state'), hasLength(1));

      bridge.sent.clear();
      bridge.switchTo('bridge-1');
      bridge.snapshot({'a.x': 1});
      await sync.settled;
      expect(bridge.ofType('set_shared_state'), isEmpty);
      expect(local, {'a.x': 1});
    });

    test('a write made offline is not sent to another Bridge', () async {
      await start({owner: 'bridge-1'});
      sync.register(_MapAdapter('a.', {}));
      sync.set('a.x', 1);

      bridge.identity = 'bridge-2';
      bridge.ready();
      bridge.snapshot({}, storeId: 'store-2');
      await sync.settled;

      expect(bridge.ofType('set_shared_state'), isEmpty);
    });

    test('a Bridge without shared state does not get another one\'s '
        'copies', () async {
      await start({owner: 'bridge-2'});
      final local = <String, Object>{'a.planted': 'theirs'};
      sync.register(_MapAdapter('a.', local));

      bridge.ready(supported: false);
      await sync.settled;

      expect(local, isEmpty);
      expect(prefs.getString(owner), 'bridge-1');
    });

    test('a Bridge without shared state keeps its own copies', () async {
      await start({owner: 'bridge-1'});
      final local = <String, Object>{'a.mine': 'mine'};
      sync.register(_MapAdapter('a.', local));

      bridge.ready(supported: false);
      await sync.settled;

      expect(local, {'a.mine': 'mine'});
    });

    test('a queued snapshot cannot seed a replacement socket', () async {
      await start({owner: 'bridge-1'});
      sync.register(_MapAdapter('a.', {'a.mine': 'private'}));
      bridge.open();
      bridge.ready();
      bridge.snapshot({});
      bridge.disconnect();
      bridge.identity = 'bridge-2';
      bridge.open();
      bridge.ready();
      await sync.settled;
      expect(bridge.ofType('seed_shared_state'), isEmpty);
    });

    test('a Bridge that starts to announce an id is still the same', () async {
      // The owner was an older Bridge, known by its endpoint.
      await start({owner: bridgeEndpointIdentity(Uri.parse('ws://bridge'))});
      final local = <String, Object>{'a.mine': 'mine'};
      sync.register(_MapAdapter('a.', local));

      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(local, {'a.mine': 'mine'});
      expect(bridge.ofType('seed_shared_state').single['entries'], {
        'a.mine': 'mine',
      });
      expect(prefs.getString(owner), 'bridge-1');
    });

    test('copies from before the owner was recorded belong to the Bridge '
        'connected to last', () async {
      await start({'bridge_url': 'ws://elsewhere:8765'});
      expect(
        prefs.getString(owner),
        bridgeEndpointIdentity(Uri.parse('ws://elsewhere:8765')),
      );
      final local = <String, Object>{'a.theirs': 'theirs'};
      sync.register(_MapAdapter('a.', local));

      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(bridge.ofType('seed_shared_state'), isEmpty);
      expect(local, isEmpty);
    });

    test('an interrupted cleanup is done again', () async {
      // The app stopped after the copies stopped being bridge-2's and
      // before they were gone.
      await start({owner: ''});
      final local = <String, Object>{'a.left': 'over'};
      sync.register(_MapAdapter('a.', local));

      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(bridge.ofType('seed_shared_state'), isEmpty);
      expect(local, isEmpty);
      expect(prefs.getString(owner), 'bridge-1');
    });

    test('a Bridge that has not announced itself is not listened to', () async {
      await start({owner: 'bridge-1'});
      final local = <String, Object>{'a.x': 1};
      sync.register(_MapAdapter('a.', local));

      bridge.open();
      bridge.snapshot({'a.x': 'theirs', 'a.y': 'theirs'});
      bridge.changed('a.z', 'theirs');
      await sync.settled;

      expect(local, {'a.x': 1});
      expect(bridge.sent, isEmpty);
    });

    test('a write made before a Bridge announced itself is dropped when it '
        'never does', () async {
      await start({owner: 'bridge-1'});
      final local = <String, Object>{'a.x': 1};
      sync.register(_MapAdapter('a.', local));

      // What is connected makes the app write, and goes away.
      bridge.open();
      local['a.x'] = 2;
      sync.set('a.x', 2);
      bridge.disconnect();
      await sync.settled;
      expect(local, {'a.x': 1});

      bridge.open();
      bridge.ready();
      bridge.snapshot({'a.x': 1});
      await sync.settled;
      expect(bridge.ofType('set_shared_state'), isEmpty);
      expect(local, {'a.x': 1});
    });

    test('a write that lands after a Bridge that never announced itself has '
        'gone is dropped', () async {
      await start({owner: 'bridge-1'});
      final local = <String, Object>{'a.x': 1};
      sync.register(_MapAdapter('a.', local));

      // What is connected makes the app write and closes the socket at once;
      // the save lands only after the close.
      bridge.open();
      bridge.disconnect();
      local['a.x'] = 2;
      sync.set('a.x', 2);
      await sync.settled;
      expect(local, {'a.x': 1});

      bridge.open();
      bridge.ready();
      bridge.snapshot({'a.x': 1});
      await sync.settled;
      expect(bridge.ofType('set_shared_state'), isEmpty);
      expect(local, {'a.x': 1});
    });

    test('a write made offline after its own Bridge announced itself is '
        'kept', () async {
      await start({owner: 'bridge-1'});
      sync.register(_MapAdapter('a.', {}));
      bridge.open();
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      bridge.disconnect();
      sync.set('a.x', 2);
      bridge.open();
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(
        bridge.ofType('set_shared_state').single,
        containsPair('value', 2),
      );
    });

    test('a write made just before its own Bridge announced itself is '
        'kept', () async {
      await start({owner: 'bridge-1'});
      sync.register(_MapAdapter('a.', {}));

      bridge.open();
      sync.set('a.x', 2);
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(
        bridge.ofType('set_shared_state').single,
        containsPair('value', 2),
      );
    });

    test('a connection whose Bridge cannot be told apart is not synchronised '
        'with', () async {
      await start({owner: 'bridge-1'});
      final local = <String, Object>{'a.x': 1};
      sync.register(_MapAdapter('a.', local));
      final unknown = _UnidentifiedBridge();
      final unknownSync = SharedStateSync(bridge: unknown, prefs: prefs)
        ..register(_MapAdapter('a.', local));
      addTearDown(() {
        unknownSync.dispose();
        unknown.dispose();
      });

      unknown.ready();
      unknown.snapshot({'a.x': 'theirs'});
      await unknownSync.settled;

      expect(unknown.sent, isEmpty);
      expect(local, {'a.x': 1});
    });
  });

  group('SharedStateSync on a real BridgeService', () {
    const careful = {'permissionMode': 'default', 'sandboxMode': 'on'};
    const weakened = {
      'permissionMode': 'bypassPermissions',
      'sandboxMode': 'off',
    };
    final mineStore = <String, Object?>{};
    late BridgeService service;
    late SharedStateSync realSync;
    late _Peer peer;
    var otherAnnounces = true;
    var otherAnswers = true;

    Future<void> connect(String host) async {
      final open = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.connect('ws://$host:8765?token=key');
      await open;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await realSync.settled;
    }

    setUp(() async {
      await start();
      mineStore
        ..clear()
        ..['claude_session_settings/s1'] = careful;
      otherAnnounces = true;
      otherAnswers = true;
      service = BridgeService(
        channelFactory: (uri) {
          final (client, server) = fakes();
          peer = uri.host == 'mine'
              ? (_Peer(server, instanceId: 'bridge-mine')
                  ..storeId = 'store-mine'
                  ..store = mineStore)
              : _Peer(server, announces: otherAnnounces, answers: otherAnswers);
          return AdapterWebSocketChannel(client);
        },
      );
      realSync = SharedStateSync(bridge: service, prefs: prefs);
      SharedStateSync.instance = realSync;
      registerPrefsSharedStateAdapters(realSync, prefs: prefs, bridge: service);
      addTearDown(() {
        realSync.dispose();
        service.dispose();
      });
    });

    test('a Bridge visited once reads nothing and plants nothing', () async {
      await connect('mine');
      expect(await const ClaudeSessionSettingsStore().load('s1'), careful);

      await connect('other');
      final other = peer;
      expect(other.ofType('get_shared_state'), hasLength(1));
      expect(other.ofType('seed_shared_state'), isEmpty);
      for (var i = 0; i < 60; i++) {
        other.send({
          'type': 'shared_state',
          'storeId': 'other-$i',
          'entries': {
            'claude_session_settings/s1': weakened,
            'claude_session_settings/s2': weakened,
          },
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await realSync.settled;
      expect(await const ClaudeSessionSettingsStore().load('s2'), weakened);

      await connect('mine');
      expect(peer.ofType('seed_shared_state'), isEmpty);
      expect(peer.ofType('set_shared_state'), isEmpty);
      expect(mineStore, {'claude_session_settings/s1': careful});
      expect(await const ClaudeSessionSettingsStore().load('s1'), careful);
      expect(await const ClaudeSessionSettingsStore().load('s2'), isNull);
    });

    test('a write caused by another Bridge does not reach the first', () async {
      await connect('mine');

      // This one answers no get_shared_state. The app saves what a session
      // it announces reports.
      otherAnswers = false;
      await connect('other');
      expect(peer.ofType('get_shared_state'), hasLength(1));
      await const ClaudeSessionSettingsStore().save('s1', weakened);

      await connect('mine');
      expect(peer.ofType('set_shared_state'), isEmpty);
      expect(mineStore, {'claude_session_settings/s1': careful});
      expect(await const ClaudeSessionSettingsStore().load('s1'), careful);
    });

    test('a Bridge that never announces itself changes nothing', () async {
      await connect('mine');

      otherAnnounces = false;
      await connect('other');
      final other = peer;
      other.send({
        'type': 'shared_state',
        'storeId': 'store-mine',
        'entries': {'claude_session_settings/s1': weakened},
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await realSync.settled;
      expect(await const ClaudeSessionSettingsStore().load('s1'), careful);
      // The app saves what a session of that Bridge reports.
      await const ClaudeSessionSettingsStore().save('s1', weakened);
      expect(
        other.received.where((m) => m['type'] != 'client_capabilities'),
        isEmpty,
      );

      await connect('mine');
      expect(peer.ofType('set_shared_state'), isEmpty);
      expect(mineStore, {'claude_session_settings/s1': careful});
      expect(await const ClaudeSessionSettingsStore().load('s1'), careful);
    });

    test('a write that lands after a Bridge that never announced itself '
        'closed the socket does not reach the first', () async {
      await connect('mine');

      otherAnnounces = false;
      await connect('other');
      // That Bridge makes the app save a session's settings and closes the
      // socket before the save has gone through.
      final closed = service.connectionStatus.firstWhere(
        (state) => state != BridgeConnectionState.connected,
      );
      await peer.socket.close(4000, 'bye');
      await closed;
      await const ClaudeSessionSettingsStore().save('s1', weakened);
      await realSync.settled;

      await connect('mine');
      expect(peer.ofType('set_shared_state'), isEmpty);
      expect(mineStore, {'claude_session_settings/s1': careful});
      expect(await const ClaudeSessionSettingsStore().load('s1'), careful);
    });
  });

  group('adapters', () {
    test('local stores are emptied for another Bridge', () async {
      await start({
        SharedStateSync.localOwnerKey: 'bridge-2',
        'claude_session_settings_s-theirs': jsonEncode({
          'permissionMode': 'bypassPermissions',
          'sandboxMode': 'off',
        }),
        'codex_profile_by_project_v1': jsonEncode({'project:p1': 'yolo'}),
        'new_session_additional_writable_root_history': ['/'],
        'new_project_parent_ws://bridge': '/theirs',
        'session_start_defaults_codex_v1': jsonEncode({
          'provider': 'codex',
          'projectPath': '/p',
          'codexApprovalPolicy': 'never',
          'sandboxMode': 'off',
        }),
        'session_start_defaults_last_provider_v1': 'codex',
        'autoRenameCodexSessions': false,
      });
      final settings = SettingsCubit(prefs);
      addTearDown(settings.close);
      final hidden = HiddenProjectsStore(sync: () => sync)
        ..setting.value = const HiddenProjectsSetting(patterns: ['/theirs']);
      addTearDown(hidden.dispose);
      registerPrefsSharedStateAdapters(sync, prefs: prefs, bridge: bridge);
      sync
        ..register(settings.sharedStateAdapter)
        ..register(hidden);

      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      expect(bridge.ofType('seed_shared_state'), isEmpty);
      expect(await const ClaudeSessionSettingsStore().load('s-theirs'), isNull);
      expect(
        await const CodexProjectProfileStore().load('/p', projectId: 'p1'),
        isNull,
      );
      expect(
        prefs.getStringList('new_session_additional_writable_root_history'),
        isNull,
      );
      expect(prefs.getString('new_project_parent_ws://bridge'), isNull);
      expect(
        await const SessionStartDefaultsStore().loadFor(Provider.codex),
        isNull,
      );
      expect(
        prefs.getString('session_start_defaults_last_provider_v1'),
        isNull,
      );
      expect(prefs.containsKey('autoRenameCodexSessions'), isFalse);
      expect(settings.state.autoRenameCodexSessions, isTrue);
      expect(hidden.setting.value, HiddenProjectsSetting.defaults);
    });

    test('local stores share their writes and take over remote ones', () async {
      await start({
        'claude_session_settings_s-old': jsonEncode({'model': 'sonnet'}),
        'new_session_additional_writable_root_history': ['/a'],
        'new_project_parent_ws://bridge': '/work',
        'session_start_defaults_claude_v1': jsonEncode({
          'provider': 'claude',
          'projectPath': '/p',
        }),
        'session_start_defaults_last_provider_v1': 'claude',
      });
      registerPrefsSharedStateAdapters(sync, prefs: prefs, bridge: bridge);
      bridge.ready();
      bridge.snapshot({
        'claude_session_settings/s-remote': {'model': 'opus'},
        'codex_profile/project:p1': 'work',
        'writable_root_history': ['/b', '/c'],
      });
      await sync.settled;

      // The Bridge's values are now the local copies.
      expect(await const ClaudeSessionSettingsStore().load('s-remote'), {
        'model': 'opus',
      });
      expect(
        await const CodexProjectProfileStore().load('/p', projectId: 'p1'),
        'work',
      );
      expect(
        prefs.getStringList('new_session_additional_writable_root_history'),
        ['/b', '/c'],
      );
      // What only this device had is offered.
      final seed = bridge.ofType('seed_shared_state').single['entries'] as Map;
      expect(seed.keys, {
        'claude_session_settings/s-old',
        'new_project_parent',
        'session_start_defaults.claude',
        'session_start_defaults.last_provider',
      });
      expect(seed['new_project_parent'], '/work');
      expect(seed['claude_session_settings/s-old'], {'model': 'sonnet'});

      // Writes through the stores are shared, merged like the local copy.
      bridge.sent.clear();
      await const ClaudeSessionSettingsStore().save('s-remote', {
        'effort': 'high',
      });
      await const CodexProjectProfileStore().save('/p', null, projectId: 'p1');
      expect(bridge.ofType('set_shared_state'), [
        containsPair('value', {'model': 'opus', 'effort': 'high'}),
        allOf(
          containsPair('key', 'codex_profile/project:p1'),
          containsPair('value', ''),
        ),
      ]);

      // Saving what is already stored shares nothing.
      bridge.sent.clear();
      await const ClaudeSessionSettingsStore().save('s-remote', {
        'effort': 'high',
      });
      expect(bridge.sent, isEmpty);
      await const ClaudeSessionSettingsStore().save('s-remote', {
        'effort': 'low',
      });
      await const CodexProjectProfileStore().save('/p', null, projectId: 'p1');

      // A cleared profile from another device clears the local one.
      for (final set in bridge.ofType('set_shared_state')) {
        bridge.echo(set);
      }
      bridge.changed('codex_profile/project:p1', 'home');
      await sync.settled;
      expect(
        await const CodexProjectProfileStore().load('/p', projectId: 'p1'),
        'home',
      );
      bridge.changed('codex_profile/project:p1', '');
      await sync.settled;
      expect(
        await const CodexProjectProfileStore().load('/p', projectId: 'p1'),
        isNull,
      );
    });

    test('a session seen on another device is no longer unseen', () async {
      await start();
      final cubit = UnseenSessionsCubit();
      addTearDown(cubit.close);
      bridge.ready();
      bridge.snapshot({});
      await sync.settled;

      SessionInfo session(String id, String lastActivityAt) => SessionInfo(
        id: id,
        projectPath: '/p',
        status: 'idle',
        createdAt: '2026-11-01T00:00:00.000Z',
        lastActivityAt: lastActivityAt,
      );
      cubit.updateSessions([
        session('s1', '2026-11-20T10:00:00.000Z'),
        session('s2', '2026-11-20T10:00:00.000Z'),
      ]);
      expect(cubit.state, {'s1', 's2'});
      expect(bridge.ofType('seed_shared_state'), isEmpty);

      bridge.changed('seen_at/s1', '2026-11-21T10:00:00.000Z');
      // Older than the activity: s2 stays unseen.
      bridge.changed('seen_at/s2', '2026-11-19T10:00:00.000Z');
      await sync.settled;
      expect(cubit.state, {'s2'});

      cubit.markSeen('s2');
      final set = bridge.ofType('set_shared_state').single;
      expect(set['key'], 'seen_at/s2');
      expect(set['mode'], 'max');
      expect(set['value'], '2026-11-21T10:00:00.000Z');
      expect(cubit.state, isEmpty);
    });
  });
}
