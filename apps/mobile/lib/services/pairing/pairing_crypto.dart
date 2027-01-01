import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// App side of the encrypted key handover in `packages/bridge/src/pairing.ts`.
///
/// Only combines primitives of `package:cryptography` (X25519, HKDF-SHA256,
/// AES-256-GCM) and `package:crypto`; nothing here implements one. Both sides
/// are tested against `packages/bridge/src/pairing-vectors.json`. See
/// docs/design/secure-pairing.md.
abstract final class PairingCrypto {
  static const _label = 'sozoro-pair/1';
  static const publicKeyBytes = 32;
  static const nonceBytes = 32;
  static const _ivBytes = 12;
  static const _tagBytes = 16;

  static String encode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  /// Throws a [FormatException] for anything but [length] bytes.
  static Uint8List decode(Object? value, {int? length}) {
    if (value is! String) throw const FormatException('Expected a string');
    final bytes = base64Url.decode(base64Url.normalize(value));
    if (length != null && bytes.length != length) {
      throw const FormatException('Unexpected length');
    }
    return bytes;
  }

  static Future<SimpleKeyPair> newKeyPair() => X25519().newKeyPair();

  static Future<List<int>> publicKeyOf(SimpleKeyPair pair) async =>
      (await pair.extractPublicKey()).bytes;

  static Future<List<int>> agree(
    SimpleKeyPair pair,
    List<int> bridgeKey,
  ) async {
    final shared = await X25519().sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(bridgeKey, type: KeyPairType.x25519),
    );
    final bytes = await shared.extractBytes();
    // What a public key chosen to make the result predictable leads to.
    if (bytes.every((byte) => byte == 0)) {
      throw const FormatException('Unusable public key');
    }
    return bytes;
  }

  static Future<String> ticketId(List<int> secret) async =>
      encode(await _derive(secret, const [], 'ticket-id', 16));

  static Future<List<int>> ticketProof(
    List<int> secret,
    List<int> clientKey,
  ) async {
    final key = await _derive(secret, const [], 'ticket-proof', 32);
    return crypto.Hmac(crypto.sha256, key).convert(clientKey).bytes;
  }

  static Future<List<int>> ticketBoxKey({
    required List<int> shared,
    required List<int> secret,
    required List<int> clientKey,
    required List<int> bridgeKey,
  }) => _derive(
    [...shared, ...secret],
    _hash([clientKey, bridgeKey]),
    'ticket-box',
    32,
  );

  static List<int> codeCommitment({
    required List<int> clientKey,
    required List<int> bridgeKey,
    required List<int> bridgeNonce,
  }) =>
      _hash([utf8.encode('$_label commit'), clientKey, bridgeKey, bridgeNonce]);

  static String code({
    required List<int> clientKey,
    required List<int> bridgeKey,
    required List<int> clientNonce,
    required List<int> bridgeNonce,
  }) {
    final digest = Uint8List.fromList(
      _hash([
        utf8.encode('$_label code'),
        clientKey,
        bridgeKey,
        clientNonce,
        bridgeNonce,
      ]),
    );
    final number = ByteData.sublistView(digest).getUint32(0) % 1000000;
    return '$number'.padLeft(6, '0');
  }

  static Future<List<int>> codeBoxKey({
    required List<int> shared,
    required List<int> clientKey,
    required List<int> bridgeKey,
    required List<int> clientNonce,
    required List<int> bridgeNonce,
  }) => _derive(
    shared,
    _hash([clientKey, bridgeKey, clientNonce, bridgeNonce]),
    'code-box',
    32,
  );

  /// The API key in [box]. Throws when it was not sealed with [key].
  static Future<String> openApiKey(List<int> key, Object? box) async {
    final data = decode(box);
    if (data.length < _ivBytes + _tagBytes) {
      throw const FormatException('Box too short');
    }
    final plain = await AesGcm.with256bits().decrypt(
      SecretBox(
        data.sublist(_ivBytes, data.length - _tagBytes),
        nonce: data.sublist(0, _ivBytes),
        mac: Mac(data.sublist(data.length - _tagBytes)),
      ),
      secretKey: SecretKey(key),
      aad: utf8.encode('$_label box'),
    );
    final json = jsonDecode(utf8.decode(plain));
    final apiKey = json is Map ? json['apiKey'] : null;
    if (apiKey is! String || apiKey.isEmpty) {
      throw const FormatException('No API key');
    }
    return apiKey;
  }

  static List<int> _hash(List<List<int>> parts) =>
      crypto.sha256.convert([for (final part in parts) ...part]).bytes;

  static Future<List<int>> _derive(
    List<int> ikm,
    List<int> salt,
    String info,
    int length,
  ) async {
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: length).deriveKey(
      secretKey: SecretKey(ikm),
      // RFC 5869: no salt means a block of zeros.
      nonce: salt.isEmpty ? Uint8List(32) : salt,
      info: utf8.encode('$_label $info'),
    );
    return key.extractBytes();
  }
}
