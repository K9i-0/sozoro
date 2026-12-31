import 'package:ccpocket/services/file_picker_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pickFiles', () {
    test(
      'Android keeps names and leaves out files that are too large',
      () async {
        const channel = MethodChannel('ccpocket/file_picker');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        Object? sent;
        var paths = <String?>['/cache/picked_files/1/0/server.log', null];
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'pick');
          sent = call.arguments;
          return paths;
        });
        var picked = await pickFiles(maxBytes: 10);
        expect(picked.files.single.name, 'server.log');
        expect(picked.tooLarge, isTrue);

        expect(sent, {'maxBytes': 10});

        paths = [];
        picked = await pickFiles(maxBytes: 10, androidTypes: ['video/*']);
        expect(sent, {
          'maxBytes': 10,
          'mimeTypes': ['video/*'],
        });
        expect(picked.files, isEmpty);
        expect(picked.tooLarge, isFalse);
      },
    );
  });
}
