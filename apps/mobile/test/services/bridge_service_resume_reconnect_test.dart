import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

const _url = 'ws://192.168.1.20:8765';

void main() {
  final attempts = <Uri>[];
  final servers = <WebSocket>[];
  late BridgeService service;

  /// Sockets that never finish the handshake, like a SYN the OS drops while
  /// the app is in the background.
  BridgeService hangingService({required Duration staleConnectAttemptAge}) =>
      BridgeService(
        staleConnectAttemptAge: staleConnectAttemptAge,
        channelFactory: (uri) {
          attempts.add(uri);
          return AdapterWebSocketChannel(Completer<WebSocket>().future);
        },
      );

  setUp(() {
    attempts.clear();
    servers.clear();
  });
  tearDown(() => service.dispose());

  test('resume replaces a handshake that has been pending too long', () {
    service = hangingService(staleConnectAttemptAge: Duration.zero);
    service.connect(_url);

    service.ensureConnected();

    expect(attempts, hasLength(2));
    expect(service.isConnected, isFalse);
  });

  test('resume leaves a handshake that only just started', () {
    service = hangingService(
      staleConnectAttemptAge: const Duration(minutes: 1),
    );
    service.connect(_url);

    service.ensureConnected();
    service.ensureConnected();

    expect(attempts, hasLength(1));
  });

  test('resume reconnects now instead of waiting for the backoff', () async {
    service = BridgeService(
      channelFactory: (uri) {
        attempts.add(uri);
        final (client, server) = fakes();
        servers.add(server);
        return AdapterWebSocketChannel(client);
      },
    );
    service.connect(_url);
    final reconnecting = service.connectionStatus.firstWhere(
      (state) => state == BridgeConnectionState.reconnecting,
    );
    await servers.last.close(4000, 'restarting');
    await reconnecting.timeout(const Duration(seconds: 2));
    expect(attempts, hasLength(1));

    service.ensureConnected();

    expect(attempts, hasLength(2));
  });

  group('background suspend and resume', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'suspendForBackground closes active socket, blocks reconnects, preserves '
      'URL/sessions/offline queue, and resumeFromBackground reconnects cleanly',
      () async {
        final serverReceived = <String>[];
        service = BridgeService(
          channelFactory: (uri) {
            attempts.add(uri);
            final (client, server) = fakes();
            servers.add(server);
            server.events.listen((event) {
              if (event is TextDataReceived) {
                serverReceived.add(event.text);
              }
            });
            return AdapterWebSocketChannel(client);
          },
        );

        final connected = service.connectionStatus.firstWhere(
          (state) => state == BridgeConnectionState.connected,
        );
        service.connect(_url);
        await connected.timeout(const Duration(seconds: 2));
        expect(attempts, hasLength(1));

        // Seed active session list over the connected socket.
        final sessionsReceived = service.sessionList.firstWhere(
          (list) => list.isNotEmpty,
        );
        servers.last.sendText(
          jsonEncode({
            'type': 'session_list',
            'sessions': [
              {
                'id': 'sess-1',
                'provider': 'claude',
                'projectPath': '/tmp/repo',
                'status': 'running',
                'createdAt': '2026-12-07T00:00:00Z',
                'lastActivityAt': '2026-12-07T00:00:01Z',
              },
            ],
          }),
        );
        await sessionsReceived.timeout(const Duration(seconds: 2));
        expect(service.sessions, hasLength(1));

        // Suspend for background: disconnects cleanly without clearing state.
        final disconnected = service.connectionStatus.firstWhere(
          (state) => state == BridgeConnectionState.disconnected,
        );
        service.suspendForBackground();
        await disconnected.timeout(const Duration(seconds: 2));

        expect(service.isSuspendedForBackground, isTrue);
        expect(service.isBackgroundConnectionPaused, isTrue);
        expect(service.isConnected, isFalse);
        expect(service.lastUrl, _url);
        expect(service.sessions, hasLength(1));

        // Queue an offline input while suspended: preserved in queue without
        // dialing a background socket.
        await service.queueInput(
          ClientMessage.input(
            'hello after resume',
            sessionId: 'sess-1',
            clientMessageId: 'cm-1',
          ),
        );
        final pending = await service.pendingInputMessagesForSession('sess-1');
        expect(pending, hasLength(1));

        // ensureConnected is a no-op while suspended.
        service.ensureConnected();
        expect(attempts, hasLength(1));

        // Waiting beyond the initial reconnect backoff does not trigger a
        // background reconnect storm.
        await Future<void>.delayed(const Duration(milliseconds: 2200));
        expect(attempts, hasLength(1));
        expect(
          service.currentBridgeConnectionState,
          BridgeConnectionState.disconnected,
        );

        // Resume from background immediately reconnects to the preserved URL
        // via reconnecting (not initial connecting) so connected UI stays put.
        final resumeStates = <BridgeConnectionState>[];
        final resumeSub = service.connectionStatus.listen(resumeStates.add);
        addTearDown(resumeSub.cancel);
        final reconnected = service.connectionStatus.firstWhere(
          (state) => state == BridgeConnectionState.connected,
        );
        service.resumeFromBackground();
        expect(service.isSuspendedForBackground, isFalse);
        expect(service.isBackgroundConnectionPaused, isFalse);
        await reconnected.timeout(const Duration(seconds: 2));
        expect(attempts, hasLength(2));
        expect(attempts.last.toString(), _url);
        expect(service.isConnected, isTrue);
        expect(resumeStates, [
          BridgeConnectionState.reconnecting,
          BridgeConnectionState.connected,
        ]);
      },
    );

    test(
      'suspendForBackground cancels an active reconnect backoff timer',
      () async {
        service = BridgeService(
          channelFactory: (uri) {
            attempts.add(uri);
            final (client, server) = fakes();
            servers.add(server);
            return AdapterWebSocketChannel(client);
          },
        );
        service.connect(_url);
        final reconnecting = service.connectionStatus.firstWhere(
          (state) => state == BridgeConnectionState.reconnecting,
        );
        await servers.last.close(4000, 'network severed');
        await reconnecting.timeout(const Duration(seconds: 2));
        expect(attempts, hasLength(1));

        service.suspendForBackground();
        expect(service.isSuspendedForBackground, isTrue);

        // Initial backoff is 2s; wait longer to verify the timer was cancelled.
        await Future<void>.delayed(const Duration(milliseconds: 2300));
        expect(attempts, hasLength(1));
      },
    );

    test('enterBackgroundGrace keeps live socket open, blocks reconnect on OS drop, '
        'and resumeFromBackground reconnects cleanly', () async {
      service = BridgeService(
        channelFactory: (uri) {
          attempts.add(uri);
          final (client, server) = fakes();
          servers.add(server);
          return AdapterWebSocketChannel(client);
        },
      );
      final connected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.connect(_url);
      await connected.timeout(const Duration(seconds: 2));
      expect(attempts, hasLength(1));

      // Enter grace window: live socket remains connected, reconnects blocked.
      service.enterBackgroundGrace();
      expect(service.isBackgroundReconnectBlocked, isTrue);
      expect(service.isSuspendedForBackground, isFalse);
      expect(service.isConnected, isTrue);

      // Simulate Android 17 severing the TCP socket during the 15s grace
      // window (before suspendForBackground fires).
      final disconnected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.disconnected,
      );
      await servers.last.close(4000, 'android background socket drop');
      await disconnected.timeout(const Duration(seconds: 2));
      expect(
        service.currentBridgeConnectionState,
        BridgeConnectionState.disconnected,
      );

      // ensureConnected is blocked during grace, and waiting past the 2s
      // initial reconnect backoff must not dial a new socket.
      service.ensureConnected();
      await Future<void>.delayed(const Duration(milliseconds: 2300));
      expect(attempts, hasLength(1));
      expect(
        service.currentBridgeConnectionState,
        BridgeConnectionState.disconnected,
      );

      // Returning to foreground lifts the block and reconnects immediately.
      final reconnected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.resumeFromBackground();
      expect(service.isBackgroundReconnectBlocked, isFalse);
      await reconnected.timeout(const Duration(seconds: 2));
      expect(attempts, hasLength(2));
      expect(service.isConnected, isTrue);
    });

    test(
      'enterBackgroundGrace cancels an active reconnect backoff timer and '
      'resumeFromBackground without socket drop does not churn live connection',
      () async {
        service = BridgeService(
          channelFactory: (uri) {
            attempts.add(uri);
            final (client, server) = fakes();
            servers.add(server);
            return AdapterWebSocketChannel(client);
          },
        );
        service.connect(_url);
        final reconnecting = service.connectionStatus.firstWhere(
          (state) => state == BridgeConnectionState.reconnecting,
        );
        await servers.last.close(4000, 'transient drop');
        await reconnecting.timeout(const Duration(seconds: 2));
        expect(attempts, hasLength(1));

        service.enterBackgroundGrace();
        expect(
          service.currentBridgeConnectionState,
          BridgeConnectionState.disconnected,
        );
        await Future<void>.delayed(const Duration(milliseconds: 2300));
        expect(attempts, hasLength(1));

        // Resuming reconnects immediately.
        final reconnected = service.connectionStatus.firstWhere(
          (state) => state == BridgeConnectionState.connected,
        );
        service.resumeFromBackground();
        await reconnected.timeout(const Duration(seconds: 2));
        expect(attempts, hasLength(2));

        // Brief grace -> resume while socket stayed healthy keeps same socket.
        service.enterBackgroundGrace();
        expect(service.isConnected, isTrue);
        service.resumeFromBackground();
        expect(service.isBackgroundReconnectBlocked, isFalse);
        expect(attempts, hasLength(2));
        expect(service.isConnected, isTrue);
      },
    );

    test('ensureConnected leaves a fresh resume reconnect handshake intact and '
        'replaces it once stale', () async {
      var callCount = 0;
      service = BridgeService(
        staleConnectAttemptAge: const Duration(milliseconds: 50),
        channelFactory: (uri) {
          attempts.add(uri);
          callCount++;
          if (callCount == 1) {
            final (client, server) = fakes();
            servers.add(server);
            return AdapterWebSocketChannel(client);
          }
          // Subsequent attempts stay pending in handshake.
          return AdapterWebSocketChannel(Completer<WebSocket>().future);
        },
      );
      final connected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.connect(_url);
      await connected.timeout(const Duration(seconds: 2));

      service.suspendForBackground();
      expect(service.isBackgroundConnectionPaused, isTrue);

      // Resume starts a fresh reconnecting handshake.
      service.resumeFromBackground();
      expect(
        service.currentBridgeConnectionState,
        BridgeConnectionState.reconnecting,
      );
      expect(attempts, hasLength(2));

      // Immediate ensureConnected (e.g. from SessionListScreen resume hook)
      // must not cancel the young handshake.
      service.ensureConnected();
      expect(attempts, hasLength(2));

      // Once the attempt ages past staleConnectAttemptAge, ensureConnected
      // replaces it with a fresh dial.
      await Future<void>.delayed(const Duration(milliseconds: 70));
      service.ensureConnected();
      expect(attempts, hasLength(3));
    });

    test('failed resume reconnect stays in reconnecting without flashing '
        'disconnected, while disconnect and bridge switch reset to connecting', () async {
      var failNext = false;
      service = BridgeService(
        channelFactory: (uri) {
          attempts.add(uri);
          if (failNext) {
            return AdapterWebSocketChannel(
              Future<WebSocket>.error(StateError('offline')),
            );
          }
          final (client, server) = fakes();
          servers.add(server);
          return AdapterWebSocketChannel(client);
        },
      );
      final connected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.connect(_url);
      await connected.timeout(const Duration(seconds: 2));

      service.suspendForBackground();
      expect(service.isBackgroundConnectionPaused, isTrue);

      // Resume while offline: transitions directly to reconnecting and stays
      // in reconnecting across handshake failure without emitting disconnected.
      failNext = true;
      final resumeStates = <BridgeConnectionState>[];
      final sub = service.connectionStatus.listen(resumeStates.add);
      addTearDown(sub.cancel);

      service.resumeFromBackground();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        service.currentBridgeConnectionState,
        BridgeConnectionState.reconnecting,
      );
      expect(resumeStates, isNot(contains(BridgeConnectionState.disconnected)));
      expect(resumeStates, isNot(contains(BridgeConnectionState.connecting)));

      // Switching to a different Bridge uses initial connecting state.
      failNext = false;
      final switchStates = <BridgeConnectionState>[];
      final switchSub = service.connectionStatus.listen(switchStates.add);
      addTearDown(switchSub.cancel);
      final switchedConnected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.connect('ws://192.168.1.99:8765');
      await switchedConnected.timeout(const Duration(seconds: 2));
      expect(switchStates.first, BridgeConnectionState.connecting);

      // Explicit disconnect resets state so a later connect uses connecting.
      service.disconnect();
      expect(service.isBackgroundConnectionPaused, isFalse);
      final afterDisconnectStates = <BridgeConnectionState>[];
      final afterSub = service.connectionStatus.listen(
        afterDisconnectStates.add,
      );
      addTearDown(afterSub.cancel);
      final reconnected = service.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      service.connect('ws://192.168.1.99:8765');
      await reconnected.timeout(const Duration(seconds: 2));
      expect(afterDisconnectStates.first, BridgeConnectionState.connecting);
    });
  });
}
