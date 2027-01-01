import 'package:ccpocket/services/markdown_image_loader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final uri = Uri.parse('https://example.org/a');
  test('validates every redirect before sending', () async {
    for (final location in [
      '//other.org/b',
      'http://example.org/b',
      'https://example.org:8443/b',
      'https://user@example.org/b',
      'file:///tmp/b',
    ]) {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.followRedirects, isFalse);
        return http.Response('', 302, headers: {'location': location});
      });
      await expectLater(
        loadMarkdownImage(uri, client: client),
        throwsFormatException,
        reason: location,
      );
      expect(calls, 1);
    }
  });
  test('allows relative redirects but caps loops', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return request.url.path == '/b'
          ? http.Response.bytes([1, 2], 200)
          : http.Response(
              '',
              307,
              headers: {'location': calls == 1 ? 'b' : '/a'},
            );
    });
    expect(await loadMarkdownImage(uri, client: client), [1, 2]);
    await expectLater(
      loadMarkdownImage(uri, client: client),
      throwsFormatException,
    );
    expect(calls, 6);
  });
}
