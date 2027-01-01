import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/services/pairing/bridge_key_proof.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final requests = <Uri>[];
  late http.Response Function() answer;
  http.Response challenge() => http.Response(jsonEncode({'nonce': 'n1'}), 200);

  /// Connects to [url] and returns the address the socket was opened with,
  /// or the channel when none was.
  Future<(Uri?, WebSocketChannel)> connect(String url) {
    return http.runWithClient(
      () async {
        Uri? opened;
        final server = await HttpServer.bind('127.0.0.1', 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.listen((data) => socket.add('echo $data'));
        });
        final channel = BridgeKeyProof.connect(
          Uri.parse(url),
          open: (uri) {
            opened = uri;
            return WebSocketChannel.connect(
              Uri.parse('ws://127.0.0.1:${server.port}'),
            );
          },
        );
        await pumpEventQueue();
        return (opened, channel);
      },
      () => MockClient((request) async {
        requests.add(request.url);
        return answer();
      }),
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    requests.clear();
    answer = challenge;
    HttpOverrides.global = null;
  });

  test('sends a proof instead of the key over plain ws', () async {
    final (uri, channel) = await connect('ws://10.0.0.9:8765?token=secret&x=1');
    channel.sink.add('hi');
    expect(await channel.stream.first, 'echo hi');
    await channel.ready;
    expect('$requests', isNot(contains('secret')));
    expect('$uri', isNot(contains('secret')));
    expect(uri!.queryParameters, {
      'x': '1',
      'auth_nonce': 'n1',
      'auth_proof': BridgeKeyProof.proof('secret', 'ws', 'n1'),
    });
    await channel.sink.close();
  });

  test('leaves TLS, loopback and keyless addresses alone', () async {
    for (final url in [
      'wss://bridge.example.com?token=secret',
      'ws://127.0.0.1:8765?token=secret',
      'ws://10.0.0.9:8765',
    ]) {
      final (uri, channel) = await connect(url);
      expect('$uri', url);
      await channel.sink.close();
    }
    expect(requests, isEmpty);
  });

  test('sends the key to an older Bridge, as before', () async {
    for (final status in [401, 404]) {
      answer = () => http.Response('', status);
      final (uri, channel) = await connect('ws://10.0.0.9:8765?token=secret');
      expect(uri!.queryParameters['token'], 'secret');
      await channel.sink.close();
    }
  });

  test('refuses a Bridge that stopped knowing challenges, until the user '
      'enters a key again', () async {
    final (_, first) = await connect('ws://10.0.0.9:8765?token=secret');
    await first.sink.close();
    answer = () => http.Response('', 404);

    final (uri, channel) = await connect('ws://10.0.0.9:8765?token=secret');
    expect(uri, isNull);
    await channel.stream.drain<void>();
    expect(channel.closeCode, 4001);

    await BridgeKeyProof.forget('10.0.0.9', 8765);
    final (again, third) = await connect('ws://10.0.0.9:8765?token=secret');
    expect(again!.queryParameters['token'], 'secret');
    await third.sink.close();
  });

  test(
    'only 401 and 404 count as an older Bridge: every other answer keeps the '
    'key, also out of the error',
    () async {
      for (final failing in <http.Response Function()>[
        () => throw const SocketException('down'),
        for (final status in [204, 301, 302, 307, 400, 403, 426, 429, 502])
          () => http.Response('', status),
        for (final body in ['', '<html>', '[]', '{}', '{"nonce":""}'])
          () => http.Response(body, 200),
      ]) {
        answer = failing;
        final (uri, channel) = await connect('ws://10.0.0.9:8765?token=secret');
        expect(uri, isNull);
        await expectLater(
          channel.ready,
          throwsA(
            predicate((error) => !'$error'.contains('secret'), 'has no key'),
          ),
        );
        await channel.stream.drain<void>();
        expect(channel.closeCode, isNull);
        await expectLater(
          http.runWithClient(
            () => BridgeKeyProof.headers(
              'GET',
              Uri.parse('http://10.0.0.9:8765/tools'),
              'secret',
            ),
            () => MockClient((_) async => failing()),
          ),
          throwsA(anything),
        );
      }
    },
  );

  test('does not follow a redirect to another server', () async {
    final paths = <String>[];
    // Exercise the network proof path without reaching a remote machine.
    // Winsock rejects the unspecified address as a destination.
    final host = Platform.isWindows ? '127.0.0.2' : '0.0.0.0';
    final server = await HttpServer.bind(InternetAddress(host), 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      paths.add('${request.uri}');
      // Following this would look like an older Bridge.
      if (request.uri.path == '/auth/challenge') {
        await request.response.redirect(Uri.parse('/gone'));
      } else {
        request.response.statusCode = 404;
        await request.response.close();
      }
    });
    final channel = BridgeKeyProof.connect(
      Uri.parse('ws://$host:${server.port}?token=secret'),
    );
    await expectLater(channel.ready, throwsA(isA<http.ClientException>()));
    expect(paths, ['/auth/challenge']);
  });

  test('a channel closed before the challenge arrives opens no lasting '
      'socket', () async {
    final pending = Completer<http.Response>();
    WebSocketChannel? inner;
    await http.runWithClient(() async {
      final channel = BridgeKeyProof.connect(
        Uri.parse('ws://10.0.0.9:8765?token=secret'),
        open: (uri) =>
            inner = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:1')),
      );
      await channel.sink.close();
      pending.complete(challenge());
      await pumpEventQueue();
    }, () => MockClient((_) => pending.future));
    expect(inner, isNotNull);
  });

  test('HTTP requests carry a proof bound to their path', () async {
    final headers = await http.runWithClient(
      () => BridgeKeyProof.headers(
        'GET',
        Uri.parse('http://10.0.0.9:8765/tools?refresh=1'),
        'secret',
      ),
      () => MockClient((_) async => challenge()),
    );
    expect(headers, {
      'Authorization':
          'Sozoro-Proof n1.'
          '${BridgeKeyProof.proof('secret', 'http GET /tools', 'n1')}',
    });
  });
}
