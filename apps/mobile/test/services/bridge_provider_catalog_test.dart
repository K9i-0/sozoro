import 'dart:convert';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/settings/models/provider_model_catalog.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

const _catalog = {
  'model': 'fast',
  'models': [
    {'id': 'fast', 'name': 'Fast'},
    {'id': 'deep', 'name': 'Deep'},
  ],
};

class _Peer {
  _Peer() {
    bridge = BridgeService(
      channelFactory: (_) {
        final (client, server) = fakes();
        socket = server;
        server.events.listen((event) {
          if (event is TextDataReceived) {
            sent.add(jsonDecode(event.text) as Map<String, dynamic>);
          }
        });
        return AdapterWebSocketChannel(client);
      },
    )..connect('ws://127.0.0.1:8766');
  }

  late final BridgeService bridge;
  late WebSocket socket;
  final sent = <Map<String, dynamic>>[];

  List<Map<String, dynamic>> get requests => sent
      .where(
        (m) =>
            m['type'] == 'get_provider_catalog' ||
            m['type'] == 'get_antigravity_catalog',
      )
      .toList();

  Future<void> send(Map<String, Object?> payload) async {
    socket.sendText(jsonEncode(payload));
    await pumpEventQueue();
  }

  Future<void> announce(
    List<String> capabilities, {
    Map<String, Object?>? catalogs,
    List<Map<String, Object?>> sessions = const [],
  }) => send({
    'type': 'session_list',
    'sessions': sessions,
    'protocolVersion': 1,
    'minimumProtocolVersion': 1,
    'protocolCapabilities': capabilities,
    'providerCatalogs': ?catalogs,
  });
}

