import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:ccpocket/features/file_peek/playback/background_media_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _Streams extends Fake implements PlayerStream {
  final changes = StreamController<bool>.broadcast(sync: true);
  final completions = StreamController<bool>.broadcast(sync: true);
  final positions = StreamController<Duration>.broadcast(sync: true);
  final durations = StreamController<Duration>.broadcast(sync: true);
  final rates = StreamController<double>.broadcast(sync: true);
  @override
  Stream<bool> get playing => changes.stream;
  @override
  Stream<bool> get completed => completions.stream;
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<Duration> get position => positions.stream;
  @override
  Stream<Duration> get duration => durations.stream;
  @override
  Stream<double> get rate => rates.stream;

  void closeAll() {
    changes.close();
    completions.close();
    positions.close();
    durations.close();
    rates.close();
  }
}

class _Player extends Fake implements Player {
  @override
  final _Streams stream = _Streams();
  @override
  PlayerState state = const PlayerState(duration: Duration(minutes: 2));
  int pauses = 0;
  @override
  Future<void> play() async {
    state = state.copyWith(playing: true, completed: false);
    stream.changes.add(true);
  }

  @override
  Future<void> pause() async {
    pauses++;
    state = state.copyWith(playing: false);
    stream.changes.add(false);
  }

  void complete() {
    state = state.copyWith(completed: true);
    stream.completions.add(true);
  }

  @override
  Future<void> seek(Duration position) async {
    state = state.copyWith(position: position);
  }
}

class _AsyncSeekPlayer extends _Player {
  // Mimics media_kit's NativePlayer.seek: returns before mpv emits time-pos
  // into player.state.position.
  Duration? lastRequestedSeek;

  @override
  Future<void> seek(Duration position) async {
    lastRequestedSeek = position;
  }
}

