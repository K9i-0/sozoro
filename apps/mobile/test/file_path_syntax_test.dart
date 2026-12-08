import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_kit/markdown_kit.dart';

import 'package:ccpocket/features/file_peek/file_path_syntax.dart';

/// Parses [input] and returns backtick inline-code paths matching
/// [FilePathSyntax.isBacktickFilePath].
List<String> _detectFilePaths(String input, Set<String> knownSuffixes) {
  final doc = GfmMarkdownParser().parse(input);
  final paths = <String>[];
  void visit(List<MarkdownInline> inlines) {
    for (final inline in inlines) {
      switch (inline) {
        case InlineCodeInline(:final code):
          if (FilePathSyntax.isBacktickFilePath(code, knownSuffixes)) {
            paths.add(code);
          }
        case EmphasisInline(:final children):
        case StrongInline(:final children):
        case StrikethroughInline(:final children):
        case UnderlineInline(:final children):
        case SubscriptInline(:final children):
        case SuperscriptInline(:final children):
        case KeyboardInline(:final children):
          visit(children);
        default:
          break;
      }
    }
  }

  for (final block in doc.blocks) {
    if (block is ParagraphBlock) {
      visit(block.inlines);
    }
  }
  return paths;
}

/// Parses [input] with [BareFilePathRule] and returns both backtick and bare
/// detected file paths in reading order.
List<String> _detectAllFilePaths(String input, Set<String> knownSuffixes) {
  final parser = GfmMarkdownParser(
    options: MarkdownParserOptions(
      inlineRules: [BareFilePathRule(knownPathSuffixes: knownSuffixes)],
    ),
  );
  final doc = parser.parse(input);
  final paths = <String>[];
  void visit(List<MarkdownInline> inlines) {
    for (final inline in inlines) {
      switch (inline) {
        case InlineCodeInline(:final code):
          if (FilePathSyntax.isBacktickFilePath(code, knownSuffixes)) {
            paths.add(code);
          }
        case CustomInline(:final kind, :final data, :final text)
            when kind == kFilePathInlineKind:
          paths.add(data['path'] as String? ?? text);
        case EmphasisInline(:final children):
        case StrongInline(:final children):
        case StrikethroughInline(:final children):
        case UnderlineInline(:final children):
        case SubscriptInline(:final children):
        case SuperscriptInline(:final children):
        case KeyboardInline(:final children):
          visit(children);
        default:
          break;
      }
    }
  }

  for (final block in doc.blocks) {
    if (block is ParagraphBlock) {
      visit(block.inlines);
    }
  }
  return paths;
}

