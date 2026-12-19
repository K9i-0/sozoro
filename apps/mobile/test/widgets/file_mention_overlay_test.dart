import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/widgets/file_mention_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: const [Locale('en'), Locale('ja')],
      home: Scaffold(body: child),
    );
  }

  group('FileMentionOverlay', () {
    testWidgets('highlights matched characters in dirPath and fileName', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          FileMentionOverlay(
            filteredFiles: const ['characters/Sobaya.jpg'],
            matchIndices: const [
              [0, 11, 12, 13],
            ],
            onSelect: (_) {},
            onDismiss: () {},
          ),
        ),
      );

      final richTexts = tester.widgetList<Text>(find.byType(Text)).toList();
      final fileNameText = richTexts.firstWhere(
        (t) => t.textSpan?.toPlainText() == 'Sobaya.jpg',
      );
      final dirText = richTexts.firstWhere(
        (t) => t.textSpan?.toPlainText() == 'characters',
      );

      final fileSpans = (fileNameText.textSpan! as TextSpan).children!
          .whereType<TextSpan>()
          .toList();
      expect(
        fileSpans.any(
          (s) => s.text == 'Sob' && s.style?.fontWeight == FontWeight.w800,
        ),
        isTrue,
      );
      expect(
        fileSpans.any(
          (s) => s.text == 'aya.jpg' && s.style?.fontWeight == FontWeight.w500,
        ),
        isTrue,
      );

      final dirSpans = (dirText.textSpan! as TextSpan).children!
          .whereType<TextSpan>()
          .toList();
      expect(
        dirSpans.any(
          (s) => s.text == 'c' && s.style?.fontWeight == FontWeight.w700,
        ),
        isTrue,
      );
    });

    testWidgets('shows truncated footer only when isTruncated is true', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          FileMentionOverlay(
            filteredFiles: const ['lib/main.dart'],
            isTruncated: false,
            onSelect: (_) {},
            onDismiss: () {},
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('file_mention_truncated_footer')),
        findsNothing,
      );

      await tester.pumpWidget(
        wrap(
          FileMentionOverlay(
            filteredFiles: const ['lib/main.dart'],
            isTruncated: true,
            onSelect: (_) {},
            onDismiss: () {},
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('file_mention_truncated_footer')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Showing a partial file index. Open Explore to browse all files.',
        ),
        findsOneWidget,
      );
    });
  });
}
