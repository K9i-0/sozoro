import 'file_mention_matcher.dart';

/// Synchronous fallback search runner for platforms without `dart:isolate`.
class FileMentionSearchRunner {
  static const int isolateThreshold = 5000;

  List<String> _paths = const [];
  FileMentionSearchIndex _index = FileMentionSearchIndex.empty;

  void updatePaths(List<String> paths) {
    if (identical(paths, _paths)) return;
    _paths = paths;
    _index = paths.isEmpty
        ? FileMentionSearchIndex.empty
        : FileMentionSearchIndex.fromPaths(paths);
  }

  void search({
    required String query,
    Map<String, double> frecencyScores = const {},
    int limit = 15,
    required void Function(List<FileMentionMatch> matches) onResults,
  }) {
    onResults(
      rankFileMentions(
        _index,
        query,
        frecencyScores: frecencyScores,
        limit: limit,
      ),
    );
  }

  void cancelPending() {}

  void dispose() {}
}
