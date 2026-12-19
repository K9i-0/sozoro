import 'package:ccpocket/utils/file_mention_matcher.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('scoreFileMentionPath', () {
    test('matches exact basename before broader matches', () {
      expect(scoreFileMentionPath('apps/mobile/lib/main.dart', 'main'), 0);
      expect(
        scoreFileMentionPath('apps/mobile/lib/main.dart', 'mai'),
        lessThan(scoreFileMentionPath('apps/mobile/lib/domain.dart', 'mai')),
      );
    });

    test('matches compact fuzzy queries across path segments', () {
      expect(
        scoreFileMentionPath('docs/design/', 'dode'),
        greaterThanOrEqualTo(5),
      );
      expect(scoreFileMentionPath('docs/design/', 'dode'), isNot(-1));
      expect(scoreFileMentionPath('docs/design/api.md', 'dode'), isNot(-1));
    });

    test('keeps direct path contains ahead of fuzzy matches', () {
      final direct = scoreFileMentionPath('docs/design/', 'docs/des');
      final fuzzy = scoreFileMentionPath('docs/design/', 'dode');

      expect(direct, lessThan(fuzzy));
    });

    test('does not fuzzy match single-character queries', () {
      expect(scoreFileMentionPath('docs/design/', 'x'), -1);
    });
  });

  group('rankFileMentions', () {
    test('prefers exact basename over prefix match', () {
      final index = FileMentionSearchIndex.fromPaths([
        'characters/sobaya.jpg.bak',
        'characters/sobaya.jpg',
      ]);

      final results = rankFileMentions(index, 'sobaya.jpg');

      expect(results.map((m) => m.path).toList(), [
        'characters/sobaya.jpg',
        'characters/sobaya.jpg.bak',
      ]);
    });

    test('prefers exact stem match over stem prefix', () {
      final index = FileMentionSearchIndex.fromPaths([
        'apps/mobile/lib/main_helper.dart',
        'apps/mobile/lib/main.dart',
      ]);

      final results = rankFileMentions(index, 'main');

      expect(results.first.path, 'apps/mobile/lib/main.dart');
    });

    test('matches slash and camelCase boundaries cleanly', () {
      final index = FileMentionSearchIndex.fromPaths([
        'assets/cache/sob_old.jpg',
        'characters/Sobaya.jpg',
        'docs/components/sub_object.md',
      ]);

      final results = rankFileMentions(index, 'c/sob');

      expect(results.first.path, 'characters/Sobaya.jpg');
      expect(results.first.matchIndices, [0, 10, 11, 12, 13]);
    });

    test('boosts smart-case exact uppercase matches', () {
      final index = FileMentionSearchIndex.fromPaths([
        'characters/sobaya.jpg',
        'characters/Sobaya.jpg',
      ]);

      final results = rankFileMentions(index, 'Sobaya');

      expect(results.first.path, 'characters/Sobaya.jpg');
    });

    test('ranks shallow characters/Sobaya.jpg ahead of deeper mmu paths', () {
      final index = FileMentionSearchIndex.fromPaths([
        'assets/art/madogiwa_frontier/loading/game/sobaya.jpg',
        'games/flutter/card_game/assets/characters/sobaya.jpg',
        'movies/remotion/019_youtube_flutterkaigi/remotion/public/sobaya.jpg',
        'characters/Sobaya.jpg',
      ]);

      final results = rankFileMentions(index, 'sobaya');

      expect(results.first.path, 'characters/Sobaya.jpg');
    });

    test('applies frecency boost to frequently mentioned files', () {
      final index = FileMentionSearchIndex.fromPaths([
        'characters/Sobaya.jpg',
        'games/flutter/card_game/assets/characters/sobaya.jpg',
      ]);

      final results = rankFileMentions(
        index,
        'sobaya',
        frecencyScores: const {
          'games/flutter/card_game/assets/characters/sobaya.jpg': 5.0,
        },
      );

      expect(
        results.first.path,
        'games/flutter/card_game/assets/characters/sobaya.jpg',
      );
    });

    test('returns ascending matchIndices aligned to query characters', () {
      final index = FileMentionSearchIndex.fromPaths([
        'apps/mobile/lib/utils/file_mention_matcher.dart',
      ]);

      final results = rankFileMentions(index, 'fmm');

      expect(results, hasLength(1));
      final match = results.single;
      expect(match.matchIndices, hasLength(3));
      for (var i = 1; i < match.matchIndices.length; i++) {
        expect(match.matchIndices[i], greaterThan(match.matchIndices[i - 1]));
      }
      final aligned = [
        for (final idx in match.matchIndices) match.path[idx].toLowerCase(),
      ].join();
      expect(aligned, 'fmm');
    });

    test('matches Japanese filenames accurately', () {
      final index = FileMentionSearchIndex.fromPaths([
        'docs/design.md',
        '資料/そばや設計書.md',
        'メモ/その他.txt',
      ]);

      final results = rankFileMentions(index, 'そばや');

      expect(results.map((m) => m.path).toList(), ['資料/そばや設計書.md']);
      expect(results.single.matchIndices, [3, 4, 5]);
    });

    test('filters single-character queries strictly', () {
      final index = FileMentionSearchIndex.fromPaths([
        'docs/design/',
        'alpha/beta.dart',
        'xenon/file.dart',
      ]);

      expect(rankFileMentions(index, 'x').map((m) => m.path), [
        'xenon/file.dart',
      ]);
    });

    test('respects empty-query frecency then depth then length then alpha', () {
      final index = FileMentionSearchIndex.fromPaths([
        'a/b/c.dart',
        'z.dart',
        'b.dart',
        'a.dart',
        'deep/nested/hot.dart',
      ]);

      final results = rankFileMentions(
        index,
        '',
        frecencyScores: const {'deep/nested/hot.dart': 2.0},
      );

      expect(results.map((m) => m.path).toList(), [
        'deep/nested/hot.dart',
        'a.dart',
        'b.dart',
        'z.dart',
        'a/b/c.dart',
      ]);
    });

    test('handles length-expanding Unicode queries like Turkish İ safely', () {
      final index = FileMentionSearchIndex.fromPaths([
        'docs/İstanbul.md',
        'characters/Sobaya.jpg',
      ]);

      final results = rankFileMentions(index, 'İ');
      expect(results.map((m) => m.path), contains('docs/İstanbul.md'));

      final multi = rankFileMentions(index, 'İs');
      expect(multi, isNotEmpty);
      expect(multi.first.path, 'docs/İstanbul.md');
    });

    test('ranks 36,000 entries well under 50ms', () {
      final paths = List<String>.generate(36000, (i) {
        if (i == 5798) return 'characters/Sobaya.jpg';
        if (i == 12000) {
          return 'assets/art/madogiwa_frontier/loading/game/sobaya.jpg';
        }
        if (i == 24000) {
          return 'games/flutter/card_game/assets/characters/sobaya.jpg';
        }
        return 'modules/pkg_${i ~/ 1000}/feature_${i % 100}/item_$i.dart';
      });
      final index = FileMentionSearchIndex.fromPaths(paths);

      // Warm up JIT once before measuring.
      rankFileMentions(index, 'sobaya');

      final sw = Stopwatch()..start();
      final results = rankFileMentions(index, 'sobaya');
      sw.stop();

      debugPrint(
        '[benchmark] rankFileMentions(36k, "sobaya") = ${sw.elapsedMicroseconds / 1000}ms',
      );
      expect(results.first.path, 'characters/Sobaya.jpg');
      expect(sw.elapsedMilliseconds, lessThan(50));
    });
  });

  group('FileMentionSearchRunner', () {
    test('uses worker isolate cleanly for >5,000 entries', () async {
      final runner = FileMentionSearchRunner();
      addTearDown(runner.dispose);

      final paths = List<String>.generate(6000, (i) {
        if (i == 5500) return 'characters/Sobaya.jpg';
        return 'assets/dir_${i ~/ 200}/file_$i.png';
      });
      runner.updatePaths(paths);

      List<FileMentionMatch>? firstResult;
      List<FileMentionMatch>? secondResult;
      runner.search(
        query: 'file_1',
        onResults: (matches) => firstResult = matches,
      );
      runner.search(
        query: 'sobaya',
        onResults: (matches) => secondResult = matches,
      );

      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (secondResult == null && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(firstResult, isNull);
      expect(secondResult, isNotNull);
      expect(secondResult!.first.path, 'characters/Sobaya.jpg');
    });

    test(
      'survives Turkish İ query and drops stale results on shrink',
      () async {
        final runner = FileMentionSearchRunner();
        addTearDown(runner.dispose);

        final largePaths = List<String>.generate(6000, (i) {
          if (i == 5500) return 'characters/Sobaya.jpg';
          if (i == 5501) return 'docs/İstanbul.md';
          return 'assets/dir_${i ~/ 200}/file_$i.png';
        });
        runner.updatePaths(largePaths);

        List<FileMentionMatch>? unicodeResult;
        runner.search(query: 'İs', onResults: (m) => unicodeResult = m);
        final d1 = DateTime.now().add(const Duration(seconds: 5));
        while (unicodeResult == null && DateTime.now().isBefore(d1)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(unicodeResult, isNotNull);

        // Worker must remain healthy after the Unicode query.
        List<FileMentionMatch>? afterResult;
        runner.search(query: 'sobaya', onResults: (m) => afterResult = m);
        final d2 = DateTime.now().add(const Duration(seconds: 5));
        while (afterResult == null && DateTime.now().isBefore(d2)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(afterResult?.first.path, 'characters/Sobaya.jpg');

        // Transitioning from >5000 to <=5000 must drop any in-flight worker reply.
        List<FileMentionMatch>? staleResult;
        runner.search(query: 'file_1', onResults: (m) => staleResult = m);
        runner.updatePaths(const ['small/a.dart']);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(staleResult, isNull);
      },
    );
  });

  group('extractFileMentionQuery', () {
    test('allows start, whitespace, ASCII delimiters, and Japanese text', () {
      expect(extractFileMentionQuery('@sob', 4), 'sob');
      expect(extractFileMentionQuery('check @sob', 10), 'sob');
      expect(extractFileMentionQuery('(@sob)', 5), 'sob');
      expect(extractFileMentionQuery('この@sob', 6), 'sob');
      expect(extractFileMentionQuery('「@sob」', 5), 'sob');
      expect(extractFileMentionQuery('確認：@sob', 7), 'sob');
      expect(extractFileMentionQuery('テスト・@sob', 8), 'sob');
    });

    test('rejects email addresses and whitespace inside query', () {
      expect(extractFileMentionQuery('foo@bar.com', 11), isNull);
      expect(extractFileMentionQuery('a.b@c', 5), isNull);
      expect(extractFileMentionQuery('a_b@c', 5), isNull);
      expect(extractFileMentionQuery('a+b@c', 5), isNull);
      expect(extractFileMentionQuery('a-b@c', 5), isNull);
      expect(extractFileMentionQuery('@foo bar', 8), isNull);
    });
  });
}
