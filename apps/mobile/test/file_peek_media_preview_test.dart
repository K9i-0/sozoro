import 'dart:async';

import 'package:ccpocket/features/file_peek/widgets/file_peek_media_preview.dart';
import 'package:ccpocket/features/file_peek/widgets/file_peek_media_controls.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

class _FakeVideoPlayerStream extends Fake implements PlayerStream {
  final playingController = StreamController<bool>.broadcast(sync: true);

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
  Stream<VideoParams> get videoParams => const Stream.empty();
  @override
  Stream<String> get error => const Stream.empty();
  @override
  Stream<int?> get width => const Stream.empty();
  @override
  Stream<int?> get height => const Stream.empty();
  @override
  Stream<List<String>> get subtitle => const Stream.empty();

  Future<void> close() => playingController.close();
}

class _FakeVideoPlayer extends Fake implements Player {
  @override
  final _FakeVideoPlayerStream stream = _FakeVideoPlayerStream();
  @override
  PlayerState state = const PlayerState(duration: Duration(seconds: 30));
  @override
  PlatformPlayer? get platform => null;

  int pauseCalls = 0;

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
}
