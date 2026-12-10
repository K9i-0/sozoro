import 'dart:async';

import 'package:ccpocket/features/file_peek/widgets/file_peek_media_preview.dart';
import 'package:ccpocket/features/file_peek/widgets/file_peek_media_controls.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

class _FakeVideoPlayerStream extends Fake implements PlayerStream {
  final playingController = StreamController<bool>.broadcast(sync: true);
  final videoParamsController = StreamController<VideoParams>.broadcast(
    sync: true,
  );
  final widthController = StreamController<int?>.broadcast(sync: true);
  final heightController = StreamController<int?>.broadcast(sync: true);

  @override
  Stream<bool> get playing => playingController.stream;
  @override
  Stream<bool> get completed => const Stream.empty();
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<Duration> get buffer => const Stream.empty();
  @override
  Stream<double> get volume => const Stream.empty();
  @override
  Stream<double> get rate => const Stream.empty();
  @override
  Stream<VideoParams> get videoParams => videoParamsController.stream;
  @override
  Stream<String> get error => const Stream.empty();
  @override
  Stream<int?> get width => widthController.stream;
  @override
  Stream<int?> get height => heightController.stream;
  @override
  Stream<List<String>> get subtitle => const Stream.empty();

  Future<void> close() async {
    await playingController.close();
    await videoParamsController.close();
    await widthController.close();
    await heightController.close();
  }
}

class _FakeVideoPlayer extends Fake implements Player {
  @override
  final _FakeVideoPlayerStream stream = _FakeVideoPlayerStream();
  @override
  PlayerState state = const PlayerState(duration: Duration(seconds: 30));
  @override
  PlatformPlayer? get platform => null;

  int pauseCalls = 0;

  void emitVideoParams(VideoParams params) {
    state = state.copyWith(videoParams: params);
    stream.videoParamsController.add(params);
  }

  void emitDimensions(int? width, int? height) {
    state = state.copyWith(width: width, height: height);
    stream.widthController.add(width);
    stream.heightController.add(height);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    state = state.copyWith(playing: play);
    stream.playingController.add(play);
  }

  @override
  Future<void> play() async {
    state = state.copyWith(playing: true);
    stream.playingController.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    state = state.copyWith(playing: false);
    stream.playingController.add(false);
  }

  @override
  Future<void> stop() async {
    state = state.copyWith(playing: false);
    stream.playingController.add(false);
  }

  @override
  Future<void> dispose() => stream.close();
}

class _FakeVideoController extends Fake implements VideoController {
  _FakeVideoController(this.player);

  @override
  final Player player;

  @override
  final ValueNotifier<PlatformVideoController?> notifier = ValueNotifier(null);

  void disposeNotifier() => notifier.dispose();
}

