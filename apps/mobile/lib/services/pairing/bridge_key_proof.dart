import 'dart:async';
import 'dart:convert';

import 'package:async/async.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../models/messages.dart' show bridgeUnauthorizedCloseCode;
import '../../utils/network_endpoint.dart';

/// The Bridge at this address proved the key before and now asks for it.
class BridgeKeyProofRefused implements Exception {
  const BridgeKeyProofRefused();

  @override
  String toString() =>
      'This Bridge no longer accepts a connection without sending the API key';
}

/// Connects without putting the API key on an unencrypted network.
///
/// Instead of `?token=<key>` the app answers a one-time challenge of the
/// Bridge (`packages/bridge/src/challenge-auth.ts`). A Bridge that does not
/// know challenges still gets the key, as before, unless it has answered one
/// at this address already: then something may be pretending to be old to get
/// the key, and the connection is refused until the user enters a key again.
abstract final class BridgeKeyProof {
  static const _label = 'sozoro-auth/1';
  static const _prefsKey = 'bridge_key_proof_endpoints_v1';
  static const _timeout = Duration(seconds: 8);

  static String proof(String apiKey, String purpose, String nonce) => base64Url
      .encode(
        Hmac(
          sha256,
          utf8.encode(apiKey),
        ).convert(utf8.encode('$_label\n$purpose\n$nonce')).bytes,
      )
      .replaceAll('=', '');

  /// Whether sending a key to [uri] would show it to the network. Loopback is
  /// this device, or the inside of an SSH tunnel.
  static bool _isExposed(Uri uri) =>
      (uri.scheme == 'ws' || uri.scheme == 'http') &&
      !const {
        'localhost',
        '127.0.0.1',
        '::1',
      }.contains(normalizeHostInput(uri.host).toLowerCase());

  static String _endpoint(Uri uri) =>
      endpointIdentityKey(uri.host, uri.hasPort ? uri.port : 80);

  /// Remember that the Bridge at [uri] never needs the key itself.
  static Future<void> require(Uri uri) async {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getStringList(_prefsKey) ?? const [];
    final endpoint = _endpoint(uri);
    if (known.contains(endpoint)) return;
    await prefs.setStringList(_prefsKey, [...known, endpoint]);
  }

  /// The user entered a key for this address by hand: an older Bridge there
  /// may get it again.
  static Future<void> forget(String host, int port) async {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getStringList(_prefsKey);
    final endpoint = endpointIdentityKey(host, port);
    if (known == null || !known.contains(endpoint)) return;
    await prefs.setStringList(_prefsKey, [
      for (final other in known)
        if (other != endpoint) other,
    ]);
  }

  /// A new challenge, or null when the Bridge does not know them.
  static Future<String?> _challenge(Uri uri) async {
    final origin = formatUriOrigin(
      scheme: 'http',
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
    );
    final url = Uri.parse('$origin/auth/challenge');
    final client = http.Client();
    final http.Response response;
    try {
      response = await client
          .send(http.Request('GET', url)..followRedirects = false)
          .then(http.Response.fromStream)
          .timeout(_timeout);
    } finally {
      client.close();
    }
    if (response.statusCode == 200) {
      final Object? json;
      try {
        json = jsonDecode(response.body);
      } on FormatException {
        throw http.ClientException('Invalid challenge', url);
      }
      if (json case {'nonce': final String nonce} when nonce.isNotEmpty) {
        await require(uri);
        return nonce;
      }
      throw http.ClientException('Invalid challenge', url);
    }
    // Only these come from a Bridge without challenges. Anything else (busy,
    // starting, redirecting, another server) must not get the key. The error
    // names [url], because [uri] holds the key.
    if (response.statusCode != 401 && response.statusCode != 404) {
      throw http.ClientException('HTTP ${response.statusCode}', url);
    }
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getStringList(_prefsKey)?.contains(_endpoint(uri)) ?? false) {
      throw const BridgeKeyProofRefused();
    }
    return null;
  }

  /// `Authorization` header for one request of [method] to [url].
  static Future<Map<String, String>> headers(
    String method,
    Uri url,
    String apiKey,
  ) async {
    final nonce = _isExposed(url) ? await _challenge(url) : null;
    if (nonce == null) return {'Authorization': 'Bearer $apiKey'};
    final answer = proof(apiKey, 'http $method ${url.path}', nonce);
    return {'Authorization': 'Sozoro-Proof $nonce.$answer'};
  }

  /// [uri] with the key replaced by a proof of it, where that is needed.
  static Future<Uri> _proved(Uri uri, String apiKey) async {
    final nonce = await _challenge(uri);
    if (nonce == null) return uri;
    return uri.replace(
      queryParameters: {
        ...uri.queryParameters,
        'auth_nonce': nonce,
        'auth_proof': proof(apiKey, 'ws', nonce),
      }..remove('token'),
    );
  }

  /// Replacement for [WebSocketChannel.connect].
  static WebSocketChannel connect(
    Uri uri, {
    WebSocketChannel Function(Uri uri) open = WebSocketChannel.connect,
  }) {
    final apiKey = uri.queryParameters['token'] ?? '';
    if (apiKey.isEmpty || !_isExposed(uri)) return open(uri);
    return _DeferredChannel(() async => open(await _proved(uri, apiKey)));
  }
}

/// A channel whose socket opens once its address is known.
class _DeferredChannel extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  _DeferredChannel(Future<WebSocketChannel> Function() open) {
    sink = _DeferredSink(_outgoing.sink, _close);
    // BridgeService listens to both; neither may end up unhandled.
    _ready.future.ignore();
    unawaited(_open(open));
  }

  final _incoming = StreamController<dynamic>();
  final _outgoing = StreamController<dynamic>();
  final _ready = Completer<void>();
  WebSocketChannel? _inner;
  bool _closed = false;
  int? _ownCloseCode;

  @override
  late final WebSocketSink sink;

  @override
  Stream<dynamic> get stream => _incoming.stream;

  @override
  Future<void> get ready => _ready.future;

  @override
  String? get protocol => _inner?.protocol;

  @override
  int? get closeCode => _ownCloseCode ?? _inner?.closeCode;

  @override
  String? get closeReason => _inner?.closeReason;

  Future<void> _open(Future<WebSocketChannel> Function() open) async {
    final WebSocketChannel inner;
    try {
      inner = await open();
    } on BridgeKeyProofRefused {
      // Same as a rejected key: stop retrying and ask the user to pair again.
      _ownCloseCode = bridgeUnauthorizedCloseCode;
      unawaited(_incoming.close());
      return;
    } catch (error, stackTrace) {
      _ready.completeError(error, stackTrace);
      unawaited(_incoming.close());
      return;
    }
    if (_closed) {
      inner.ready.ignore();
      unawaited(inner.sink.close().then((_) {}, onError: (_) {}));
      return;
    }
    _inner = inner;
    unawaited(inner.ready.then(_ready.complete, onError: _ready.completeError));
    inner.stream.listen(
      _incoming.add,
      onError: _incoming.addError,
      onDone: _incoming.close,
    );
    _outgoing.stream.listen(inner.sink.add, onError: inner.sink.addError);
  }

  Future<void> _close(int? code, String? reason) async {
    _closed = true;
    unawaited(_outgoing.close());
    await _inner?.sink.close(code, reason);
  }
}

class _DeferredSink extends DelegatingStreamSink<dynamic>
    implements WebSocketSink {
  _DeferredSink(super.sink, this._onClose);

  final Future<void> Function(int? code, String? reason) _onClose;

  @override
  Future<void> close([int? closeCode, String? closeReason]) =>
      _onClose(closeCode, closeReason);
}
