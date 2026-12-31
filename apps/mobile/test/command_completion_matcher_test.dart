import 'package:flutter_test/flutter_test.dart';

import 'package:ccpocket/utils/command_completion_matcher.dart';

void main() {
  group('commandCompletionScore', () {
    test('keeps matching scoped by trigger', () {
      expect(commandCompletionScore(r'$skills', r'$skills'), 0);
      expect(commandCompletionScore('@skills', r'$skills'), -1);
      expect(commandCompletionScore('/skills', r'$skills'), -1);
    });

    test('preserves original order for trigger-only query', () {
      final ranked = rankCommandCompletions(
        ['/review', '/compact', '/context'],
        '/',
        (command) => command,
      );

      expect(ranked, ['/review', '/compact', '/context']);
    });

    test('matches namespaced command segments', () {
      expect(
        commandCompletionScore(r'$superpowers:writing-skills', r'$skills'),
        isNonNegative,
      );
      expect(
        commandCompletionScore(r'$superpowers:writing-plans', r'$plans'),
        isNonNegative,
      );
    });

    test('matches compact subsequences for fuzzy discovery', () {
      expect(
        commandCompletionScore(r'$superpowers:writing-skills', r'$suwr'),
        isNonNegative,
      );
    });

    test('ranks prefix and segment matches before fuzzy matches', () {
      final ranked = rankCommandCompletions(
        [
          r'$superpowers:writing-skills',
          r'$skills',
          r'$superpowers',
          r'@superpowers:writing-skills',
        ],
        r'$skills',
        (command) => command,
      );

      expect(ranked, [r'$skills', r'$superpowers:writing-skills']);
    });

    test('ranks tighter fuzzy matches ahead of looser fuzzy matches', () {
      final ranked = rankCommandCompletions(
        [r'$sample:utility-workflows', r'$superpowers:writing-skills'],
        r'$suwr',
        (command) => command,
      );

      expect(ranked.first, r'$superpowers:writing-skills');
    });
  });

  group('ranking by usage', () {
    List<String> rank(
      List<String> commands,
      String query,
      Map<String, double> usage,
    ) => rankCommandCompletions(
      commands,
      query,
      (command) => command,
      usageOf: (command) => usage[command] ?? 0,
    );

    test('puts used commands first for a trigger-only query', () {
      expect(
        rank(
          ['/review', '/compact', '/context', '/cost'],
          '/',
          {'/context': 1, '/cost': 3},
        ),
        ['/cost', '/context', '/review', '/compact'],
      );
    });

    test('lets a habit pass a slightly better match', () {
      const commands = ['/review', '/self-review'];
      expect(rank(commands, '/rev', {}), commands);
      expect(rank(commands, '/rev', {'/self-review': 1}), commands);
      expect(rank(commands, '/rev', {'/self-review': 5}), [
        '/self-review',
        '/review',
      ]);
    });

    test('keeps an exact match first', () {
      expect(
        rank(['/self-review', '/review'], '/review', {'/self-review': 1000}),
        ['/review', '/self-review'],
      );
    });

    test('never puts a mid-word match before a prefix match', () {
      expect(rank(['/preview', '/review'], '/rev', {'/preview': 1000}), [
        '/review',
        '/preview',
      ]);
    });

    test('does not add commands that do not match', () {
      expect(rank(['/compact', '/review'], '/rev', {'/compact': 1000}), [
        '/review',
      ]);
    });
  });
}
