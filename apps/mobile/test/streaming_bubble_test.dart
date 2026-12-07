import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/theme/app_spacing.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/theme/markdown_style.dart';
import 'package:ccpocket/widgets/bubbles/streaming_bubble.dart';
import 'package:ccpocket/widgets/bubbles/thinking_bubble.dart';
import 'package:ccpocket/widgets/shared_low_fps_clock.dart';
import 'package:ccpocket/widgets/markdown/ccpocket_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_kit/markdown_kit.dart';
// The block widget is not public API; this test checks that finished blocks
// keep their widget identity while the tail streams.
// ignore: implementation_imports
import 'package:markdown_kit/src/rendering/block_renderer.dart';

void main() {
  testWidgets('autolinks localhost URLs in streamed markdown', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const StreamingBubble(
          text: 'open http://localhost:3013/dashboard',
        ),
      ),
    );

    final markdown = tester.widget<MarkdownView>(find.byType(MarkdownView));
    expect(
      markdown.parserOptions.inlineRules
          .whereType<SingleLabelHostAutolinkRule>(),
      isNotEmpty,
    );
  });

  testWidgets('coalesces rapid markdown updates and renders the latest text', (
    tester,
  ) async {
    var beforeTextUpdateCalls = 0;

    Future<void> pumpBubble(String text) {
      return tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: StreamingBubble(
            text: text,
            onBeforeTextUpdate: () => beforeTextUpdateCalls++,
          ),
        ),
      );
    }

    await pumpBubble('first');
    final initialTheme = tester
        .widget<MarkdownView>(find.byType(MarkdownView))
        .theme;

    await pumpBubble('first second');
    var markdown = tester.widget<MarkdownView>(find.byType(MarkdownView));
    expect(markdown.data, 'first');
    expect(markdown.theme, initialTheme);

    await tester.pump(const Duration(milliseconds: 12));
    await pumpBubble('first second latest');
    markdown = tester.widget<MarkdownView>(find.byType(MarkdownView));
    expect(markdown.data, 'first');
    expect(beforeTextUpdateCalls, 0);

    await tester.pump(const Duration(milliseconds: 20));
    markdown = tester.widget<MarkdownView>(find.byType(MarkdownView));
    expect(markdown.data, 'first second latest');
    expect(beforeTextUpdateCalls, 1);
  });

  testWidgets(
    'throttles large streaming deltas within the coalescing window while rendering the first token immediately',
    (tester) async {
      final largeDelta = List.filled(200, 'x').join();

      Future<void> pumpBubble(String text) {
        return tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: StreamingBubble(text: text),
          ),
        );
      }

      // Empty -> first token flushes immediately without waiting for timer.
      await pumpBubble('');
      expect(find.byType(MarkdownView), findsNothing);
      await pumpBubble('first');
      expect(
        tester.widget<MarkdownView>(find.byType(MarkdownView)).data,
        'first',
      );

      // Large streaming delta does not bypass the 32ms coalescing window.
      await pumpBubble('first$largeDelta');
      expect(
        tester.widget<MarkdownView>(find.byType(MarkdownView)).data,
        'first',
      );

      await tester.pump(const Duration(milliseconds: 32));
      expect(
        tester.widget<MarkdownView>(find.byType(MarkdownView)).data,
        'first$largeDelta',
      );
    },
  );

  testWidgets(
    'isolates blinking cursor in its own RepaintBoundary without Opacity and stops while text is empty',
    (tester) async {
      // Empty text: cursor is not mounted and its AnimationController is not
      // ticking, so pumpAndSettle completes cleanly without timing out.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: StreamingBubble(text: '', thinking: ''),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('\u258D'), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Once text arrives, cursor starts ticking inside its own RepaintBoundary
      // without using an Opacity (saveLayer) widget. On Android it runs on the
      // shared low-FPS clock (no 90/120 Hz VSync ticker); elsewhere it uses a
      // VSync AnimationController.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: StreamingBubble(text: 'Hello streaming')),
        ),
      );
      if (useLowFpsStatusAnimations) {
        expect(SharedAnimationClock.instance.isRunning, isTrue);
        expect(tester.binding.hasScheduledFrame, isFalse);
      } else {
        expect(tester.binding.hasScheduledFrame, isTrue);
      }
      final cursorFinder = find.text('\u258D');
      expect(cursorFinder, findsOneWidget);
      expect(
        find.ancestor(of: cursorFinder, matching: find.byType(RepaintBoundary)),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: find.byType(StreamingBubble),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      // Direct RepaintBoundary isolates cursor without wrapping CcpocketMarkdown.
      final cursorBoundary = find
          .ancestor(of: cursorFinder, matching: find.byType(RepaintBoundary))
          .first;
      expect(
        find.descendant(
          of: cursorBoundary,
          matching: find.byType(CcpocketMarkdown),
        ),
        findsNothing,
      );

      // Clearing text back to empty stops the cursor ticker cleanly.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: StreamingBubble(text: '', thinking: ''),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(SharedAnimationClock.instance.isRunning, isFalse);
    },
  );

  testWidgets(
    'pools shared GfmMarkdownParser across CcpocketMarkdown widgets',
    (tester) async {
      resetSharedMarkdownParserCacheForTesting();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: Column(
              children: [
                CcpocketMarkdown(data: 'First message'),
                CcpocketMarkdown(data: 'Second message'),
              ],
            ),
          ),
        ),
      );

      final views = tester
          .widgetList<MarkdownView>(find.byType(MarkdownView))
          .toList();
      expect(views, hasLength(2));
      expect(views[0].parser, isNotNull);
      expect(identical(views[0].parser, views[1].parser), isTrue);
      expect(sharedMarkdownParserCountForTesting, 1);
    },
  );

  testWidgets(
    'caches MarkdownDocument and MarkdownBuilders in CcpocketSelectableCommandText across rebuilds',
    (tester) async {
      Future<void> pumpCommand(int tick) {
        return tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: Column(
                children: [
                  Text('tick $tick'),
                  const CcpocketSelectableCommandText(
                    commandName: '/plan',
                    args: 'optimize',
                    textColor: Colors.black,
                  ),
                ],
              ),
            ),
          ),
        );
      }

      await pumpCommand(0);
      final firstView = tester.widget<MarkdownView>(find.byType(MarkdownView));

      await pumpCommand(1);
      final secondView = tester.widget<MarkdownView>(find.byType(MarkdownView));

      expect(identical(firstView.document, secondView.document), isTrue);
      expect(identical(firstView.builders, secondView.builders), isTrue);
    },
  );

  test('prunes unmounted unselected documents on single-document selection controllers', () {
    final controller = MarkdownSelectionController(
      allowCrossDocumentSelection: false,
    );
    addTearDown(controller.dispose);

    for (var i = 0; i < 80; i++) {
      controller.putDocument(
        MarkdownDocumentRef(
          id: 'doc-$i',
          document: MarkdownDocument(
            source: 'msg $i',
            blocks: [
              ParagraphBlock(inlines: [TextInline('msg $i')]),
            ],
          ),
          order: i,
        ),
      );
    }
    // Active selection on the oldest document must survive pruning.
    controller.setSelection(
      const MarkdownSelection(
        base: MarkdownPosition(documentId: 'doc-0', blockIndex: 0, offset: 0),
        extent: MarkdownPosition(documentId: 'doc-0', blockIndex: 0, offset: 3),
      ),
    );
    expect(controller.documents, hasLength(80));

    pruneSelectionDocumentsForTesting(controller);
    // 32 retained unmounted docs + 1 selected doc = 33.
    expect(controller.documents.length, 33);
    expect(controller.documentForId('doc-0'), isNotNull);
    expect(controller.hasSelection, isTrue);
  });

  testWidgets('cancels a pending markdown update when disposed', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const StreamingBubble(text: 'first'),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const StreamingBubble(text: 'second'),
      ),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 32));

    expect(tester.takeException(), isNull);
  });

  group('block-level markdown reuse', () {
    // Reuse one ThemeData so pumps model a stable app tree.
    final theme = AppTheme.lightTheme;

    Future<void> pumpBubble(WidgetTester tester, String text) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: StreamingBubble(text: text)),
          ),
        ),
      );
      // Flush the coalescing timer.
      await tester.pump(const Duration(milliseconds: 40));
    }

    List<MarkdownBlockRenderer> blocks(WidgetTester tester) => tester
        .widgetList<MarkdownBlockRenderer>(find.byType(MarkdownBlockRenderer))
        .where((b) => b.baseOffsetInBlock == 0 && b.listDepth == 0)
        .toList();

    testWidgets('only rebuilds the growing trailing block', (tester) async {
      const prefix =
          '# Title\n\nFirst paragraph.\n\n- one\n\n- two\n\n'
          '```dart\nfinal a = 1;\n\nfinal b = 2;\n```\n\n';
      var text = '${prefix}Grow';
      await pumpBubble(tester, text);
      markdownPerformanceProbe.reset();

      var previous = blocks(tester);
      expect(previous, hasLength(5));

      const updates = 6;
      for (var i = 0; i < updates; i++) {
        text = '$text ing$i';
        await pumpBubble(tester, text);
        final current = blocks(tester);
        expect(current, hasLength(previous.length));
        for (var b = 0; b < current.length - 1; b++) {
          expect(
            identical(current[b], previous[b]),
            isTrue,
            reason: 'completed block $b must be reused on update $i',
          );
        }
        expect(identical(current.last, previous.last), isFalse);
        previous = current;
      }

      expect(markdownPerformanceProbe.streamingBlockBuilds, updates);
      expect(
        markdownPerformanceProbe.streamingBlockReuses,
        greaterThanOrEqualTo(updates * 4),
      );
    });

    testWidgets('spaces blocks with MarkdownThemeData blockSpacing', (
      tester,
    ) async {
      await pumpBubble(tester, 'one\n\ntwo\n\nthree');

      expect(find.byType(MarkdownBlockRenderer), findsNWidgets(3));
      final column = tester.widget<Column>(
        find
            .ancestor(
              of: find.byType(MarkdownBlockRenderer).first,
              matching: find.byType(Column),
            )
            .first,
      );
      expect(column.crossAxisAlignment, CrossAxisAlignment.start);
      expect(column.mainAxisSize, MainAxisSize.min);
      final mdTheme = tester
          .widget<MarkdownView>(find.byType(MarkdownView))
          .theme!;
      final spacers = column.children.whereType<SizedBox>().toList();
      expect(spacers, hasLength(2));
      for (final spacer in spacers) {
        expect(spacer.height, mdTheme.blockSpacing);
      }
    });

    testWidgets('rebuilds a block when an indented continuation arrives', (
      tester,
    ) async {
      await pumpBubble(tester, '- item\n\nnext');
      expect(find.text('next', findRichText: true), findsOneWidget);

      await pumpBubble(tester, '- item\n\n  continued');
      expect(find.text('continued', findRichText: true), findsOneWidget);
    });

    testWidgets('renders text with reference definitions cleanly', (
      tester,
    ) async {
      const text = 'See [docs][d].\n\nMore.\n\n[d]: https://example.com';
      await pumpBubble(tester, text);
      expect(
        find.textContaining('See docs.', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('More.', findRichText: true), findsOneWidget);
    });

    testWidgets('lays out identically to non-streaming CcpocketMarkdown', (
      tester,
    ) async {
      const text =
          '# Title\n\nSome **bold** and `code`.\n\n- one\n\n- two\n\n'
          '```dart\nfinal a = 1;\n\nfinal b = 2;\n```\n\n'
          '| h | v |\n|---|---|\n| 1 | 2 |\n\n> quote\n\n---\n\nDone.';
      await pumpBubble(tester, text);
      final streamingSize = tester.getSize(find.byType(CcpocketMarkdown));

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  vertical: AppSpacing.bubbleMarginV,
                  horizontal: AppSpacing.bubbleMarginH,
                ),
                child: CcpocketMarkdown(data: text),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.getSize(find.byType(CcpocketMarkdown)), streamingSize);
    });
  });

  group('streaming thinking display', () {
    testWidgets('renders ThinkingBubble with isStreaming while text is empty', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: StreamingBubble(
              text: '',
              thinking: 'Line 1\n\nLine 2\nLine 3\n\n',
            ),
          ),
        ),
      );

      final thinkingBubble = tester.widget<ThinkingBubble>(
        find.byType(ThinkingBubble),
      );
      expect(thinkingBubble.isStreaming, isTrue);
      expect(find.text('Thinking...'), findsOneWidget);
      expect(find.text('Line 2\nLine 3'), findsOneWidget);
      expect(find.byType(CcpocketMarkdown), findsNothing);
    });

    testWidgets(
      'stops ThinkingBubble streaming indicator once text starts arriving',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: const Scaffold(
              body: StreamingBubble(
                text: 'Answer starts here',
                thinking: 'Step 1\nStep 2\nStep 3',
              ),
            ),
          ),
        );

        final thinkingBubble = tester.widget<ThinkingBubble>(
          find.byType(ThinkingBubble),
        );
        expect(thinkingBubble.isStreaming, isFalse);
        expect(find.text('Thinking'), findsOneWidget);
        expect(find.byType(CcpocketMarkdown), findsOneWidget);
      },
    );

    test(
      'buildThinkingPreview shows tail 2 non-empty lines while streaming',
      () {
        const thinking = 'first line\n\nsecond line\n   \nthird line\n\n';
        expect(
          buildThinkingPreview(thinking, isStreaming: true),
          'second line\nthird line',
        );
        expect(
          buildThinkingPreview('a' * 100, isStreaming: false),
          '${'a' * 80}...',
        );
      },
    );
  });
}
