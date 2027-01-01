import 'dart:typed_data';

import 'package:http/http.dart' as http;

// Reject ambiguous authorities before passing a URL to native or browser HTTP.
final _authority = RegExp(r'^[a-z0-9.-]+(?::[0-9]+)?$');

bool isMarkdownImageUrl(Uri uri) =>
    (uri.scheme == 'https' || uri.scheme == 'http') &&
    uri.host.isNotEmpty &&
    _authority.hasMatch(uri.authority) &&
    uri.port > 0 &&
    uri.port <= 65535;

Future<Uint8List> loadMarkdownImage(Uri uri, {http.Client? client}) async {
  if (!isMarkdownImageUrl(uri)) throw const FormatException();
  final transport = client ?? http.Client();
  try {
    return await _fetch(transport, uri).timeout(const Duration(seconds: 20));
  } finally {
    if (client == null) transport.close();
  }
}

Future<Uint8List> _fetch(http.Client client, Uri uri) async {
  const limit = 10 * 1024 * 1024;
  for (var hop = 0; hop <= 3; hop++) {
    final response = await client.send(
      http.Request('GET', uri)..followRedirects = false,
    );
    final location = response.headers['location'];
    if (location != null &&
        const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
      await response.stream.listen(null).cancel();
      final next = uri.resolve(location);
      if (!isMarkdownImageUrl(next) || next.origin != uri.origin) {
        throw const FormatException();
      }
      uri = next;
      continue;
    }
    if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
      throw const FormatException();
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > limit) throw const FormatException();
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
  throw const FormatException();
}
