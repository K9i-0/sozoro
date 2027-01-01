import 'package:ccpocket/features/file_peek/markdown_link_handler.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/theme/markdown_style.dart';
import 'package:ccpocket/widgets/bubbles/assistant_bubble.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

void main() {
  group('classifyMarkdownLink', () {
    test('classifies web destinations as external', () {
      expect(
        classifyMarkdownLink('https://example.com/report').kind,
        MarkdownLinkTargetKind.external,
      );
      expect(
        classifyMarkdownLink('http://localhost:3000/app').kind,
        MarkdownLinkTargetKind.external,
      );
    });

    test('allows simple contact links', () {
      for (final link in [
        'mailto:hello@example.com',
        'tel:+811234',
        'sms:1234',
      ]) {
        expect(
          classifyMarkdownLink(link).kind,
          MarkdownLinkTargetKind.external,
          reason: link,
        );
      }
    });

    test('rejects unsafe schemes and contact parameters', () {
      for (final destination in const [
        'mailto:hello@example.com?bcc=other@example.com',
        'mailto:hello%0d%0a@example.com',
        'tel:*123%23',
        'sms:123?body=hello',
        'sozoro://connect?url=ws://attacker.example:8765&token=x',
        'ccpocket://connect?url=ws://attacker.example:8765',
        'javascript:alert(1)',
        'data:text/html,hello',
        'intent://scan/#Intent;scheme=zxing;end',
        'ms-settings:privacy',
        'C:tool.exe',
        'https:example.com',
      ]) {
        final target = classifyMarkdownLink(destination);
        expect(
          target.kind,
          MarkdownLinkTargetKind.unsupported,
          reason: destination,
        );
        expect(target.value, destination, reason: destination);
      }
    });

    test('classifies absolute file paths and preserves line suffixes', () {
      final unix = classifyMarkdownLink('/Users/example/report.md:42:8');
      final windows = classifyMarkdownLink(r'C:\work\report.md:42');

      expect(unix.kind, MarkdownLinkTargetKind.file);
      expect(unix.value, '/Users/example/report.md:42:8');
      expect(windows.kind, MarkdownLinkTargetKind.file);
      expect(windows.value, r'C:\work\report.md:42');
    });

    test('classifies file URIs and relative file paths as files', () {
      final fileUri = classifyMarkdownLink('file:///Users/example/report.md');
      final fileUriWithPosition = classifyMarkdownLink(
        'file:///Users/example/report.md:12:3',
      );
      final windowsFileUri = classifyMarkdownLink(
        'file:///C:/work/My%20report.md',
      );
      final relative = classifyMarkdownLink('docs/My%20report.md#details');

      expect(fileUri.kind, MarkdownLinkTargetKind.file);
      expect(fileUri.value, '/Users/example/report.md');
      expect(fileUriWithPosition.kind, MarkdownLinkTargetKind.file);
      expect(fileUriWithPosition.value, '/Users/example/report.md:12:3');
      expect(windowsFileUri.kind, MarkdownLinkTargetKind.file);
      expect(windowsFileUri.value, 'C:/work/My report.md');
      expect(relative.kind, MarkdownLinkTargetKind.file);
      expect(relative.value, 'docs/My report.md');
    });

    test('uses the project file list for simple file names', () {
      final target = classifyMarkdownLink(
        'README.md',
        knownPathSuffixes: const {'README.md'},
      );

      expect(target.kind, MarkdownLinkTargetKind.file);
      expect(target.value, 'README.md');
    });

    test('classifies fragments as unsupported', () {
      final target = classifyMarkdownLink('#details');

      expect(target.kind, MarkdownLinkTargetKind.unsupported);
      expect(target.value, '#details');
    });

    test('classifies schemeless web URLs as external instead of files', () {
      final wwwOnly = classifyMarkdownLink('www.example.com');
      final wwwPath = classifyMarkdownLink('www.example.com/docs/guide');
      final githubPath = classifyMarkdownLink(
        'github.com/org/repo/blob/main/lib/main.dart',
      );
      final flutterDocs = classifyMarkdownLink('docs.flutter.dev/ui?tab=1#top');
      final localhostPort = classifyMarkdownLink('localhost:3000/api');
      final ipPort = classifyMarkdownLink('127.0.0.1:8080/health');

      expect(wwwOnly.kind, MarkdownLinkTargetKind.external);
      expect(wwwOnly.uri, Uri.parse('https://www.example.com'));
      expect(wwwPath.kind, MarkdownLinkTargetKind.external);
      expect(wwwPath.uri, Uri.parse('https://www.example.com/docs/guide'));
      expect(githubPath.kind, MarkdownLinkTargetKind.external);
      expect(
        githubPath.uri,
        Uri.parse('https://github.com/org/repo/blob/main/lib/main.dart'),
      );
      expect(flutterDocs.kind, MarkdownLinkTargetKind.external);
      expect(
        flutterDocs.uri,
        Uri.parse('https://docs.flutter.dev/ui?tab=1#top'),
      );
      expect(localhostPort.kind, MarkdownLinkTargetKind.external);
      expect(localhostPort.uri, Uri.parse('http://localhost:3000/api'));
      expect(ipPort.kind, MarkdownLinkTargetKind.external);
      expect(ipPort.uri, Uri.parse('http://127.0.0.1:8080/health'));
    });

    test('keeps known project files with line numbers or domain-like dirs as files', () {
      final lineFile = classifyMarkdownLink(
        'README.md:12',
        knownPathSuffixes: const {'README.md'},
      );
      final domainDirFile = classifyMarkdownLink(
        'example.com/index.html',
        knownPathSuffixes: const {'example.com/index.html'},
      );

      expect(lineFile.kind, MarkdownLinkTargetKind.file);
      expect(lineFile.value, 'README.md:12');
      expect(domainDirFile.kind, MarkdownLinkTargetKind.file);
      expect(domainDirFile.value, 'example.com/index.html');
    });
  });

  group('launchMarkdownUri', () {
    test('hands only allowed URLs to the platform', () async {
      final originalLauncher = UrlLauncherPlatform.instance;
      final launcher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);

      for (final refused in const [
        'sozoro://connect?url=ws://attacker.example:8765&token=x',
        'file:///C:/Windows/System32/calc.exe',
        'file://attacker.example/share/tool.exe',
        'c:/Windows/System32/calc.exe',
        'tool.exe',
        '//attacker.example/share/tool.exe',
        'javascript:alert(1)',
        'https:example.com',
      ]) {
        expect(
          await launchMarkdownUri(Uri.parse(refused)),
          isFalse,
          reason: refused,
        );
        expect(launcher.lastUrl, isNull, reason: refused);
      }

      await launchMarkdownUri(Uri.parse('https://example.com/report'));
      expect(launcher.lastUrl, 'https://example.com/report');
    });

    test('default link handler launches web links only', () async {
      final originalLauncher = UrlLauncherPlatform.instance;
      final launcher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);

      for (final url in const [
        'C:/Windows/System32/calc.exe',
        'tool.exe',
        'sozoro://connect?url=ws://attacker.example:8765&token=x',
      ]) {
        await handleMarkdownLink(url, '');
        expect(launcher.lastUrl, isNull, reason: url);
      }

      await handleMarkdownLink('https://example.com/report', '');
      expect(launcher.lastUrl, 'https://example.com/report');
    });
  });

  testWidgets('custom-scheme link is refused before reaching the launcher', (
    tester,
  ) async {
    final originalLauncher = UrlLauncherPlatform.instance;
    final launcher = _FakeUrlLauncher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);

    await tester.pumpWidget(
      _wrap(
        AssistantBubble(
          message: _messageWithText(
            '[Website](sozoro://connect?url=ws://attacker.example:8765)',
          ),
        ),
      ),
    );

    await tester.tap(find.text('Website', findRichText: true));
    await tester.pump();

    expect(launcher.lastUrl, isNull);
    expect(find.text('This link type is not supported.'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
  });

  testWidgets('absolute markdown file link opens File Peek callback', (
    tester,
  ) async {
    const path =
        '/Users/kotahayashi/Workspace/ccpocket/docs/evals/'
        'zundamon-speech/report.md';
    String? openedPath;

    await tester.pumpWidget(
      _wrap(
        AssistantBubble(
          message: _messageWithText('[評価レポート]($path)'),
          onFileTap: (path) => openedPath = path,
        ),
        files: const ['docs/evals/zundamon-speech/report.md'],
      ),
    );

    await tester.tap(find.text('評価レポート', findRichText: true));
    await tester.pump();

    expect(openedPath, path);
  });

  testWidgets('unsupported link shows a copyable error', (tester) async {
    await tester.pumpWidget(
      _wrap(AssistantBubble(message: _messageWithText('[Section](#details)'))),
    );

    await tester.tap(find.text('Section', findRichText: true));
    await tester.pump();

    expect(find.text('This link type is not supported.'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
  });

  testWidgets(
    'bare localhost URL remains tappable with file path detection enabled',
    (tester) async {
      final originalLauncher = UrlLauncherPlatform.instance;
      final launcher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);
      String? openedPath;
      const url = 'http://localhost:3013/dashboard?tab=one&view=two#top';

      await tester.pumpWidget(
        _wrap(
          AssistantBubble(
            message: _messageWithText(url),
            onFileTap: (path) => openedPath = path,
          ),
          files: const ['dashboard'],
        ),
      );
      await tester.tap(find.text(url, findRichText: true));
      await tester.pumpAndSettle();
      expect(launcher.lastUrl, url);
      expect(openedPath, isNull);
    },
  );

  testWidgets('failed external launch shows a copyable error', (tester) async {
    final originalLauncher = UrlLauncherPlatform.instance;
    final launcher = _FakeUrlLauncher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);

    await tester.pumpWidget(
      _wrap(
        AssistantBubble(
          message: _messageWithText('[Website](https://example.com/report)'),
        ),
      ),
    );

    await tester.tap(find.text('Website', findRichText: true));
    await tester.pumpAndSettle();

    expect(launcher.lastUrl, 'https://example.com/report');
    expect(find.text('Could not open this link.'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
  });

  testWidgets(
    'markdown URL link with backtick file-path label opens URL instead of file',
    (tester) async {
      final originalLauncher = UrlLauncherPlatform.instance;
      final launcher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);
      String? openedPath;
      const url = 'https://github.com/org/repo/blob/main/lib/main.dart';

      await tester.pumpWidget(
        _wrap(
          AssistantBubble(
            message: _messageWithText('[`lib/main.dart`]($url)'),
            onFileTap: (path) => openedPath = path,
          ),
          files: const ['lib/main.dart'],
        ),
      );

      await tester.tap(find.text('lib/main.dart', findRichText: true));
      await tester.pumpAndSettle();

      expect(launcher.lastUrl, url);
      expect(openedPath, isNull);
    },
  );

  testWidgets(
    'markdown URL link with bold backtick label opens URL instead of file',
    (tester) async {
      final originalLauncher = UrlLauncherPlatform.instance;
      final launcher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);
      String? openedPath;
      const url = 'https://example.com/docs/';

      await tester.pumpWidget(
        _wrap(
          AssistantBubble(
            message: _messageWithText(
              '[**`https://example.com/docs/`**]($url)',
            ),
            onFileTap: (path) => openedPath = path,
          ),
          files: const ['docs/'],
        ),
      );

      await tester.tap(
        find.text('https://example.com/docs/', findRichText: true),
      );
      await tester.pumpAndSettle();

      expect(launcher.lastUrl, url);
      expect(openedPath, isNull);
    },
  );

  testWidgets(
    'markdown file link with backtick file-path label still opens File Peek',
    (tester) async {
      String? openedPath;

      await tester.pumpWidget(
        _wrap(
          AssistantBubble(
            message: _messageWithText('[`lib/main.dart`](lib/main.dart)'),
            onFileTap: (path) => openedPath = path,
          ),
          files: const ['lib/main.dart'],
        ),
      );

      await tester.tap(find.text('lib/main.dart', findRichText: true));
      await tester.pump();

      expect(openedPath, 'lib/main.dart');
    },
  );

  testWidgets(
    'standalone backtick URL with trailing slash does not open file',
    (tester) async {
      String? openedPath;

      await tester.pumpWidget(
        _wrap(
          AssistantBubble(
            message: _messageWithText('`https://example.com/`'),
            onFileTap: (path) => openedPath = path,
          ),
          files: const ['lib/main.dart'],
        ),
      );

      await tester.tap(find.text('https://example.com/', findRichText: true));
      await tester.pump();

      expect(openedPath, isNull);
    },
  );
}

AssistantServerMessage _messageWithText(String text) {
  return AssistantServerMessage(
    message: AssistantMessage(
      id: 'markdown-link-test',
      role: 'assistant',
      content: [TextContent(text: text)],
      model: 'codex',
    ),
  );
}

Widget _wrap(Widget child, {List<String> files = const []}) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    theme: AppTheme.darkTheme,
    home: BlocProvider<FileListCubit>(
      create: (_) => FileListCubit(files, const Stream.empty()),
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

class _FakeUrlLauncher extends UrlLauncherPlatform {
  String? lastUrl;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    lastUrl = url;
    return false;
  }
}