void main() {
  group('FilePathSyntax.buildSuffixSet', () {
    test('caches suffixes for the same file-list state', () {
      final files = <String>['lib/main.dart', 'README.md'];

      final first = FilePathSyntax.cachedSuffixSet(files);
      final second = FilePathSyntax.cachedSuffixSet(files);

      expect(identical(first, second), isTrue);
      expect(first, containsAll({'lib/main.dart', 'main.dart', 'README.md'}));
    });

    test('invalidates cached suffixes when the same list is mutated', () {
      final files = <String>['lib/main.dart'];

      final first = FilePathSyntax.cachedSuffixSet(files);
      files[0] = 'lib/other.dart';
      final second = FilePathSyntax.cachedSuffixSet(files);

      expect(first, contains('main.dart'));
      expect(second, containsAll({'lib/other.dart', 'other.dart'}));
      expect(second, isNot(contains('main.dart')));
      expect(() => second.add('unexpected.dart'), throwsUnsupportedError);
    });

    test('generates all suffixes for a path', () {
      final suffixes = FilePathSyntax.buildSuffixSet([
        'lib/models/messages.dart',
      ]);
      expect(suffixes, contains('lib/models/messages.dart'));
      expect(suffixes, contains('models/messages.dart'));
      expect(suffixes, contains('messages.dart'));
    });

    test('handles single-segment paths', () {
      final suffixes = FilePathSyntax.buildSuffixSet(['package.json']);
      expect(suffixes, contains('package.json'));
      expect(suffixes, hasLength(1));
    });

    test('handles multiple files', () {
      final suffixes = FilePathSyntax.buildSuffixSet([
        'lib/main.dart',
        'pubspec.yaml',
      ]);
      expect(suffixes, contains('lib/main.dart'));
      expect(suffixes, contains('main.dart'));
      expect(suffixes, contains('pubspec.yaml'));
    });

    test('includes directory mention candidates', () {
      final suffixes = FilePathSyntax.buildSuffixSet(['lib/', 'lib/main.dart']);
      expect(suffixes, containsAll(['lib/', 'lib']));
      expect(suffixes, contains('lib/main.dart'));
    });
  });

  group('FilePathSyntax backtick detection', () {
    final knownFiles = [
      'lib/main.dart',
      'lib/models/messages.dart',
      'packages/bridge/src/index.ts',
      'pubspec.yaml',
      'package.json',
      'apps/mobile/lib/features/file_peek/file_path_syntax.dart',
    ];
    final suffixes = FilePathSyntax.buildSuffixSet(knownFiles);

    test('detects exact match', () {
      final paths = _detectFilePaths(
        'See `lib/main.dart` for details',
        suffixes,
      );
      expect(paths, ['lib/main.dart']);
    });

    test('detects suffix match (partial path)', () {
      final paths = _detectFilePaths('Check `messages.dart` file', suffixes);
      expect(paths, ['messages.dart']);
    });

    test('detects file without slash', () {
      final paths = _detectFilePaths(
        'Edit `pubspec.yaml` to add deps',
        suffixes,
      );
      expect(paths, ['pubspec.yaml']);
    });

    test('detects multiple files in one line', () {
      final paths = _detectFilePaths(
        'Modified `main.dart` and `package.json`',
        suffixes,
      );
      expect(paths, ['main.dart', 'package.json']);
    });

    test('preserves line number suffix', () {
      final paths = _detectFilePaths('Error at `main.dart:42`', suffixes);
      expect(paths, ['main.dart:42']);
    });

    test('preserves line:col suffix', () {
      final paths = _detectFilePaths('See `main.dart:42:10`', suffixes);
      expect(paths, ['main.dart:42:10']);
    });

    test('does not detect unknown files', () {
      final paths = _detectFilePaths('Run `npm install`', suffixes);
      expect(paths, isEmpty);
    });

    test('does not detect random backtick text', () {
      final paths = _detectFilePaths('Use `on/off` toggle', suffixes);
      expect(paths, isEmpty);
    });

    test('does not detect code snippets', () {
      final paths = _detectFilePaths('Run `dart analyze`', suffixes);
      expect(paths, isEmpty);
    });

    test('returns empty when knownPathSuffixes is empty', () {
      final paths = _detectFilePaths('See `main.dart`', const {});
      expect(paths, isEmpty);
    });

    test('detects explicit paths even when suffix set is empty', () {
      expect(
        _detectFilePaths(
          'Open `/etc/hosts`, `./local.txt`, `../parent.txt`, `C:\\work\\a.dart`, `src/`',
          const {},
        ),
        [
          '/etc/hosts',
          './local.txt',
          '../parent.txt',
          r'C:\work\a.dart',
          'src/',
        ],
      );
    });

    test('detects deep nested path by suffix', () {
      final paths = _detectFilePaths(
        'Updated `file_path_syntax.dart`',
        suffixes,
      );
      expect(paths, ['file_path_syntax.dart']);
    });

    test('backtick paths still detected with BareFilePathRule active', () {
      final paths = _detectAllFilePaths(
        'See `lib/main.dart` for details',
        suffixes,
      );
      expect(paths, ['lib/main.dart']);
    });

    test('preserves line number in display text', () {
      final doc = GfmMarkdownParser().parse('At `main.dart:42`');
      final paragraph = doc.blocks.single as ParagraphBlock;
      final codeNode = paragraph.inlines.whereType<InlineCodeInline>().single;
      expect(
        FilePathSyntax.isBacktickFilePath(codeNode.code, suffixes),
        isTrue,
      );
      expect(codeNode.code, 'main.dart:42');
    });

    test('does not classify backtick URLs or commands as file paths', () {
      final paths = _detectFilePaths(
        'Check `https://example.com/`, `http://localhost:3000/`, '
        '`ws://localhost:8765/`, `//example.com/docs`, '
        '`mailto:test@example.com`, `www.example.com/`, '
        '`github.com/org/repo/`, `localhost:3000/`, '
        '`curl https://example.com/`, `cd src/`',
        suffixes,
      );
      expect(paths, isEmpty);
    });

    test('keeps explicit paths with spaces tappable', () {
      final paths = _detectFilePaths(
        'Open `/Users/foo/My File.md` and `./my dir/file.txt`',
        const {},
      );
      expect(paths, ['/Users/foo/My File.md', './my dir/file.txt']);
    });
  });

  group('BareFilePathRule — real session messages', () {
    // Real file list from ccpocket project (subset)
    final knownFiles = [
      'docs/install/index.html',
      'README.ja.md',
      'apps/mobile/lib/features/claude_session/claude_session_screen.dart',
      'apps/mobile/lib/features/codex_session/codex_session_screen.dart',
      'apps/mobile/test/regressions/file_peek_file_list_refresh_test.dart',
      'lib/main.dart',
      'pubspec.yaml',
    ];
    final suffixes = FilePathSyntax.buildSuffixSet(knownFiles);

    test('detects bare file paths from actual Codex session', () {
      final paths = _detectAllFilePaths(
        'docs/install/index.html の軽改修',
        suffixes,
      );
      expect(paths, ['docs/install/index.html']);
    });

    test('detects bare file path in mid-sentence', () {
      final paths = _detectAllFilePaths('詳細は README.ja.md に集約', suffixes);
      expect(paths, ['README.ja.md']);
    });

    test('detects both backtick and bare paths in same message', () {
      final paths = _detectAllFilePaths(
        '`claude_session_screen.dart` と docs/install/index.html を修正',
        suffixes,
      );
      expect(paths, ['claude_session_screen.dart', 'docs/install/index.html']);
    });

    test('does not match version numbers', () {
      final paths = _detectAllFilePaths(
        'mise exec flutter@3.41.6 -- flutter test',
        suffixes,
      );
      expect(paths, isEmpty);
    });

    test('does not match bare text without file extension match', () {
      final paths = _detectAllFilePaths(
        'use_build_context_synchronously info が2件',
        suffixes,
      );
      expect(paths, isEmpty);
    });

    test('does not match when suffix set is empty', () {
      final paths = _detectAllFilePaths(
        'docs/install/index.html の軽改修',
        const {},
      );
      expect(paths, isEmpty);
    });

    test('detects test file path', () {
      final paths = _detectAllFilePaths(
        '回帰テストは追加済みです: file_peek_file_list_refresh_test.dart',
        suffixes,
      );
      expect(paths, ['file_peek_file_list_refresh_test.dart']);
    });

    test('fast pre-filter skips prose without dot or slash', () {
      final rule = BareFilePathRule(knownPathSuffixes: suffixes);
      expect(rule.mayMatch('plain prose without paths'), isFalse);
      expect(rule.mayMatch('check lib/main.dart'), isTrue);
      expect(
        const BareFilePathRule(knownPathSuffixes: {}).mayMatch('lib/main.dart'),
        isFalse,
      );
    });

    test('does not match file path fragments inside non-autolinked URLs', () {
      expect(
        _detectAllFilePaths(
          '（https://example.com/?file=README.ja.md）と'
          '参照:https://example.com/#docs/install/index.htmlと'
          '（www.example.com/?p=lib/main.dart）',
          suffixes,
        ),
        isEmpty,
      );
    });

    test('still matches bare file paths after colons or parentheses', () {
      expect(_detectAllFilePaths('参照:lib/main.dart (README.ja.md)', suffixes), [
        'lib/main.dart',
        'README.ja.md',
      ]);
    });
  });
}
