import 'dart:convert';

import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/services/bridge_endpoint_probe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  group('shouldConfirmAutomaticWsWithApiKey', () {
    test('requires confirmation only for automatic plaintext credentials', () {
      expect(
        shouldConfirmAutomaticWsWithApiKey(
          connectionMode: BridgeConnectionMode.automatic,
          useSsl: false,
          usesEncryptedTunnel: false,
          apiKey: 'secret',
        ),
        isTrue,
      );
      expect(
        shouldConfirmAutomaticWsWithApiKey(
          connectionMode: BridgeConnectionMode.automatic,
          useSsl: true,
          usesEncryptedTunnel: false,
          apiKey: 'secret',
        ),
        isFalse,
      );
      expect(
        shouldConfirmAutomaticWsWithApiKey(
          connectionMode: BridgeConnectionMode.automatic,
          useSsl: false,
          usesEncryptedTunnel: true,
          apiKey: 'secret',
        ),
        isFalse,
      );
      expect(
        shouldConfirmAutomaticWsWithApiKey(
          connectionMode: BridgeConnectionMode.standardOnly,
          useSsl: false,
          usesEncryptedTunnel: false,
          apiKey: 'secret',
        ),
        isFalse,
      );
      expect(
        shouldConfirmAutomaticWsWithApiKey(
          connectionMode: BridgeConnectionMode.automatic,
          useSsl: false,
          usesEncryptedTunnel: false,
          apiKey: null,
        ),
        isFalse,
      );
    });
  });

  group('savedMachineChangesFor', () {
    Set<SavedMachineChange> changes(
      Machine saved, {
      String? storedApiKey,
      bool? useSsl,
      BridgeConnectionMode? connectionMode,
      String? apiKey,
    }) => savedMachineChangesFor(
      saved: saved,
      storedApiKey: storedApiKey,
      useSsl: useSsl,
      connectionMode: connectionMode,
      apiKey: apiKey,
    );

    const secureOnly = Machine(
      id: 'm',
      host: 'bridge.example.com',
      useSsl: true,
      connectionMode: BridgeConnectionMode.secureOnly,
    );
    const automaticTls = Machine(
      id: 'm',
      host: 'bridge.example.com',
      useSsl: true,
      hasResolvedTransport: true,
    );
    const automaticWs = Machine(id: 'm', host: 'bridge.example.com');
    const standardOnly = Machine(
      id: 'm',
      host: 'bridge.example.com',
      connectionMode: BridgeConnectionMode.standardOnly,
    );

    test('a ws:// link lowers every policy except standard-only', () {
      for (final saved in [secureOnly, automaticTls, automaticWs]) {
        expect(
          changes(
            saved,
            useSsl: false,
            connectionMode: BridgeConnectionMode.standardOnly,
          ),
          {SavedMachineChange.transportDowngrade},
          reason: '${saved.connectionMode} useSsl=${saved.useSsl}',
        );
      }
      expect(
        changes(
          standardOnly,
          useSsl: false,
          connectionMode: BridgeConnectionMode.standardOnly,
        ),
        isEmpty,
      );
    });

    test('a wss:// link and unset values lower nothing', () {
      for (final saved in [
        secureOnly,
        automaticTls,
        automaticWs,
        standardOnly,
      ]) {
        expect(
          changes(
            saved,
            useSsl: true,
            connectionMode: BridgeConnectionMode.secureOnly,
          ),
          isEmpty,
        );
        expect(changes(saved), isEmpty);
      }
    });

    test('only a different key replaces a stored key', () {
      expect(changes(standardOnly, storedApiKey: 'stored', apiKey: 'other'), {
        SavedMachineChange.apiKeyReplacement,
      });
      expect(
        changes(standardOnly, storedApiKey: 'stored', apiKey: ' stored '),
        isEmpty,
      );
      expect(changes(standardOnly, storedApiKey: 'stored'), isEmpty);
      expect(
        changes(standardOnly, storedApiKey: 'stored', apiKey: ''),
        isEmpty,
      );
      expect(changes(standardOnly, apiKey: 'first-key'), isEmpty);
      expect(changes(standardOnly, storedApiKey: '', apiKey: 'first'), isEmpty);
    });

    test('reports both changes together', () {
      expect(
        changes(
          secureOnly,
          storedApiKey: 'stored',
          useSsl: false,
          connectionMode: BridgeConnectionMode.standardOnly,
          apiKey: 'other',
        ),
        {
          SavedMachineChange.transportDowngrade,
          SavedMachineChange.apiKeyReplacement,
        },
      );
    });
  });

  group('BridgeEndpointProbe', () {
    test('automatic prefers HTTPS when both transports are healthy', () async {
      final requested = <Uri>[];
      final probe = BridgeEndpointProbe(
        request: (uri, timeout) async {
          requested.add(uri);
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        },
      );

      final result = await probe.probe(
        host: 'bridge.example.com',
        port: 8765,
        mode: BridgeConnectionMode.automatic,
      );

      expect(result.isReachable, isTrue);
      expect(result.transport, BridgeTransport.secure);
      expect(requested.map((uri) => uri.scheme), ['https']);
    });

    test('automatic falls back to HTTP without sending credentials', () async {
      final requested = <Uri>[];
      final probe = BridgeEndpointProbe(
        request: (uri, timeout) async {
          requested.add(uri);
          if (uri.scheme == 'https') throw Exception('TLS unavailable');
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        },
      );

      final result = await probe.probe(
        host: '100.64.1.2',
        port: 8765,
        mode: BridgeConnectionMode.automatic,
      );

      expect(result.transport, BridgeTransport.standard);
      expect(requested, hasLength(2));
      expect(requested.every((uri) => uri.path == '/health'), isTrue);
      expect(requested.every((uri) => !uri.hasQuery), isTrue);
    });

    test('secure-only never probes or falls back to HTTP', () async {
      final requested = <Uri>[];
      final probe = BridgeEndpointProbe(
        request: (uri, timeout) async {
          requested.add(uri);
          throw Exception('TLS unavailable');
        },
      );

      final result = await probe.probe(
        host: 'bridge.example.com',
        port: 8765,
        mode: BridgeConnectionMode.secureOnly,
      );

      expect(result.isReachable, isFalse);
      expect(requested.map((uri) => uri.scheme), ['https']);
    });
  });
}
