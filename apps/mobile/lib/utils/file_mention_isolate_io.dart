import 'dart:async';
import 'dart:isolate';

import 'file_mention_matcher.dart';

const int _cmdSetPaths = 1;
const int _cmdSearch = 2;
const int _cmdDispose = 3;

/// Runs fuzzy file-mention search synchronously for smaller repos and offloads
/// repos larger than [isolateThreshold] entries to a single persistent worker
/// isolate so keystrokes never drop frames.
class FileMentionSearchRunner {
  static const int isolateThreshold = 5000;

  List<String> _paths = const [];
  FileMentionSearchIndex _syncIndex = FileMentionSearchIndex.empty;
  bool _useIsolate = false;

  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  SendPort? _workerPort;
  bool _spawning = false;
  bool _disposed = false;

  List<String>? _pendingPaths;
  ({int seq, String query, Map<String, double> frecency, int limit})?
  _pendingSearch;

  int _seq = 0;
  int _activeSeq = 0;
  void Function(List<FileMentionMatch> matches)? _latestCallback;

  void updatePaths(List<String> paths) {
    if (_disposed || identical(paths, _paths)) return;
    _paths = paths;
    _useIsolate = paths.length > isolateThreshold;

    if (!_useIsolate) {
      _syncIndex = paths.isEmpty
          ? FileMentionSearchIndex.empty
          : FileMentionSearchIndex.fromPaths(paths);
      _pendingPaths = null;
      cancelPending();
      // Drop any large cached index retained by an inactive worker isolate.
      _workerPort?.send((_cmdSetPaths, const <String>[]));
      return;
    }

    _syncIndex = FileMentionSearchIndex.empty;
    final port = _workerPort;
    if (port != null) {
      port.send((_cmdSetPaths, paths));
    } else {
      _pendingPaths = paths;
      _ensureIsolate();
    }
  }

  void search({
    required String query,
    Map<String, double> frecencyScores = const {},
    int limit = 15,
    required void Function(List<FileMentionMatch> matches) onResults,
  }) {
    if (_disposed) return;
    final seq = ++_seq;
    _activeSeq = seq;

    if (!_useIsolate) {
      _latestCallback = null;
      onResults(
        rankFileMentions(
          _syncIndex,
          query,
          frecencyScores: frecencyScores,
          limit: limit,
        ),
      );
      return;
    }

    _latestCallback = onResults;
    final port = _workerPort;
    if (port != null) {
      port.send((_cmdSearch, seq, query, frecencyScores, limit));
    } else {
      _pendingSearch = (
        seq: seq,
        query: query,
        frecency: frecencyScores,
        limit: limit,
      );
      _ensureIsolate();
    }
  }

  void cancelPending() {
    _activeSeq = ++_seq;
    _latestCallback = null;
    _pendingSearch = null;
  }

  void _resetWorkerState({required bool notifyPending}) {
    _spawning = false;
    _workerPort = null;
    _isolate = null;
    _receivePort?.close();
    _receivePort = null;
    _errorPort?.close();
    _errorPort = null;
    _exitPort?.close();
    _exitPort = null;
    if (notifyPending && !_disposed) {
      final callback = _latestCallback;
      _latestCallback = null;
      _pendingSearch = null;
      callback?.call(const []);
    }
  }