void main() {
  test(
    'OS controls share preview playback and stop dismisses controls',
    () async {
      final handler = BackgroundMediaHandler();
      final player = _Player();
      addTearDown(player.stream.changes.close);
      handler.attach(player, 'preview');
      expect(handler.mediaItem.value!.duration, const Duration(minutes: 2));
      await handler.play();
      expect(player.state.playing, isTrue);
      expect(handler.playbackState.value.playing, isTrue);
      await handler.seek(const Duration(seconds: 12));
      expect(player.state.position, const Duration(seconds: 12));
      await handler.pause();
      expect(handler.playbackState.value.playing, isFalse);
      await handler.play();
      await handler.stop();
      expect(player.state.playing, isFalse);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
      await player.play();
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.ready,
      );
      handler.detach(player);
      expect(handler.mediaItem.value, isNull);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
    },
  );
  test(
    'replacement pauses old preview and ignores its later disposal',
    () async {
      final handler = BackgroundMediaHandler();
      final old = _Player();
      final current = _Player();
      addTearDown(old.stream.changes.close);
      addTearDown(current.stream.changes.close);
      handler.attach(old, 'old');
      await old.play();
      handler.attach(current, 'current');
      expect(old.pauses, 1);
      handler.detach(old);
      await handler.play();
      expect(current.state.playing, isTrue);
      expect(handler.mediaItem.value!.id, 'current');
      handler.detach(current);
      await handler.play();
      expect(handler.playbackState.value.playing, isFalse);
    },
  );

  test('position ticks do not spam playbackState publications, while seek publishes', () async {
    final handler = BackgroundMediaHandler();
    final player = _Player();
    addTearDown(player.stream.closeAll);

    final states = <PlaybackState>[];
    final sub = handler.playbackState.listen(states.add);
    addTearDown(sub.cancel);

    handler.attach(player, 'preview');
    await handler.play();
    await Future<void>.delayed(Duration.zero);
    final countAfterPlay = states.length;

    // Simulate rapid playback position ticks from libmpv.
    for (var i = 1; i <= 20; i++) {
      player.state = player.state.copyWith(position: Duration(seconds: i));
      player.stream.positions.add(Duration(seconds: i));
    }
    await Future<void>.delayed(Duration.zero);

    // Position ticks must NOT trigger playbackState IPC updates.
    expect(states.length, countAfterPlay);

    // Explicit seek updates playbackState once with the new position.
    await handler.seek(const Duration(seconds: 42));
    await Future<void>.delayed(Duration.zero);
    expect(states.length, countAfterPlay + 1);
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(seconds: 42),
    );

    handler.detach(player);
  });

  test(
    'ensureInitialized attaches native Android service lazily and deduplicates '
    'concurrent calls',
    () async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      BackgroundMediaHandler.instance = null;

      var nativeAttachCalls = 0;
      var initCalls = 0;
      final initGate = Completer<BackgroundMediaHandler>();

      BackgroundMediaHandler.ensureNativeServiceAttachedOverride = () async {
        nativeAttachCalls++;
      };
      BackgroundMediaHandler.audioServiceInitOverride = () {
        initCalls++;
        return initGate.future;
      };

      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
        BackgroundMediaHandler.instance = null;
        BackgroundMediaHandler.ensureNativeServiceAttachedOverride = null;
        BackgroundMediaHandler.audioServiceInitOverride = null;
      });

      final first = BackgroundMediaHandler.ensureInitialized();
      final second = BackgroundMediaHandler.ensureInitialized();
      await Future<void>.delayed(Duration.zero);

      expect(nativeAttachCalls, 1);
      expect(initCalls, 1);

      final created = BackgroundMediaHandler();
      initGate.complete(created);
      await Future.wait([first, second]);

      expect(BackgroundMediaHandler.instance, same(created));

      // Subsequent calls are no-ops.
      await BackgroundMediaHandler.ensureInitialized();
      expect(nativeAttachCalls, 1);
      expect(initCalls, 1);
    },
  );

  test('seek and notifySeeked publish sought position even before player.state.position updates', () async {
    final handler = BackgroundMediaHandler();
    final player = _AsyncSeekPlayer()
      ..state = const PlayerState(
        playing: true,
        position: Duration(seconds: 5),
        duration: Duration(minutes: 2),
      );
    addTearDown(player.stream.closeAll);

    handler.attach(player, 'async-seek');
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(seconds: 5),
    );

    // OS control seek publishes the target position without waiting for mpv.
    await handler.seek(const Duration(seconds: 47));
    expect(player.lastRequestedSeek, const Duration(seconds: 47));
    expect(player.state.position, const Duration(seconds: 5));
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(seconds: 47),
    );

    // In-app seek clamps out-of-range positions to [0, duration].
    handler.notifySeeked(player, const Duration(minutes: 5));
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(minutes: 2),
    );

    handler.notifySeeked(player, const Duration(seconds: -3));
    expect(handler.playbackState.value.updatePosition, Duration.zero);

    handler.detach(player);
  });

  group('BackgroundMediaHandler.isActivelyPlaying', () {
    test(
      'tracks playing -> paused, stopped, completed, and detached transitions',
      () async {
        final handler = BackgroundMediaHandler();
        final player = _Player();
        final events = <bool>[];
        void listener() => events.add(BackgroundMediaHandler.isActivelyPlaying);

        BackgroundMediaHandler.instance = null;
        BackgroundMediaHandler.activelyPlayingListenable.addListener(listener);
        addTearDown(() {
          BackgroundMediaHandler.activelyPlayingListenable.removeListener(
            listener,
          );
          BackgroundMediaHandler.instance = null;
          player.stream.closeAll();
        });

        expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);

        BackgroundMediaHandler.instance = handler;
        handler.attach(player, 'track-1');
        expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);
        expect(events, isEmpty);

        // Playing -> paused
        await handler.play();
        expect(BackgroundMediaHandler.isActivelyPlaying, isTrue);
        expect(handler.isPlaying, isTrue);
        await handler.pause();
        expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);
        expect(handler.isPlaying, isFalse);

        // Playing -> stopped
        await handler.play();
        expect(BackgroundMediaHandler.isActivelyPlaying, isTrue);
        await handler.stop();
        expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);

        // Playing -> completed (even if player.state.playing is still true)
        await handler.play();
        expect(BackgroundMediaHandler.isActivelyPlaying, isTrue);
        player.complete();
        expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);

        // Playing -> detached
        await handler.play();
        expect(BackgroundMediaHandler.isActivelyPlaying, isTrue);
        handler.detach(player);
        expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);

        expect(events, [true, false, true, false, true, false, true, false]);
      },
    );

    test('ignores non-singleton handlers, resets on instance clear, and avoids flicker on active replacement', () async {
      final active = BackgroundMediaHandler();
      final other = BackgroundMediaHandler();
      final first = _Player();
      final second = _Player()
        ..state = const PlayerState(
          playing: true,
          duration: Duration(minutes: 2),
        );
      final pausedReplacement = _Player();
      final events = <bool>[];
      void listener() => events.add(BackgroundMediaHandler.isActivelyPlaying);

      BackgroundMediaHandler.instance = active;
      BackgroundMediaHandler.activelyPlayingListenable.addListener(listener);
      addTearDown(() {
        BackgroundMediaHandler.activelyPlayingListenable.removeListener(
          listener,
        );
        BackgroundMediaHandler.instance = null;
        first.stream.closeAll();
        second.stream.closeAll();
        pausedReplacement.stream.closeAll();
      });

      // A non-instance handler must not affect the global signal.
      other.attach(pausedReplacement, 'other');
      await other.play();
      expect(other.isPlaying, isTrue);
      expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);
      expect(events, isEmpty);
      await other.pause();
      other.detach(pausedReplacement);

      // Replacing a playing player with another already-playing player must
      // not emit a spurious false transition.
      active.attach(first, 'first');
      await active.play();
      expect(events, [true]);
      active.attach(second, 'second');
      expect(BackgroundMediaHandler.isActivelyPlaying, isTrue);
      expect(events, [true]);

      // Replacing with a paused player transitions to false once.
      active.attach(pausedReplacement, 'paused');
      expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);
      expect(events, [true, false]);

      // Clearing instance while playing resets the global signal.
      await active.play();
      expect(BackgroundMediaHandler.isActivelyPlaying, isTrue);
      BackgroundMediaHandler.instance = null;
      expect(BackgroundMediaHandler.isActivelyPlaying, isFalse);
      expect(events, [true, false, true, false]);
    });
  });
}