void main() {
  group('resolveFilePeekMediaUrl', () {
    test('resolves Bridge-relative capability URLs', () {
      expect(
        resolveFilePeekMediaUrl('http://localhost:8765', '/api/media/abc123'),
        'http://localhost:8765/api/media/abc123',
      );
    });

    test('preserves absolute HTTP media URLs', () {
      expect(
        resolveFilePeekMediaUrl(null, 'https://example.com/video.mp4'),
        'https://example.com/video.mp4',
      );
    });

    test('rejects unsupported and unresolved URLs', () {
      expect(resolveFilePeekMediaUrl(null, '/api/media/abc123'), isNull);
      expect(
        resolveFilePeekMediaUrl('http://localhost:8765', 'file:///tmp/a.mp4'),
        isNull,
      );
    });
  });

  group('isFatalFilePeekMediaError', () {
    test('ignores the headless audio-device warning', () {
      expect(
        isFatalFilePeekMediaError(
          'Could not open/initialize audio device -> no sound.',
        ),
        isFalse,
      );
    });

    test('keeps ordinary playback errors fatal', () {
      expect(isFatalFilePeekMediaError('HTTP 404'), isTrue);
    });
  });

  group('filePeekVideoAspectRatio', () {
    test('uses the declared display aspect ratio', () {
      expect(
        filePeekVideoAspectRatio(const VideoParams(aspect: 4 / 3)),
        closeTo(4 / 3, 0.001),
      );
    });

    test('falls back to display dimensions and then 16:9', () {
      expect(
        filePeekVideoAspectRatio(const VideoParams(dw: 1080, dh: 1920)),
        closeTo(9 / 16, 0.001),
      );
      expect(
        filePeekVideoAspectRatio(const VideoParams()),
        closeTo(16 / 9, 0.001),
      );
      expect(filePeekVideoNaturalAspectRatio(const VideoParams()), isNull);
    });

    test('applies 90 and 270 degree rotation metadata to aspect ratio', () {
      expect(
        filePeekVideoAspectRatio(
          const VideoParams(
            w: 1920,
            h: 1080,
            dw: 1920,
            dh: 1080,
            aspect: 16 / 9,
            rotate: 90,
          ),
        ),
        closeTo(9 / 16, 0.001),
      );
      expect(
        filePeekVideoAspectRatio(
          const VideoParams(dw: 1920, dh: 1080, rotate: 270),
        ),
        closeTo(9 / 16, 0.001),
      );
      expect(
        filePeekVideoAspectRatio(
          const VideoParams(dw: 1920, dh: 1080, rotate: -90),
        ),
        closeTo(9 / 16, 0.001),
      );
      expect(
        filePeekVideoAspectRatio(
          const VideoParams(dw: 1920, dh: 1080, aspect: 16 / 9, rotate: 180),
        ),
        closeTo(16 / 9, 0.001),
      );
    });

    test('falls back to player width and height when videoParams is empty', () {
      expect(
        filePeekVideoNaturalAspectRatio(
          const VideoParams(),
          width: 1080,
          height: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
    });
  });

  group('filePeekVideoFullscreenOrientations', () {
    test('chooses landscape for wide videos', () {
      expect(filePeekVideoFullscreenOrientations(16 / 9), const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      expect(filePeekVideoFullscreenOrientations(4 / 3), const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    });

    test('chooses portrait for tall videos', () {
      expect(filePeekVideoFullscreenOrientations(9 / 16), const [
        DeviceOrientation.portraitUp,
      ]);
      expect(filePeekVideoFullscreenOrientations(3 / 4), const [
        DeviceOrientation.portraitUp,
      ]);
    });

    test('leaves square and unknown videos unconstrained', () {
      expect(filePeekVideoFullscreenOrientations(1.0), isEmpty);
      expect(filePeekVideoFullscreenOrientations(1.005), isEmpty);
      expect(filePeekVideoFullscreenOrientations(0.995), isEmpty);
      expect(filePeekVideoFullscreenOrientations(null), isEmpty);
      expect(filePeekVideoFullscreenOrientations(0), isEmpty);
      expect(filePeekVideoFullscreenOrientations(double.nan), isEmpty);
    });
  });

  group('enterFilePeekVideoFullscreen and exitFilePeekVideoFullscreen', () {
    late List<MethodCall> platformCalls;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      platformCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            platformCalls.add(call);
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    test('sets portrait orientation on iOS for portrait video and restores '
        'edgeToEdge on exit', () async {
      await enterFilePeekVideoFullscreen(
        aspectRatio: 9 / 16,
        platform: TargetPlatform.iOS,
        isWeb: false,
      );

      expect(
        platformCalls.any(
          (call) =>
              call.method == 'SystemChrome.setEnabledSystemUIMode' &&
              call.arguments == 'SystemUiMode.immersiveSticky',
        ),
        isTrue,
      );
      expect(
        platformCalls.any(
          (call) =>
              call.method == 'SystemChrome.setPreferredOrientations' &&
              listEquals(call.arguments as List<Object?>?, [
                'DeviceOrientation.portraitUp',
              ]),
        ),
        isTrue,
      );

      platformCalls.clear();
      await exitFilePeekVideoFullscreen(
        platform: TargetPlatform.iOS,
        isWeb: false,
      );

      expect(
        platformCalls.any(
          (call) =>
              call.method == 'SystemChrome.setEnabledSystemUIMode' &&
              call.arguments == 'SystemUiMode.edgeToEdge',
        ),
        isTrue,
      );
      expect(
        platformCalls.any(
          (call) =>
              call.method == 'SystemChrome.setPreferredOrientations' &&
              (call.arguments as List<Object?>).isEmpty,
        ),
        isTrue,
      );
    });

    test('sets landscape orientations on Android for wide video', () async {
      await enterFilePeekVideoFullscreen(
        aspectRatio: 16 / 9,
        platform: TargetPlatform.android,
        isWeb: false,
      );

      expect(
        platformCalls.any(
          (call) =>
              call.method == 'SystemChrome.setPreferredOrientations' &&
              listEquals(call.arguments as List<Object?>?, [
                'DeviceOrientation.landscapeLeft',
                'DeviceOrientation.landscapeRight',
              ]),
        ),
        isTrue,
      );
    });

    test('delegates to native fallback on desktop and web', () async {
      var enterFallbackCalls = 0;
      var exitFallbackCalls = 0;

      await enterFilePeekVideoFullscreen(
        aspectRatio: 9 / 16,
        platform: TargetPlatform.macOS,
        isWeb: false,
        fallback: () async => enterFallbackCalls++,
      );
      await exitFilePeekVideoFullscreen(
        platform: TargetPlatform.macOS,
        isWeb: false,
        fallback: () async => exitFallbackCalls++,
      );
      await enterFilePeekVideoFullscreen(
        aspectRatio: 9 / 16,
        platform: TargetPlatform.iOS,
        isWeb: true,
        fallback: () async => enterFallbackCalls++,
      );
      await exitFilePeekVideoFullscreen(
        platform: TargetPlatform.iOS,
        isWeb: true,
        fallback: () async => exitFallbackCalls++,
      );

      expect(enterFallbackCalls, 2);
      expect(exitFallbackCalls, 2);
      expect(platformCalls, isEmpty);
    });
  });

  group('filePeekVideoViewportHeight', () {
    test('keeps controls usable on narrow phones', () {
      expect(
        filePeekVideoViewportHeight(
          width: 320,
          aspectRatio: 16 / 9,
          maxHeight: 600,
        ),
        filePeekVideoMinimumViewportHeight,
      );
      expect(
        filePeekVideoViewportHeight(
          width: 393,
          aspectRatio: 16 / 9,
          maxHeight: 600,
        ),
        filePeekVideoMinimumViewportHeight,
      );
    });

    test('uses natural media height and respects the available height', () {
      expect(
        filePeekVideoViewportHeight(
          width: 320,
          aspectRatio: 9 / 16,
          maxHeight: 500,
        ),
        500,
      );
    });
  });

  group('file peek media controls', () {
    test('clamps relative seeks to the media bounds', () {
      expect(
        filePeekSeekTarget(
          position: const Duration(seconds: 4),
          duration: const Duration(seconds: 60),
          offset: const Duration(seconds: -10),
        ),
        Duration.zero,
      );
      expect(
        filePeekSeekTarget(
          position: const Duration(seconds: 55),
          duration: const Duration(seconds: 60),
          offset: const Duration(seconds: 10),
        ),
        const Duration(seconds: 60),
      );
    });

    test('formats short and long playback durations', () {
      expect(formatFilePeekMediaDuration(const Duration(seconds: 65)), '1:05');
      expect(
        formatFilePeekMediaDuration(const Duration(hours: 2, seconds: 5)),
        '2:00:05',
      );
    });

    test('offers the supported playback rates', () {
      expect(filePeekPlaybackRates, [0.5, 1.0, 1.5, 2.0]);
    });
  });

  group('FilePeekMediaPreview video background playback', () {
    testWidgets(
      'sets pauseUponEnteringBackgroundMode to false and keeps playing when backgrounded',
      (tester) async {
        final player = _FakeVideoPlayer();
        late _FakeVideoController controller;
        addTearDown(() {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          controller.disposeNotifier();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FilePeekMediaPreview(
                mediaUrl: 'https://example.com/video.mp4',
                isVideo: true,
                playerFactory: () => player,
                videoControllerFactory: (p) =>
                    controller = _FakeVideoController(p),
              ),
            ),
          ),
        );
        await tester.pump();

        final video = tester.widget<Video>(find.byType(Video));
        expect(video.pauseUponEnteringBackgroundMode, isFalse);

        await player.play();
        await tester.pump();
        expect(player.state.playing, isTrue);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        expect(player.pauseCalls, 0);
        expect(player.state.playing, isTrue);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });

  group('FilePeekMediaPreview fullscreen orientation', () {
    late List<MethodCall> platformCalls;

    setUp(() {
      platformCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            platformCalls.add(call);
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    List<List<Object?>> orientationCalls() => platformCalls
        .where((call) => call.method == 'SystemChrome.setPreferredOrientations')
        .map((call) => (call.arguments as List<Object?>).toList())
        .toList();

    Future<_FakeVideoPlayer> pumpVideo(
      WidgetTester tester, {
      VideoParams initialParams = const VideoParams(),
    }) async {
      final player = _FakeVideoPlayer();
      player.state = player.state.copyWith(videoParams: initialParams);
      late _FakeVideoController controller;
      addTearDown(() => controller.disposeNotifier());

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FilePeekMediaPreview(
              mediaUrl: 'https://example.com/video.mp4',
              isVideo: true,
              playerFactory: () => player,
              videoControllerFactory: (p) =>
                  controller = _FakeVideoController(p),
            ),
          ),
        ),
      );
      await tester.pump();
      return player;
    }

    testWidgets(
      'requests portrait orientation in fullscreen for portrait video and restores on exit',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        await pumpVideo(
          tester,
          initialParams: const VideoParams(dw: 1080, dh: 1920, aspect: 9 / 16),
        );

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')),
        );
        await tester.pump();
        await tester.pump();

        expect(orientationCalls(), [
          ['DeviceOrientation.portraitUp'],
        ]);

        platformCalls.clear();
        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')).last,
        );
        await tester.pump();
        await tester.pump();

        expect(orientationCalls(), [<Object?>[]]);
        expect(
          platformCalls.any(
            (call) =>
                call.method == 'SystemChrome.setEnabledSystemUIMode' &&
                call.arguments == 'SystemUiMode.edgeToEdge',
          ),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'rotates portrait video with 90-degree metadata correctly for display and fullscreen',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        await pumpVideo(
          tester,
          initialParams: const VideoParams(
            dw: 1920,
            dh: 1080,
            aspect: 16 / 9,
            rotate: 90,
          ),
        );

        final video = tester.widget<Video>(find.byType(Video));
        expect(video.aspectRatio, closeTo(9 / 16, 0.001));

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')),
        );
        await tester.pump();
        await tester.pump();

        expect(orientationCalls(), [
          ['DeviceOrientation.portraitUp'],
        ]);

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')).last,
        );
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'requests landscape orientations in fullscreen for landscape video',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      (tester) async {
        await pumpVideo(
          tester,
          initialParams: const VideoParams(dw: 1920, dh: 1080, aspect: 16 / 9),
        );

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')),
        );
        await tester.pump();
        await tester.pump();

        expect(orientationCalls(), [
          [
            'DeviceOrientation.landscapeLeft',
            'DeviceOrientation.landscapeRight',
          ],
        ]);

        platformCalls.clear();
        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')).last,
        );
        await tester.pump();
        await tester.pump();

        // Android releases through USER first; a direct release is dropped on
        // a foldable's inner display.
        expect(orientationCalls(), [
          [
            'DeviceOrientation.portraitUp',
            'DeviceOrientation.landscapeLeft',
            'DeviceOrientation.landscapeRight',
          ],
          <Object?>[],
        ]);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'keeps orientation unconstrained in fullscreen for square video',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        await pumpVideo(
          tester,
          initialParams: const VideoParams(dw: 1080, dh: 1080, aspect: 1.0),
        );

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')),
        );
        await tester.pump();
        await tester.pump();

        expect(orientationCalls(), [<Object?>[]]);

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')).last,
        );
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'updates orientation once dimensions arrive after entering fullscreen early',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        final player = await pumpVideo(tester);

        expect(tester.widget<Video>(find.byType(Video)).aspectRatio, isNull);

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')),
        );
        await tester.pump();
        await tester.pump();

        expect(orientationCalls(), [<Object?>[]]);

        player.emitDimensions(1080, 1920);
        await tester.pump();

        expect(orientationCalls(), [
          <Object?>[],
          ['DeviceOrientation.portraitUp'],
        ]);

        await tester.tap(
          find.byKey(const ValueKey('file_peek_video_fullscreen_button')).last,
        );
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });
}