  void _ensureIsolate() {
    if (_spawning || _workerPort != null || _disposed) return;
    _spawning = true;
    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    _receivePort = receivePort;
    _errorPort = errorPort;
    _exitPort = exitPort;

    errorPort.listen((Object? _) {
      if (_disposed || !identical(_errorPort, errorPort)) return;
      _isolate?.kill(priority: Isolate.immediate);
      _resetWorkerState(notifyPending: true);
    });

    exitPort.listen((Object? _) {
      if (_disposed || !identical(_exitPort, exitPort)) return;
      _resetWorkerState(notifyPending: true);
    });

    receivePort.listen((message) {
      if (_disposed || !identical(_receivePort, receivePort)) return;
      if (message is SendPort) {
        _workerPort = message;
        final pendingPaths = _pendingPaths;
        _pendingPaths = null;
        if (pendingPaths != null) {
          message.send((_cmdSetPaths, pendingPaths));
        }
        final pendingSearch = _pendingSearch;
        _pendingSearch = null;
        if (pendingSearch != null && pendingSearch.seq == _activeSeq) {
          message.send((
            _cmdSearch,
            pendingSearch.seq,
            pendingSearch.query,
            pendingSearch.frecency,
            pendingSearch.limit,
          ));
        }
        return;
      }

      if (message is (int, List<String>, List<double>, List<List<int>>)) {
        final (seq, paths, scores, indices) = message;
        if (seq != _activeSeq) return;
        final callback = _latestCallback;
        if (callback == null) return;
        final matches = List<FileMentionMatch>.generate(
          paths.length,
          (i) => FileMentionMatch(
            path: paths[i],
            rankScore: scores[i],
            matchIndices: indices[i],
          ),
          growable: false,
        );
        callback(matches);
      }
    });

    unawaited(
      Isolate.spawn(
            _workerMain,
            receivePort.sendPort,
            onError: errorPort.sendPort,
            onExit: exitPort.sendPort,
          )
          .then((isolate) {
            if (_disposed || !identical(_receivePort, receivePort)) {
              isolate.kill(priority: Isolate.immediate);
              return;
            }
            _spawning = false;
            _isolate = isolate;
          })
          .catchError((Object _) {
            if (_disposed || !identical(_receivePort, receivePort)) return;
            final pending = _pendingSearch;
            final callback = _latestCallback;
            _resetWorkerState(notifyPending: false);
            // Fallback to synchronous search if isolate spawn fails.
            _useIsolate = false;
            _syncIndex = FileMentionSearchIndex.fromPaths(_paths);
            if (pending != null && pending.seq == _activeSeq) {
              callback?.call(
                rankFileMentions(
                  _syncIndex,
                  pending.query,
                  frecencyScores: pending.frecency,
                  limit: pending.limit,
                ),
              );
            }
          }),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _latestCallback = null;
    _pendingPaths = null;
    _pendingSearch = null;
    final port = _workerPort;
    final isolate = _isolate;
    _resetWorkerState(notifyPending: false);
    if (port != null) {
      port.send((_cmdDispose,));
    }
    isolate?.kill(priority: Isolate.immediate);
  }
}

void _workerMain(SendPort mainPort) {
  final workerPort = ReceivePort();
  mainPort.send(workerPort.sendPort);
  var index = FileMentionSearchIndex.empty;

  workerPort.listen((message) {
    try {
      if (message is (int, List<String>) && message.$1 == _cmdSetPaths) {
        index = message.$2.isEmpty
            ? FileMentionSearchIndex.empty
            : FileMentionSearchIndex.fromPaths(message.$2);
        return;
      }
      if (message is (int, int, String, Map<String, double>, int) &&
          message.$1 == _cmdSearch) {
        final (_, seq, query, frecency, limit) = message;
        try {
          final matches = rankFileMentions(
            index,
            query,
            frecencyScores: frecency,
            limit: limit,
          );
          final paths = [for (final m in matches) m.path];
          final scores = [for (final m in matches) m.rankScore];
          final indices = [for (final m in matches) m.matchIndices];
          mainPort.send((seq, paths, scores, indices));
        } catch (_) {
          mainPort.send((
            seq,
            const <String>[],
            const <double>[],
            const <List<int>>[],
          ));
        }
        return;
      }
      if (message is (int,) && message.$1 == _cmdDispose) {
        workerPort.close();
      }
    } catch (_) {
      if (message is (int, List<String>) && message.$1 == _cmdSetPaths) {
        index = FileMentionSearchIndex.empty;
      }
    }
  });
}
