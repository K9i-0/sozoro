import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/markdown/ccpocket_markdown.dart';
import 'package:ccpocket/widgets/markdown/markdown_mermaid.dart';
import 'package:ccpocket/widgets/markdown/mermaid_renderer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _flowchart = 'flowchart LR\n  A[開始] --> B{判定}\n  B -->|はい| C[完了]';

String _fence(String code) => '```mermaid\n$code\n```';

final _diagram = find.byKey(const ValueKey('mermaid_diagram'));
final _toggle = find.byKey(const ValueKey('mermaid_toggle_button'));

Widget _wrap(Widget child, {ThemeData? theme}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  theme: theme ?? AppTheme.darkTheme,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

MermaidStyle _style({double maxWidth = 2000}) => (
  dark: false,
  background: const Color(0xFFF4F4F5),
  foreground: const Color(0xFF111111),
  fontFamily: 'Roboto',
  monoFontFamily: 'Menlo',
  maxWidth: maxWidth,
);

void main() {
  setUp(resetMermaidForTesting);

  group('renderMermaid', () {
    test('draws with the given colors and no external references', () {
      final drawing = renderMermaid(_flowchart, _style())!;
      expect(drawing.svg, contains('開始'));
      expect(drawing.svg.toLowerCase(), contains('#111111'));
      expect(drawing.size.width, greaterThan(drawing.size.height));
    });

    test('turns a horizontal flowchart vertical when it does not fit', () {
      final wide = renderMermaid(_flowchart, _style())!.size;
      final narrow = renderMermaid(_flowchart, _style(maxWidth: 200))!.size;
      expect(narrow.width, lessThan(wide.width));
      expect(narrow.height, greaterThan(narrow.width));
    });

    test('never emits remote images', () {
      final drawing = renderMermaid(
        'flowchart TB\n  A@{ img: "https://example.com/a.png", label: "x" }\n'
        '  A --> B',
        _style(),
      );
      expect(drawing?.svg ?? '', isNot(contains('example.com')));
    });

    for (final (name, source) in [
      ('unknown type', 'notadiagram\n  A --> B'),
      ('syntax error', 'flowchart LR\n  A[開始 --> B{'),
      ('header only', 'flowchart TB'),
      ('oversized source', 'flowchart TB\n${'  A --> B\n' * 3000}'),
      (
        'too many edges',
        'flowchart TB\n${[for (var i = 0; i < 600; i++) 'n$i-->n${i + 1}'].join('\n')}',
      ),
    ]) {
      test('returns null for $name', () {
        expect(renderMermaid(source, _style()), isNull);
      });
    }
  });

  group('Mermaid code block', () {
    testWidgets('draws a closed block and toggles to its source', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(CcpocketMarkdown(data: _fence(_flowchart))),
      );
      await tester.pumpAndSettle();
      expect(_diagram, findsOneWidget);
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(
        find.textContaining('flowchart LR', findRichText: true),
        findsNothing,
      );

      await tester.tap(_toggle);
      await tester.pumpAndSettle();
      expect(_diagram, findsNothing);
      expect(
        find.textContaining('flowchart LR', findRichText: true),
        findsOneWidget,
      );

      // The choice survives the block being disposed by a scrolling list.
      await tester.pumpWidget(_wrap(const SizedBox()));
      await tester.pumpWidget(
        _wrap(CcpocketMarkdown(data: _fence(_flowchart))),
      );
      await tester.pumpAndSettle();
      expect(_diagram, findsNothing);

      await tester.tap(_toggle);
      await tester.pumpAndSettle();
      expect(_diagram, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps an unclosed block as code', (tester) async {
      await tester.pumpWidget(
        _wrap(const CcpocketMarkdown(data: '```mermaid\n$_flowchart')),
      );
      await tester.pumpAndSettle();
      expect(_diagram, findsNothing);
      expect(mermaidRenderCountForTesting, 0);
      expect(
        find.textContaining('flowchart LR', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('falls back to plain code without a toggle', (tester) async {
      await tester.pumpWidget(
        _wrap(CcpocketMarkdown(data: _fence('flowchart LR\n  A[x --> B{'))),
      );
      await tester.pumpAndSettle();
      expect(_diagram, findsNothing);
      expect(_toggle, findsNothing);
      expect(
        find.textContaining('flowchart LR', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('leaves other languages alone', (tester) async {
      await tester.pumpWidget(
        _wrap(const CcpocketMarkdown(data: '```dart\nfinal a = 1;\n```')),
      );
      await tester.pumpAndSettle();
      expect(_toggle, findsNothing);
      expect(mermaidRenderCountForTesting, 0);
    });

    testWidgets('lays a diagram out once per theme and width', (tester) async {
      Widget build(String tail, ThemeData theme) => _wrap(
        CcpocketMarkdown(data: '${_fence(_flowchart)}\n\n$tail'),
        theme: theme,
      );
      await tester.pumpWidget(build('a', AppTheme.darkTheme));
      await tester.pumpWidget(build('a b', AppTheme.darkTheme));
      await tester.pumpAndSettle();
      expect(mermaidRenderCountForTesting, 1);
      await tester.pumpWidget(build('a b', AppTheme.lightTheme));
      await tester.pumpAndSettle();
      expect(mermaidRenderCountForTesting, greaterThan(1));
    });

    testWidgets('copies the source from the diagram', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        _wrap(CcpocketMarkdown(data: _fence(_flowchart))),
      );
      await tester.tap(
        find.byKey(const ValueKey('code_block_copy_button_mermaid')),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(copied, _flowchart);
    });

    testWidgets('opens full screen on tap and fits a phone', (tester) async {
      tester.view
        ..physicalSize = const Size(390, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _wrap(CcpocketMarkdown(data: _fence(_flowchart))),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(_diagram).width, lessThanOrEqualTo(390));

      await tester.tap(_diagram);
      await tester.pumpAndSettle();
      expect(find.byType(MermaidFullscreenPage), findsOneWidget);
      expect(find.byKey(const ValueKey('mermaid_copy_button')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
