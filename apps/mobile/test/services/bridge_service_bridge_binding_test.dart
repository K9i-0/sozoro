import 'dart:convert';

import 'package:ccpocket/models/claude_project_trust.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

const _queueKey = 'bridge_offline_pending_messages_v1';
const _originField = '_ccpocketOriginBridgeInstanceId';

/// One run of the app: a [BridgeService] whose sockets end in memory.
class _AppRun {
  _AppRun() {
    service = BridgeService(
      channelFactory: (uri) {
        final (client, server) = fakes();
        final received = this.received[uri.host] = [];
        server.events.listen((event) {
          if (event is TextDataReceived) {
            received.add(jsonDecode(event.text) as Map<String, dynamic>);
          }
        });
        sockets[uri.host] = server;
        return AdapterWebSocketChannel(client);
      },
    );
    addTearDown(service.dispose);
  }

  late final BridgeService service;
  final received = <String, List<Map<String, dynamic>>>{};
  final sockets = <String, WebSocket>{};

  /// Connect to [host]. The Bridge there announces [instanceId]; an older
  /// one announces none.
  Future<void> connect(String host, {String? instanceId}) async {
    final open = service.connectionStatus.firstWhere(
      (state) => state == BridgeConnectionState.connected,
    );
    service.connect('ws://$host:8765?token=key');
    await open;
    announce(host, instanceId: instanceId);
    await _settle();
  }

  void announce(String host, {String? instanceId}) => sockets[host]!.sendText(
    jsonEncode({
      'type': 'session_list',
      'sessions': <Object>[],
      'bridgeInstanceId': ?instanceId,
    }),
  );

  Future<void> loseConnection(String host) async {
    await sockets[host]!.close(4000, 'network lost');
    await _settle();
  }

  List<Map<String, dynamic>> got(String host, String type) => [
    for (final message in received[host] ?? const <Map<String, dynamic>>[])
      if (message['type'] == type) message,
  ];
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('an approval goes out on its connection or not at all', () async {
    final run = _AppRun();
    final approval = ClientMessage.trustClaudeProject(
      const ClaudeTrustTarget(projectPath: '/work'),
      fingerprint: 'f',
      requestId: 'r1',
    );
    await run.connect('mine', instanceId: 'bridge-mine');
    final epoch = run.service.connectionEpoch;
    expect(run.service.sendOnConnection(approval, epoch: epoch), isTrue);
    await _settle();
    expect(run.got('mine', approval.type), hasLength(1));

    await run.loseConnection('mine');
    expect(run.service.sendOnConnection(approval, epoch: epoch), isFalse);
    await run.connect('other', instanceId: 'bridge-other');
    expect(run.service.sendOnConnection(approval, epoch: epoch), isFalse);
    await _settle();
    expect(run.got('other', approval.type), isEmpty);
  });

