import 'dart:async';
import 'dart:collection';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../file_peek/widgets/file_peek_media_preview.dart'
    show resolveFilePeekMediaUrl;
import 'bot_client.dart';
import 'bot_models.dart';

enum BotTtsStatus { idle, loading, playing }

@immutable
class BotTtsPlaybackState {
  const BotTtsPlaybackState({
    this.status = BotTtsStatus.idle,
    this.botId,
    this.postId,
    this.preview = false,
  });

  static const idle = BotTtsPlaybackState();

  final BotTtsStatus status;
  final String? botId;
  final String? postId;
  final bool preview;

  bool get isActive => status != BotTtsStatus.idle;
  bool isBusyFor(String botId, String postId) =>
      !preview && this.botId == botId && this.postId == postId && isActive;
  bool isLoadingFor(String botId, String postId) =>
      !preview &&
      this.botId == botId &&
      this.postId == postId &&
      status == BotTtsStatus.loading;
  bool isPlayingFor(String botId, String postId) =>
      !preview &&
      this.botId == botId &&
      this.postId == postId &&
      status == BotTtsStatus.playing;
  bool get isPreviewActive => preview && isActive;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotTtsPlaybackState &&
          other.status == status &&
          other.botId == botId &&
          other.postId == postId &&
          other.preview == preview;

  @override
  int get hashCode => Object.hash(status, botId, postId, preview);
}

abstract interface class BotTtsAudioBackend {
  Stream<bool> get completed;
  Stream<String> get errors;
  Future<void> playUrl(String url);
  Future<void> stop();
  Future<void> dispose();
}

class MediaKitBotTtsBackend implements BotTtsAudioBackend {
  Player? _player;
  final _completed = StreamController<bool>.broadcast();
  final _errors = StreamController<String>.broadcast();
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _noisySub;
  bool _disposed = false;

  Player _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    MediaKit.ensureInitialized();
    final player = Player();
    _player = player;
    _completedSub = player.stream.completed.listen((done) {
      if (done && !_completed.isClosed) _completed.add(true);
    });
    _errorSub = player.stream.error.listen((err) {
      if (err.isNotEmpty && !_errors.isClosed) _errors.add(err);
    });
    return player;
  }

  Future<void> _activateAudioSession() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      _interruptionSub ??= session.interruptionEventStream.listen((event) {
        if (event.begin) unawaited(stop());
      });
      _noisySub ??= session.becomingNoisyEventStream.listen((_) {
        unawaited(stop());
      });
      await session.setActive(true);
    } catch (_) {
      // Non-fatal on platforms or environments without audio session support.
    }
  }

  Future<void> _deactivateAudioSession() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final session = await AudioSession.instance;
      await session.setActive(false);
    } catch (_) {}
  }

  @override
  Stream<bool> get completed => _completed.stream;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<void> playUrl(String url) async {
    if (_disposed) return;
    await _activateAudioSession();
    if (_disposed) return;
    final player = _ensurePlayer();
    await player.open(Media(url), play: true);
  }

  @override
  Future<void> stop() async {
    final player = _player;
    if (player != null) {
      try {
        await player.stop();
      } catch (_) {}
    }
    await _deactivateAudioSession();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _completedSub?.cancel();
    await _errorSub?.cancel();
    await _interruptionSub?.cancel();
    await _noisySub?.cancel();
    final player = _player;
    _player = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
    }
    await _deactivateAudioSession();
    await _completed.close();
    await _errors.close();
  }
}

class _QueuedItem {
  const _QueuedItem(this.botId, this.postId);
  final String botId;
  final String postId;
}

/// Manages on-demand and auto-read TTS playback for bots with single-stream
/// exclusivity and a FIFO queue for auto-read replies.
class BotTtsPlayer {
  static BotTtsPlayer? _activeInstance;

  /// Stop whichever BotTtsPlayer is currently active (e.g. before voice input).
  static Future<void> stopActive() async {
    await _activeInstance?.stop();
  }

  BotTtsPlayer({
    required this.speakPost,
    required this.speakPreview,
    required this.httpBaseUrl,
    BotTtsAudioBackend? backend,
  }) : _backend = backend ?? MediaKitBotTtsBackend() {
    _completedSub = _backend.completed.listen((done) {
      if (done) _onTrackFinished();
    });
    _errorSub = _backend.errors.listen((_) {
      if (_state.value.status == BotTtsStatus.playing) {
        _onTrackFinished();
      }
    });
  }