void main() {
  late _Peer peer;
  late BridgeService bridge;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    peer = _Peer();
    bridge = peer.bridge;
    await pumpEventQueue();
  });
  tearDown(() => bridge.dispose());

  test('legacy Antigravity v1 skips catalogs and v2 uses the old request and response', () async {
    await peer.announce(['antigravity_v1']);
    bridge.requestProviderCatalog(Provider.antigravity);
    expect(bridge.supportsAcpProviders, isFalse);
    expect(peer.requests, isEmpty);
    final answer = bridge.providerCatalogResultsFor(Provider.antigravity).first;
    await peer.announce(['antigravity_v1', 'antigravity_v2']);
    expect(peer.requests.single, {'type': 'get_antigravity_catalog'});
    await peer.send({'type': 'antigravity_catalog', 'catalog': _catalog});
    expect((await answer).catalog?.model, 'fast');
    expect(
      bridge.providerCatalog(Provider.antigravity),
      bridge.antigravityCatalog,
    );
    expect(
      ProviderModelCatalog(bridge).itemsFor(Provider.antigravity).last.label,
      'Deep',
    );
  });

  test(
    'legacy catalog waiters finish on removal and unsupported_message',
    () async {
      const capabilities = ['antigravity_v1', 'antigravity_v2'];
      await peer.announce(capabilities);
      final cancelled = bridge.antigravityCatalogResults.first;
      await peer.announce(['antigravity_v1']);
      expect((await cancelled).error, 'provider_unavailable');
      await peer.announce(capabilities);
      final rejected = bridge.antigravityCatalogResults.first;
      await peer.send({
        'type': 'error',
        'errorCode': 'unsupported_message',
        'message': 'get_antigravity_catalog',
      });
      expect((await rejected).requiresBridgeUpdate, isTrue);
      expect(peer.requests, hasLength(2));
    },
  );

  test('a generic Bridge without a detected CLI starts no probes', () async {
    await peer.announce(
      ['acp_providers_v1'],
      catalogs: {'antigravity': _catalog},
    );
    for (final provider in Provider.values) {
      bridge.requestProviderCatalog(provider);
      expect(bridge.providerCatalog(provider), isNull);
    }
    await pumpEventQueue();
    expect(bridge.supportsAcpProviders, isTrue);
    expect(peer.requests, isEmpty);
  });

  for (final generic in [false, true]) {
    test(
      'queued starts use the negotiated thought level format (generic=$generic)',
      () async {
        for (final level in ['minimal', 'high']) {
          bridge.send(
            ClientMessage.start(
              '/repo',
              provider: 'antigravity',
              model: 'family',
              thoughtLevel: level,
              requestId: level,
            ),
          );
        }
        await peer.announce([
          'antigravity_v1',
          'antigravity_v2',
          if (generic) 'acp_providers_v1',
        ]);
        final starts = peer.sent.where((m) => m['type'] == 'start');
        expect(starts, hasLength(2));
        final minimal = starts.firstWhere((m) => m['requestId'] == 'minimal');
        final high = starts.firstWhere((m) => m['requestId'] == 'high');
        expect(minimal['model'], 'family');
        expect(minimal['effort'], isNull);
        expect(minimal['thoughtLevel'], generic ? 'minimal' : null);
        expect(high['effort'], generic ? null : 'high');
        expect(high['thoughtLevel'], generic ? 'high' : null);
      },
    );
  }

  for (final provider in Provider.optional) {
    final capabilities = [
      'acp_providers_v1',
      provider.requiredBridgeCapability!,
      if (provider == Provider.antigravity) 'antigravity_v2',
    ];
    group(provider.value, () {
      setUp(() => bridge.setEnabledOptInProviders({provider}));

      test('prefetch and an open picker share a correlated request', () async {
        await peer.announce(capabilities);
        final picker = ProviderModelCatalog(bridge);
        final pending = picker.pendingFor(provider)!;
        final answer = pending.results.first;
        pending.request();
        await peer.announce(capabilities);
        final request = peer.requests.single;
        expect(request['type'], 'get_provider_catalog');
        expect(request['provider'], provider.value);
        expect(request['requestId'], isNotEmpty);
        for (final other in ['claude', 'unknown']) {
          await peer.send({
            'type': 'provider_catalog',
            'provider': other,
            'catalog': _catalog,
          });
        }
        expect(bridge.providerCatalog(provider), isNull);
        final legacy = provider == Provider.antigravity
            ? bridge.antigravityCatalogResults.first
            : null;
        await peer.send({
          'type': 'provider_catalog',
          'provider': provider.value,
          'requestId': request['requestId'],
          'catalog': _catalog,
        });
        expect((await answer).items!.map((m) => m.id), ['fast', 'deep']);
        if (legacy != null) expect((await legacy).catalog?.model, 'fast');
        expect(picker.pendingFor(provider), isNull);
        await peer.announce(capabilities);
        expect(peer.requests, hasLength(1));
      });

      test('uses session_list cache immediately and clears it on removal and reconnect', () async {
        await peer.announce(capabilities, catalogs: {provider.value: _catalog});
        expect(bridge.providerCatalog(provider)?.model, 'fast');
        expect(peer.requests, isEmpty);
        bridge.requestProviderCatalog(provider);
        await pumpEventQueue();
        final stale = peer.requests.single;
        final waiter = bridge.providerCatalogResultsFor(provider).first;
        await peer.announce(['acp_providers_v1']);
        expect((await waiter).error, 'provider_unavailable');
        expect(bridge.providerCatalog(provider), isNull);
        await peer.announce(capabilities);
        expect(peer.requests, hasLength(2));
        await peer.send({
          ...stale,
          'type': 'provider_catalog',
          'catalog': _catalog,
        });
        expect(bridge.providerCatalog(provider), isNull);
        await peer.send({
          ...peer.requests.last,
          'type': 'provider_catalog',
          'catalog': _catalog,
        });
        expect(bridge.providerCatalog(provider)?.model, 'fast');
        bridge.connect('ws://127.0.0.1:8767');
        await pumpEventQueue();
        expect(bridge.providerCatalog(provider), isNull);
        await peer.announce(capabilities);
        expect(peer.requests, hasLength(3));
      });

      test('a failed refresh preserves choices and unsupported_message releases waiters', () async {
        await peer.announce(capabilities);
        final answer = bridge.providerCatalogResultsFor(provider).first;
        await peer.send({
          'type': 'error',
          'errorCode': 'unsupported_message',
          'message': 'get_provider_catalog',
        });
        expect((await answer).error, 'unsupported_message');
        await peer.announce(capabilities);
        expect(peer.requests, hasLength(1));
        await peer.announce(capabilities, catalogs: {provider.value: _catalog});
        bridge.requestProviderCatalog(provider);
        await pumpEventQueue();
        final failed = bridge.providerCatalogResultsFor(provider).first;
        await peer.send({
          ...peer.requests.last,
          'type': 'provider_catalog',
          'error': 'CLI unavailable',
        });
        expect((await failed).error, 'CLI unavailable');
        expect(bridge.providerCatalog(provider)?.model, 'fast');
      });

      test('a live model switch rolls back on rejection and follows authoritative ACP settings', () async {
        await peer.announce(
          capabilities,
          catalogs: {provider.value: _catalog},
          sessions: [
            {
              'id': 's1',
              'provider': provider.value,
              'status': 'idle',
              'projectPath': '/repo',
              'acpSettings': _catalog,
            },
          ],
        );
        final streaming = StreamingStateCubit();
        addTearDown(streaming.close);
        final cubit = ChatSessionCubit(
          sessionId: 's1',
          provider: provider,
          bridge: bridge,
          streamingCubit: streaming,
        );
        addTearDown(cubit.close);
        await pumpEventQueue();
        expect(cubit.state.acpSettings?.model, 'fast');
        cubit.setProviderModel('deep');
        await pumpEventQueue();
        expect(cubit.state.acpSettings?.model, 'deep');
        expect(peer.sent.last, {
          'type': 'set_provider_settings',
          'sessionId': 's1',
          'model': 'deep',
        });
        await peer.send({
          'type': 'error',
          'sessionId': 's1',
          'errorCode': 'set_provider_settings_rejected',
          'message': 'Model unavailable',
        });
        expect(cubit.state.acpSettings?.model, 'fast');
        final unrelated = <ServerMessage>[];
        final sub = bridge.messagesForSession('other').listen(unrelated.add);
        addTearDown(sub.cancel);
        cubit.setProviderModel('deep');
        await pumpEventQueue();
        await peer.send({
          'type': 'error',
          'errorCode': 'unsupported_message',
          'message': 'set_provider_settings',
        });
        expect(cubit.state.acpSettings?.model, 'fast');
        final hint = cubit.state.entries
            .whereType<ServerChatEntry>()
            .last
            .message;
        expect((hint as ErrorMessage).errorCode, 'bridge_update_required');
        expect(unrelated, isEmpty);
        await peer.send({
          'type': 'system',
          'provider': provider.value,
          'subtype': 'acp_settings',
          'sessionId': 's1',
          'acpSettings': {
            ..._catalog,
            'model': 'deep',
            'permissionMode': 'plan',
          },
        });
        expect(cubit.state.acpSettings?.model, 'deep');
        expect(bridge.sessions.single.acpSettings?.model, 'deep');
        expect(bridge.sessions.single.planMode, isTrue);
        expect(cubit.state.inPlanMode, isTrue);
      });
    });
  }
}
