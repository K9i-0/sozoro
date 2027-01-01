import 'dart:convert';

import '../models/messages.dart' show Provider;

sealed class DeepLinkParams {}

/// Where connection parameters came from.
///
/// Only [inApp] is produced by the app itself. Everything else is input from
/// outside the app and must be confirmed by the user before it is acted on.
enum ConnectionParamsOrigin {
  /// `sozoro://connect` / `ccpocket://connect` opened by the OS. Any web page
  /// or app can send one.
  deepLink,

  /// A QR code scanned with the in-app scanner.
  qrCode,

  /// Clipboard text the user asked to connect from.
  clipboard,

  /// Built by the app for a Bridge it manages on this device.
  inApp,
}

class ConnectionParams extends DeepLinkParams {
  final String serverUrl;
  final String? token;

  /// One-time secret of a pairing QR code, traded for the API key
  /// (`BridgePairingClient.redeem`). Only ever set for
  /// [ConnectionParamsOrigin.qrCode].
  final String? pairingSecret;

  /// Defaults to the least trusted origin, so a producer that does not say
  /// where its parameters came from gets the confirmation instead of
  /// skipping it.
  final ConnectionParamsOrigin origin;

  ConnectionParams({
    required this.serverUrl,
    this.token,
    this.pairingSecret,
    this.origin = ConnectionParamsOrigin.deepLink,
  });
}

class SessionLinkParams extends DeepLinkParams {
  final String sessionId;
  final String provider;

  SessionLinkParams({required this.sessionId, this.provider = 'claude'});
}

class ConnectionUrlParser {
  /// Parses a deep link URL into [DeepLinkParams].
  ///
  /// Supported formats:
  /// - `sozoro://connect?url=ws://IP:PORT&token=...` (and legacy `ccpocket://`)
  ///   → [ConnectionParams]
  /// - `sozoro://session/<sessionId>?provider=codex` (and legacy `ccpocket://`)
  ///   → [SessionLinkParams]
  /// - `ws://IP:PORT` or `wss://IP:PORT` → [ConnectionParams]
  /// - `IP:PORT` (treated as ws://) → [ConnectionParams]
  /// - `1*SOZORO*<secret>*<address>`, only from the scanner inside the app
  ///   → [ConnectionParams] with a [ConnectionParams.pairingSecret]
  ///
  /// [origin] is recorded on a returned [ConnectionParams].
  static DeepLinkParams? parse(
    String rawUrl, {
    ConnectionParamsOrigin origin = ConnectionParamsOrigin.deepLink,
  }) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;

    // Not a URL on purpose, so that no other app can be opened with it. From
    // anywhere but the camera it did not come from a Bridge's screen.
    final pairing = _pairingPattern.firstMatch(trimmed);
    if (pairing != null) {
      if (origin != ConnectionParamsOrigin.qrCode) return null;
      try {
        final url = utf8.decode(
          base64Url.decode(base64Url.normalize(pairing[2]!)),
        );
        if (!_isValidWebSocketUrl(url)) return null;
        return ConnectionParams(
          serverUrl: url,
          pairingSecret: pairing[1],
          origin: origin,
        );
      } on FormatException {
        return null;
      }
    }

    // Deep link: sozoro://... or legacy ccpocket://...
    if (trimmed.startsWith('sozoro://') || trimmed.startsWith('ccpocket://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;

      // ccpocket://session/<sessionId>
      if (uri.host == 'session') {
        final segments = uri.pathSegments;
        if (segments.isEmpty) return null;
        final sessionId = segments.first;
        if (sessionId.isEmpty) return null;
        final provider =
            (Provider.fromValue(uri.queryParameters['provider']) ??
                    Provider.claude)
                .value;
        return SessionLinkParams(sessionId: sessionId, provider: provider);
      }

      // ccpocket://connect?url=...&token=...
      if (uri.host == 'connect') {
        final url = uri.queryParameters['url'];
        if (url == null || !_isValidWebSocketUrl(url)) return null;
        final token = uri.queryParameters['token'];
        return ConnectionParams(
          serverUrl: url,
          token: (token != null && token.isNotEmpty) ? token : null,
          origin: origin,
        );
      }

      return null;
    }

    // Direct ws:// or wss://
    if (trimmed.startsWith('ws://') || trimmed.startsWith('wss://')) {
      return _isValidWebSocketUrl(trimmed)
          ? ConnectionParams(serverUrl: trimmed, origin: origin)
          : null;
    }

    // Bare host:port
    final hostPortPattern = RegExp(r'^[\w.\-]+:\d+$');
    final bracketedIpv6PortPattern = RegExp(r'^\[[^\]]*:[^\]]*\]:\d+$');
    if (hostPortPattern.hasMatch(trimmed)) {
      return ConnectionParams(serverUrl: 'ws://$trimmed', origin: origin);
    }
    if (bracketedIpv6PortPattern.hasMatch(trimmed)) {
      try {
        final uri = Uri.parse('ws://$trimmed');
        if (uri.host.contains(':') &&
            uri.hasPort &&
            uri.port > 0 &&
            uri.port <= 65535) {
          return ConnectionParams(serverUrl: 'ws://$trimmed', origin: origin);
        }
      } on FormatException {
        return null;
      }
    }

    return null;
  }

  static final _pairingPattern = RegExp(r'^1\*SOZORO\*([\w-]{22})\*([\w-]+)$');

  static bool _isValidWebSocketUrl(String value) {
    try {
      final uri = Uri.parse(value);
      if ((uri.scheme != 'ws' && uri.scheme != 'wss') || uri.host.isEmpty) {
        return false;
      }
      return !uri.hasPort || (uri.port > 0 && uri.port <= 65535);
    } on FormatException {
      return false;
    }
  }
}