  group('queued requests belong to one Bridge', () {
    test(
      'a start queued offline is sent to its Bridge after a restart',
      () async {
        final first = _AppRun();
        await first.connect('mine', instanceId: 'bridge-mine');
        await first.loseConnection('mine');
        first.service.send(ClientMessage.start('/work', requestId: 'r1'));
        await _settle();
        final prefs = await SharedPreferences.getInstance();
        expect(
          jsonDecode(prefs.getStringList(_queueKey)!.single),
          containsPair(_originField, 'bridge-mine'),
        );
        first.service.dispose();

        final second = _AppRun();
        await second.connect('mine', instanceId: 'bridge-mine');

        final start = second.got('mine', 'start').single;
        expect(start['requestId'], 'r1');
        expect(start.containsKey(_originField), isFalse);
      },
    );

    test('a start made before its Bridge announced itself is sent', () async {
      final run = _AppRun();
      final open = run.service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      run.service.connect('ws://mine:8765?token=key');
      await open;
      run.service.send(ClientMessage.start('/work', requestId: 'r1'));
      await _settle();
      expect(run.got('mine', 'start'), isEmpty);

      run.announce('mine', instanceId: 'bridge-mine');
      await _settle();

      expect(run.got('mine', 'start'), hasLength(1));
    });

    test('a start queued for one Bridge is not sent to another', () async {
      final first = _AppRun();
      await first.connect('mine', instanceId: 'bridge-mine');
      await first.loseConnection('mine');
      first.service.send(
        ClientMessage.start('/work', initialPrompt: 'secret', requestId: 'r1'),
      );
      await _settle();
      first.service.dispose();

      final second = _AppRun();
      await second.connect('other', instanceId: 'bridge-other');

      expect(second.got('other', 'start'), isEmpty);
      // Dropped, as on a Bridge switch within one run.
      expect(second.service.offlinePendingActions, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(_queueKey), isNull);
    });

    test('an unanswered resume is not sent to another Bridge', () async {
      final first = _AppRun();
      await first.connect('other', instanceId: 'bridge-other');
      first.service.resumeSession(
        'session-1',
        '/work',
        permissionMode: 'bypassPermissions',
        sandboxMode: 'off',
        provider: 'claude',
      );
      await _settle();
      expect(first.got('other', 'resume_session'), hasLength(1));
      first.service.dispose();

      final second = _AppRun();
      await second.connect('mine', instanceId: 'bridge-mine');

      expect(second.got('mine', 'resume_session'), isEmpty);
    });

    test('a rename and a queued-input edit stay with their Bridge', () async {
      final first = _AppRun();
      await first.connect('other', instanceId: 'bridge-other');
      await first.loseConnection('other');
      first.service.send(
        ClientMessage.renameSession(sessionId: 's1', name: 'Renamed'),
      );
      first.service.send(
        ClientMessage.cancelQueuedInput(sessionId: 's1', itemId: 'q1'),
      );
      await _settle();
      first.service.dispose();

      final second = _AppRun();
      await second.connect('mine', instanceId: 'bridge-mine');

      expect(second.got('mine', 'rename_session'), isEmpty);
      expect(second.got('mine', 'cancel_queued_input'), isEmpty);
    });

    test('a request stored without its Bridge is dropped', () async {
      SharedPreferences.setMockInitialValues({
        _queueKey: [
          jsonEncode({
            'type': 'start',
            'projectPath': '/work',
            'initialPrompt': 'queued by an older version',
            'requestId': 'r1',
          }),
          jsonEncode({
            'type': 'input',
            'text': 'hello',
            'sessionId': 's1',
            'clientMessageId': 'c1',
          }),
        ],
      });

      final run = _AppRun();
      await run.connect('other', instanceId: 'bridge-other');

      expect(run.got('other', 'start'), isEmpty);
      expect(run.service.offlinePendingActions, isEmpty);
      // An input without its Bridge keeps going to the first one, as before.
      expect(run.got('other', 'input'), hasLength(1));
    });

    test('a Bridge that announces its id later still gets its start', () async {
      // Bridges before 1.88.1 name themselves only in a later message.
      final first = _AppRun();
      await first.connect('mine');
      first.sockets['mine']!.sendText(
        jsonEncode({
          'type': 'prompt_history_status',
          'bridgeInstanceId': 'bridge-mine',
          'revision': 0,
          'entryCount': 0,
        }),
      );
      await _settle();
      await first.loseConnection('mine');
      first.service.send(ClientMessage.start('/work', requestId: 'r1'));
      await _settle();
      first.service.dispose();

      final second = _AppRun();
      await second.connect('mine');
      // Not sent while the Bridge could still turn out to be another one.
      expect(second.got('mine', 'start'), isEmpty);
      second.sockets['mine']!.sendText(
        jsonEncode({
          'type': 'prompt_history_status',
          'bridgeInstanceId': 'bridge-mine',
          'revision': 0,
          'entryCount': 0,
        }),
      );
      await _settle();

      expect(second.got('mine', 'start'), hasLength(1));
    });

    test(
      'an instance id cannot pass for the endpoint of another Bridge',
      () async {
        // An older Bridge is known by its endpoint.
        final first = _AppRun();
        await first.connect('mine');
        await first.loseConnection('mine');
        await first.service.queueInput(
          ClientMessage.input(
            'for mine',
            sessionId: 's1',
            clientMessageId: 'c1',
          ),
        );
        first.service.send(ClientMessage.start('/work', requestId: 'r1'));
        await _settle();
        first.service.dispose();

        final second = _AppRun();
        await second.connect(
          'other',
          instanceId: 'legacy-endpoint:ws://mine:8765/',
        );

        expect(second.got('other', 'input'), isEmpty);
        expect(second.got('other', 'start'), isEmpty);
      },
    );
  });

  group('bridgeIdentity', () {
    test('is the announced instance id, known after session_list', () async {
      final run = _AppRun();
      final open = run.service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      run.service.connect('ws://mine:8765?token=key');
      await open;
      expect(run.service.bridgeIdentity, isNull);

      run.announce('mine', instanceId: 'bridge-mine');
      await _settle();
      expect(run.service.bridgeIdentity, 'bridge-mine');

      // A Bridge does not become another one while connected.
      run.announce('mine', instanceId: 'bridge-other');
      await _settle();
      expect(run.service.bridgeIdentity, 'bridge-mine');

      run.service.disconnect();
      expect(run.service.bridgeIdentity, isNull);
    });

    test('is the endpoint for a Bridge that announces no id', () async {
      final run = _AppRun();
      await run.connect('mine');
      expect(run.service.bridgeIdentity, 'legacy-endpoint:ws://mine:8765/');
      expect(run.service.endpointBridgeIdentity, run.service.bridgeIdentity);

      await run.connect('other', instanceId: 'legacy-endpoint:ws://mine:8765/');
      expect(run.service.bridgeIdentity, 'legacy-endpoint:ws://other:8765/');
    });

    test('is the route for an endpoint reached through a tunnel', () async {
      final run = _AppRun();
      String? route = 'ssh:a';
      run.service.endpointRouteResolver = (url) =>
          url.host == 'tunnel' ? route : null;
      await run.connect('tunnel');
      expect(run.service.bridgeIdentity, 'legacy-endpoint:ssh:a');

      // The tunnel going away does not rename the connection that used it.
      route = null;
      expect(run.service.endpointBridgeIdentity, 'legacy-endpoint:ssh:a');

      // An announced id leaves the endpoint as it is.
      route = 'ssh:b';
      await run.connect('tunnel', instanceId: 'bridge-mine');
      expect(run.service.bridgeIdentity, 'bridge-mine');
      expect(run.service.endpointBridgeIdentity, 'legacy-endpoint:ssh:b');

      // The route of the previous connection is not carried over.
      await run.connect('direct', instanceId: 'bridge-mine');
      expect(
        run.service.endpointBridgeIdentity,
        'legacy-endpoint:ws://direct:8765/',
      );
    });
  });
}