  final Future<BotTtsSpeech> Function(String botId, String postId) speakPost;
  final Future<BotTtsSpeech> Function(
    String text, {
    String? botId,
    BotTtsConfig? tts,
  })
  speakPreview;
  final String? Function() httpBaseUrl;
  final BotTtsAudioBackend _backend;

  final _state = ValueNotifier<BotTtsPlaybackState>(BotTtsPlaybackState.idle);
  ValueListenable<BotTtsPlaybackState> get listenable => _state;
  BotTtsPlaybackState get state => _state.value;

  final _queue = Queue<_QueuedItem>();
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  int _generation = 0;
  bool _disposed = false;

  Future<void> togglePost(String botId, String postId) async {
    if (_state.value.isBusyFor(botId, postId)) {
      await stop();
      return;
    }
    await playPostNow(botId, postId);
  }

  Future<void> playPostNow(String botId, String postId) async {
    if (_disposed) return;
    _queue.clear();
    final gen = ++_generation;
    await _backend.stop();
    if (_disposed || gen != _generation) return;
    await _startItem(gen, botId, postId);
  }

  /// Enqueue a newly arrived bot message for sequential auto-read.
  void enqueueAutoRead(String botId, String postId) {
    if (_disposed) return;
    if (_state.value.isBusyFor(botId, postId)) return;
    if (_queue.any((q) => q.botId == botId && q.postId == postId)) return;
    if (_state.value.isActive) {
      _queue.add(_QueuedItem(botId, postId));
      return;
    }
    final gen = ++_generation;
    unawaited(
      _startItem(gen, botId, postId).catchError((_) {
        if (!_disposed && gen == _generation) {
          _advanceQueue(gen);
        }
      }),
    );
  }

  Future<void> playPreview(
    String text, {
    String? botId,
    BotTtsConfig? tts,
  }) async {
    if (_disposed) return;
    _queue.clear();
    final gen = ++_generation;
    await _backend.stop();
    if (_disposed || gen != _generation) return;
    _setState(
      BotTtsPlaybackState(
        status: BotTtsStatus.loading,
        botId: botId,
        preview: true,
      ),
    );
    _activeInstance = this;
    try {
      final speech = await speakPreview(text, botId: botId, tts: tts);
      if (_disposed || gen != _generation) return;
      final resolved = resolveFilePeekMediaUrl(httpBaseUrl(), speech.url);
      if (resolved == null) throw const BotException('tts_failed');
      _setState(
        BotTtsPlaybackState(
          status: BotTtsStatus.playing,
          botId: botId,
          preview: true,
        ),
      );
      await _backend.playUrl(resolved);
    } catch (_) {
      if (!_disposed && gen == _generation) {
        _setState(BotTtsPlaybackState.idle);
      }
      rethrow;
    }
  }

  Future<void> _startItem(int gen, String botId, String postId) async {
    _setState(
      BotTtsPlaybackState(
        status: BotTtsStatus.loading,
        botId: botId,
        postId: postId,
      ),
    );
    _activeInstance = this;
    try {
      final speech = await speakPost(botId, postId);
      if (_disposed || gen != _generation) return;
      final resolved = resolveFilePeekMediaUrl(httpBaseUrl(), speech.url);
      if (resolved == null) throw const BotException('tts_failed');
      _setState(
        BotTtsPlaybackState(
          status: BotTtsStatus.playing,
          botId: botId,
          postId: postId,
        ),
      );
      await _backend.playUrl(resolved);
    } catch (_) {
      if (!_disposed && gen == _generation) {
        _setState(BotTtsPlaybackState.idle);
      }
      rethrow;
    }
  }

  void _onTrackFinished() {
    if (_disposed) return;
    final gen = _generation;
    _advanceQueue(gen);
  }

  void _advanceQueue(int gen) {
    if (_disposed || gen != _generation) return;
    if (_queue.isEmpty) {
      _setState(BotTtsPlaybackState.idle);
      return;
    }
    final next = _queue.removeFirst();
    unawaited(
      _startItem(gen, next.botId, next.postId).catchError((_) {
        if (!_disposed && gen == _generation) {
          _advanceQueue(gen);
        }
      }),
    );
  }

  Future<void> stop() async {
    if (_disposed) return;
    _generation++;
    _queue.clear();
    _setState(BotTtsPlaybackState.idle);
    await _backend.stop();
  }

  void _setState(BotTtsPlaybackState next) {
    if (!_disposed && _state.value != next) {
      _state.value = next;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _queue.clear();
    if (_activeInstance == this) _activeInstance = null;
    await _completedSub?.cancel();
    await _errorSub?.cancel();
    await _backend.dispose();
    _state.dispose();
  }
}
