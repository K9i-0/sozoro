import 'package:ccpocket/services/preferred_orientations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<List<String>> calls;

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            calls.add((call.arguments as List).cast<String>());
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('Android releases a lock through USER, then unspecified', () async {
    await clearPreferredOrientations(
      platform: TargetPlatform.android,
      isWeb: false,
    );

    // A fixed -> unspecified change is dropped on a foldable's inner display,
    // so the release must not go there directly.
    expect(calls, [
      [
        'DeviceOrientation.portraitUp',
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ],
      <String>[],
    ]);
  });

  test('other platforms release a lock with a single empty request', () async {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      calls.clear();
      await clearPreferredOrientations(platform: platform, isWeb: false);
      expect(calls, [<String>[]], reason: '$platform');
    }
    calls.clear();
    await clearPreferredOrientations(
      platform: TargetPlatform.android,
      isWeb: true,
    );
    expect(calls, [<String>[]]);
  });

  test('an empty list is applied as a release', () async {
    await applyPreferredOrientations(
      const [],
      platform: TargetPlatform.android,
      isWeb: false,
    );
    expect(calls.length, 2);
    expect(calls.last, isEmpty);
  });

  test('a non-empty list is applied as is', () async {
    await applyPreferredOrientations(
      const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
      platform: TargetPlatform.android,
      isWeb: false,
    );
    expect(calls, [
      ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'],
    ]);
  });
}
