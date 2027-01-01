import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/services/connection_url_parser.dart';
import 'package:ccpocket/services/pairing/bridge_key_proof.dart';
import 'package:ccpocket/services/pairing/pairing_crypto.dart';
import 'package:ccpocket/features/local_bridge/data/local_bridge_models.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

/// Values made by the Bridge (node:crypto), so both sides agree byte for byte.
void main() {
  final v = jsonDecode(
    File('../../packages/bridge/src/pairing-vectors.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  List<int> raw(String name) => PairingCrypto.decode(v[name]);
  final clientKey = raw('clientKey');
  final bridgeKey = raw('bridgeKey');

  test('agrees on the shared secret', () async {
    final pair = await X25519().newKeyPairFromSeed(raw('clientSeed'));
    expect(await PairingCrypto.publicKeyOf(pair), clientKey);
    expect(await PairingCrypto.agree(pair, bridgeKey), raw('shared'));
    await expectLater(
      PairingCrypto.agree(pair, List.filled(32, 0)),
      throwsA(anything),
    );
  });

  test('opens the box of a ticket and no altered one', () async {
    final secret = raw('ticketSecret');
    expect(await PairingCrypto.ticketId(secret), v['ticketId']);
    expect(
      await PairingCrypto.ticketProof(secret, clientKey),
      raw('ticketProof'),
    );
    final key = await PairingCrypto.ticketBoxKey(
      shared: raw('shared'),
      secret: secret,
      clientKey: clientKey,
      bridgeKey: bridgeKey,
    );
    expect(await PairingCrypto.openApiKey(key, v['ticketBox']), v['apiKey']);
    final altered = raw('ticketBox')..[20] ^= 1;
    await expectLater(
      PairingCrypto.openApiKey(key, PairingCrypto.encode(altered)),
      throwsA(anything),
    );
  });

  test('derives the code and opens its box', () async {
    expect(
      PairingCrypto.codeCommitment(
        clientKey: clientKey,
        bridgeKey: bridgeKey,
        bridgeNonce: raw('bridgeNonce'),
      ),
      raw('commitment'),
    );
    expect(
      PairingCrypto.code(
        clientKey: clientKey,
        bridgeKey: bridgeKey,
        clientNonce: raw('clientNonce'),
        bridgeNonce: raw('bridgeNonce'),
      ),
      v['code'],
    );
    final key = await PairingCrypto.codeBoxKey(
      shared: raw('shared'),
      clientKey: clientKey,
      bridgeKey: bridgeKey,
      clientNonce: raw('clientNonce'),
      bridgeNonce: raw('bridgeNonce'),
    );
    expect(await PairingCrypto.openApiKey(key, v['codeBox']), v['apiKey']);
  });

  test('proves the key for a WebSocket and for one HTTP route', () {
    final apiKey = v['apiKey'] as String;
    final nonce = v['challengeNonce'] as String;
    expect(BridgeKeyProof.proof(apiKey, 'ws', nonce), v['wsProof']);
    expect(
      BridgeKeyProof.proof(apiKey, 'http POST /api/gallery/upload', nonce),
      v['httpProof'],
    );
  });

  group('one-time QR text', () {
    final text = v['qrText'] as String;

    test('is the same from the Bridge and from the Mac app', () {
      expect(
        LocalBridgeConnection(
          label: 'LAN',
          wsUrl: v['qrUrl'] as String,
          deepLink: '',
        ).oneTimeQrText(v['ticketSecret'] as String),
        text,
      );
    });

    test('is read by the scanner only', () {
      final params = ConnectionUrlParser.parse(
        text,
        origin: ConnectionParamsOrigin.qrCode,
      ) as ConnectionParams;
      expect(params.serverUrl, v['qrUrl']);
      expect(params.pairingSecret, v['ticketSecret']);
      expect(params.token, isNull);
      for (final origin in [
        ConnectionParamsOrigin.deepLink,
        ConnectionParamsOrigin.clipboard,
      ]) {
        expect(ConnectionUrlParser.parse(text, origin: origin), isNull);
      }
      expect(
        ConnectionUrlParser.parse(
          '1*SOZORO*${v['ticketSecret']}*aHR0cDovL3g',
          origin: ConnectionParamsOrigin.qrCode,
        ),
        isNull,
      );
    });
  });
}
