import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../utils/network_endpoint.dart';
import 'pairing_crypto.dart';

enum PairingFailure {
  /// Nothing answers at the address.
  unreachable,

  /// The Bridge is too old to hand out its key this way, or has none.
  unsupported,

  /// The QR code expired or another device used it.
  ticketInvalid,

  /// The request expired before it was approved.
  expired,

  /// Refused on the Bridge, or dropped after wrong codes.
  rejected,

  /// Too many requests right now.
  busy,

  /// The answers do not fit together: something between this device and the
  /// Bridge may have changed them.
  untrusted,
}

class PairingException implements Exception {
  const PairingException(this.failure);

  final PairingFailure failure;

  @override
  String toString() => 'PairingException(${failure.name})';
}

/// A request that waits until somebody types [code] at the Bridge.
class PairingRequest {
  PairingRequest._({
    required this.code,
    required this.expiresIn,
    required this._id,
    required this._boxKey,
  });

  /// Six digits. Derived on both sides; never sent.
  final String code;
  final Duration expiresIn;
  final String _id;
  final List<int> _boxKey;
}

/// Gets the API key from a Bridge without it, or anything that leads to it,
/// being readable on the network. See docs/design/secure-pairing.md.
class BridgePairingClient {
  BridgePairingClient(String wsUrl, {this.timeout = const Duration(seconds: 8)})
    : _origin = _originOf(wsUrl);

  final String _origin;
  final Duration timeout;

  static String _originOf(String wsUrl) {
    final uri = Uri.parse(wsUrl);
    return formatUriOrigin(
      scheme: uri.scheme == 'wss' ? 'https' : 'http',
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
    );
  }

  /// Trade the one-time [secret] of a QR code for the API key.
  Future<String> redeem(String secret) => _verified(() async {
    final secretBytes = PairingCrypto.decode(secret);
    final pair = await PairingCrypto.newKeyPair();
    final clientKey = await PairingCrypto.publicKeyOf(pair);
    final answer = await _post('redeem', {
      'ticket': await PairingCrypto.ticketId(secretBytes),
      'clientKey': PairingCrypto.encode(clientKey),
      'proof': PairingCrypto.encode(
        await PairingCrypto.ticketProof(secretBytes, clientKey),
      ),
      'deviceName': _deviceName,
    }, gone: PairingFailure.ticketInvalid);
    final bridgeKey = _publicKey(answer['bridgeKey']);
    final boxKey = await PairingCrypto.ticketBoxKey(
      shared: await PairingCrypto.agree(pair, bridgeKey),
      secret: secretBytes,
      clientKey: clientKey,
      bridgeKey: bridgeKey,
    );
    return PairingCrypto.openApiKey(boxKey, answer['box']);
  });

  /// Ask for the key. The user then types [PairingRequest.code] at the Bridge.
  Future<PairingRequest> request() => _verified(() async {
    final SimpleKeyPair pair = await PairingCrypto.newKeyPair();
    final clientKey = await PairingCrypto.publicKeyOf(pair);
    final random = Random.secure();
    final clientNonce = List.generate(
      PairingCrypto.nonceBytes,
      (_) => random.nextInt(256),
    );
    final started = await _post('request', {
      'clientKey': PairingCrypto.encode(clientKey),
      'deviceName': _deviceName,
    });
    final id = started['id'];
    if (id is! String) throw const FormatException('No request ID');
    final bridgeKey = _publicKey(started['bridgeKey']);
    final commitment = PairingCrypto.decode(started['commitment'], length: 32);

    final confirmed = await _post('confirm', {
      'id': id,
      'clientNonce': PairingCrypto.encode(clientNonce),
    });
    final bridgeNonce = PairingCrypto.decode(
      confirmed['bridgeNonce'],
      length: PairingCrypto.nonceBytes,
    );
    // The Bridge had to fix its nonce before it saw ours. Otherwise someone in
    // between could search for one that gives both sides the same code.
    final expected = PairingCrypto.codeCommitment(
      clientKey: clientKey,
      bridgeKey: bridgeKey,
      bridgeNonce: bridgeNonce,
    );
    if (!listEquals(commitment, expected)) {
      throw const FormatException('Commitment mismatch');
    }
    return PairingRequest._(
      id: id,
      code: PairingCrypto.code(
        clientKey: clientKey,
        bridgeKey: bridgeKey,
        clientNonce: clientNonce,
        bridgeNonce: bridgeNonce,
      ),
      // The Bridge's clock may differ from this device's.
      expiresIn: const Duration(minutes: 5),
      boxKey: await PairingCrypto.codeBoxKey(
        shared: await PairingCrypto.agree(pair, bridgeKey),
        clientKey: clientKey,
        bridgeKey: bridgeKey,
        clientNonce: clientNonce,
        bridgeNonce: bridgeNonce,
      ),
    );
  });

  /// The API key once [request] was approved, null while it waits.
  Future<String?> result(PairingRequest request) => _verified(() async {
    final answer = await _post('result', {'id': request._id});
    return switch (answer['status']) {
      'approved' => await PairingCrypto.openApiKey(
        request._boxKey,
        answer['box'],
      ),
      'rejected' => throw const PairingException(PairingFailure.rejected),
      _ => null,
    };
  });

  static List<int> _publicKey(Object? value) =>
      PairingCrypto.decode(value, length: PairingCrypto.publicKeyBytes);

  /// Anything that does not decode or decrypt was not made by the Bridge.
  Future<T> _verified<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on PairingException {
      rethrow;
    } catch (_) {
      throw const PairingException(PairingFailure.untrusted);
    }
  }

  Future<Map<String, Object?>> _post(
    String action,
    Map<String, Object?> body, {
    PairingFailure gone = PairingFailure.expired,
  }) async {
    final http.Response response;
    try {
      response = await http
          .post(
            Uri.parse('$_origin/pair/$action'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } catch (_) {
      throw const PairingException(PairingFailure.unreachable);
    }
    switch (response.statusCode) {
      case 200:
        final json = jsonDecode(response.body);
        if (json is! Map) throw const FormatException('Expected an object');
        return json.cast<String, Object?>();
      case 410:
        throw PairingException(gone);
      case 429:
        throw const PairingException(PairingFailure.busy);
      case >= 500:
        throw const PairingException(PairingFailure.unreachable);
      default:
        // Older Bridges answer 401 (or 404) to a path they do not know.
        throw const PairingException(PairingFailure.unsupported);
    }
  }

  /// Shown at the Bridge next to the request.
  static String get _deviceName => switch (defaultTargetPlatform) {
    TargetPlatform.iOS => 'Sozoro (iPhone / iPad)',
    TargetPlatform.android => 'Sozoro (Android)',
    TargetPlatform.macOS => 'Sozoro (Mac)',
    TargetPlatform.windows => 'Sozoro (Windows)',
    TargetPlatform.linux => 'Sozoro (Linux)',
    TargetPlatform.fuchsia => 'Sozoro',
  };
}
