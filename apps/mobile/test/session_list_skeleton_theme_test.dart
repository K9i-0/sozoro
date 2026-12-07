import 'package:ccpocket/features/session_list/widgets/session_list_loading_view.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/session_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrap(ThemeData theme, {Widget? child, bool disableAnimations = false}) {
  return MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      theme: theme,
      home: Scaffold(
        body:
            child ?? const SingleChildScrollView(child: SessionListSkeleton()),
      ),
    ),
  );
}

BoxDecoration _firstBoneDecoration(WidgetTester tester) {
  final firstCard = find
      .descendant(
        of: find.byType(SessionListSkeleton),
        matching: find.byType(Card),
      )
      .first;
  final bone = tester
      .widgetList<DecoratedBox>(
        find.descendant(of: firstCard, matching: find.byType(DecoratedBox)),
      )
      .first;
  return bone.decoration as BoxDecoration;
}

void main() {
  group('SessionListSkeleton theme and shimmer', () {
    // The skeleton must follow the app theme instead of platform brightness
    // so a manual light/dark choice is respected.
    testWidgets(
      'uses the dark shimmer for a dark app theme on a light platform',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        await tester.pumpWidget(_wrap(AppTheme.darkTheme));
        await tester.pump(const Duration(milliseconds: 350));

        final expected = SessionListSkeleton.shimmerColorsFor(
          AppTheme.darkTheme,
        );
        final gradient =
            _firstBoneDecoration(tester).gradient! as LinearGradient;
        expect(gradient.colors, [
          expected.base,
          expected.highlight,
          expected.base,
        ]);
        expect(expected.base.computeLuminance(), lessThan(0.15));
        expect(expected.highlight.computeLuminance(), lessThan(0.25));
        expect(find.byType(ShaderMask), findsNothing);
        expect(
          find.descendant(
            of: find.byType(SessionListSkeleton),
            matching: find.byType(RepaintBoundary),
          ),
          findsAtLeastNWidgets(1),
        );
      },
    );

    testWidgets(
      'uses the light shimmer for a light app theme on a dark platform',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        await tester.pumpWidget(_wrap(AppTheme.lightTheme));
        await tester.pump(const Duration(milliseconds: 350));

        final expected = SessionListSkeleton.shimmerColorsFor(
          AppTheme.lightTheme,
        );
        final gradient =
            _firstBoneDecoration(tester).gradient! as LinearGradient;
        expect(gradient.colors, [
          expected.base,
          expected.highlight,
          expected.base,
        ]);
        expect(expected.base.computeLuminance(), greaterThan(0.6));
        expect(expected.highlight.computeLuminance(), greaterThan(0.8));
        expect(find.byType(ShaderMask), findsNothing);
      },
    );

    testWidgets('respects reduced motion and disposes cleanly', (tester) async {
      await tester.pumpWidget(
        _wrap(AppTheme.darkTheme, disableAnimations: true),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(SessionListSkeleton), findsOneWidget);
      expect(find.byType(Card), findsNWidgets(5));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('matches compact RecentSessionCard geometry and 3-row layout', (
      tester,
    ) async {
      final sampleSession = RecentSession(
        sessionId: 'sample-1',
        name: 'Review skeleton layout',
        firstPrompt: 'Check compact card alignment and height',
        created: '2026-12-06T09:00:00Z',
        modified: '2026-12-06T09:30:00Z',
        gitBranch: 'main',
        projectPath: '/workspace/sozoro',
        isSidechain: false,
      );

      await tester.pumpWidget(
        _wrap(
          AppTheme.darkTheme,
          disableAnimations: true,
          child: SingleChildScrollView(
            child: Column(
              children: [
                RecentSessionCard(
                  session: sampleSession,
                  onTap: () {},
                  onTogglePinned: () {},
                ),
                const SessionListSkeleton(itemCount: 1),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final realCardFinder = find.descendant(
        of: find.byType(RecentSessionCard),
        matching: find.byType(Card),
      );
      final skeletonCardFinder = find.descendant(
        of: find.byType(SessionListSkeleton),
        matching: find.byType(Card),
      );
      final realCard = tester.widget<Card>(realCardFinder);
      final skeletonCard = tester.widget<Card>(skeletonCardFinder);

      expect(skeletonCard.margin, realCard.margin);
      expect(
        (skeletonCard.shape! as RoundedRectangleBorder).borderRadius,
        (realCard.shape! as RoundedRectangleBorder).borderRadius,
      );

      final realHeight = tester.getSize(realCardFinder).height;
      final skeletonHeight = tester.getSize(skeletonCardFinder).height;
      expect((skeletonHeight - realHeight).abs(), lessThanOrEqualTo(6));

      // 5 bones per card: title + pin slot, 1-line body, project badge + date.
      final bones = find.descendant(
        of: skeletonCardFinder,
        matching: find.byType(DecoratedBox),
      );
      expect(bones, findsNWidgets(5));
      final firstTop = tester.getTopLeft(bones.at(0)).dy;
      final pinTop = tester.getTopLeft(bones.at(1)).dy;
      final bodyTop = tester.getTopLeft(bones.at(2)).dy;
      final badgeTop = tester.getTopLeft(bones.at(3)).dy;
      final dateTop = tester.getTopLeft(bones.at(4)).dy;
      // Title and pin share the top row, body is in the middle, badge + date
      // sit on the bottom row.
      expect((firstTop - pinTop).abs(), lessThanOrEqualTo(3));
      expect(bodyTop, greaterThan(firstTop));
      expect(badgeTop, greaterThan(bodyTop));
      expect((badgeTop - dateTop).abs(), lessThanOrEqualTo(5));
    });
  });

  group('SessionListLoadingView', () {
    testWidgets('preserves keys and exposes live-region loading semantics', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrap(AppTheme.darkTheme, child: const SessionListLoadingView()),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('session_list_loading')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('session_list_loading_status')),
          findsOneWidget,
        );
        expect(find.byType(SessionListSkeleton), findsOneWidget);
        expect(find.bySemanticsLabel('Loading sessions...'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    });
  });
}
