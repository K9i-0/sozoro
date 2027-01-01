import 'dart:convert';

import 'package:ccpocket/services/pairing/pairing_crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

/// Bridge side of `/pair/*`, as in packages/bridge/src/pairing.ts.
class FakePairingBridge {
  FakePairingBridge({this.apiKey = 'paired-key'});

  String apiKey;

  /// Secret of the valid one-time QR code.
  String? secret;

  /// Answers 401 to everything, like a Bridge that predates pairing.
  bool old = false;

  /// Changes its nonce after the fact, like someone in between would.
  bool dishonest = false;
  bool approved = false;
  bool rejected = false;
  final paths = <String>[];

  late List<int> _clientKey, _bridgeKey, _shared, _clientNonce;
  final _bridgeNonce = List.generate(32, (i) => i);

  String get code => PairingCrypto.code(
    clientKey: _clientKey,
    bridgeKey: _bridgeKey,
    clientNonce: _clientNonce,
    bridgeNonce: _bridgeNonce,
  );

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  Future<String> _seal(List<int> key) async {
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(jsonEncode({'apiKey': apiKey})),
      secretKey: SecretKey(key),
      aad: utf8.encode('sozoro-pair/1 box'),
    );
    return PairingCrypto.encode(box.concatenation());
  }

  Future<http.Response> handle(http.Request request) async {
    paths.add(request.url.path);
    if (old) return _json({'error': 'unauthorized'}, 401);
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    if (body['clientKey'] case final String key) {
      _clientKey = PairingCrypto.decode(key);
      final pair = await PairingCrypto.newKeyPair();
      _bridgeKey = await PairingCrypto.publicKeyOf(pair);
      _shared = await PairingCrypto.agree(pair, _clientKey);
    }
    switch (request.url.path) {
      case '/pair/redeem':
        final bytes = secret == null ? null : PairingCrypto.decode(secret);
        if (bytes == null ||
            body['ticket'] != await PairingCrypto.ticketId(bytes)) {
          return _json({'error': 'ticket_invalid'}, 410);
        }
        return _json({
          'bridgeKey': PairingCrypto.encode(_bridgeKey),
          'box': await _seal(
            await PairingCrypto.ticketBoxKey(
              shared: _shared,
              secret: bytes,
              clientKey: _clientKey,
              bridgeKey: _bridgeKey,
            ),
          ),
        });
      case '/pair/request':
        return _json({
          'id': 'request-1',
          'bridgeKey': PairingCrypto.encode(_bridgeKey),
          'commitment': PairingCrypto.encode(
            PairingCrypto.codeCommitment(
              clientKey: _clientKey,
              bridgeKey: _bridgeKey,
              bridgeNonce: dishonest ? List.filled(32, 9) : _bridgeNonce,
            ),
          ),
        });
      case '/pair/confirm':
        _clientNonce = PairingCrypto.decode(body['clientNonce']);
        return _json({'bridgeNonce': PairingCrypto.encode(_bridgeNonce)});
      case '/pair/result':
        if (rejected) return _json({'status': 'rejected'});
        if (!approved) return _json({'status': 'pending'});
        return _json({
          'status': 'approved',
          'box': await _seal(
            await PairingCrypto.codeBoxKey(
              shared: _shared,
              clientKey: _clientKey,
              bridgeKey: _bridgeKey,
              clientNonce: _clientNonce,
              bridgeNonce: _bridgeNonce,
            ),
          ),
        });
    }
    return _json({'error': 'not_found'}, 404);
  }
}
