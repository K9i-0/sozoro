import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ccpocket/features/git/widgets/diff_image_viewer.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/utils/diff_parser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<Uint8List> _createPng({required int width, required int height}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = Colors.teal,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  picture.dispose();
  image.dispose();
  return byteData!.buffer.asUint8List();
}

Widget _wrap({
  required Widget child,
  required Size size,
  EdgeInsets padding = EdgeInsets.zero,
}) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    theme: AppTheme.darkTheme,
    home: MediaQuery(
      data: MediaQueryData(size: size, padding: padding),
      child: child,
    ),
  );
}

void main() {
  late Uint8List widePng;
  late Uint8List tallPng;

  setUpAll(() async {
    widePng = await _createPng(width: 160, height: 90);
    tallPng = await _createPng(width: 90, height: 160);
  });

  group('diffImageSideBySideUsesVerticalLayout', () {
    test('stacks wide and square images vertically in portrait viewports', () {
      const portraitViewport = 390 / 844;
      expect(
        diffImageSideBySideUsesVerticalLayout(
          viewportAspectRatio: portraitViewport,
          imageAspectRatio: 16 / 9,
        ),
        isTrue,
      );
      expect(
        diffImageSideBySideUsesVerticalLayout(
          viewportAspectRatio: portraitViewport,
          imageAspectRatio: 1.0,
        ),
        isTrue,
      );
    });

    test('keeps tall screenshots horizontal in portrait viewports', () {
      const portraitViewport = 390 / 844;
      expect(
        diffImageSideBySideUsesVerticalLayout(
          viewportAspectRatio: portraitViewport,
          imageAspectRatio: 9 / 16,
        ),
        isFalse,
      );
    });

    test('keeps standard images horizontal in landscape viewports', () {
      const landscapeViewport = 844 / 390;
      expect(
        diffImageSideBySideUsesVerticalLayout(
          viewportAspectRatio: landscapeViewport,
          imageAspectRatio: 16 / 9,
        ),
        isFalse,
      );
      expect(
        diffImageSideBySideUsesVerticalLayout(
          viewportAspectRatio: landscapeViewport,
          imageAspectRatio: 9 / 16,
        ),
        isFalse,
      );
    });

    test('falls back to horizontal when dimensions are unknown', () {
      expect(
        diffImageSideBySideUsesVerticalLayout(
          viewportAspectRatio: 0.5,
          imageAspectRatio: null,
        ),
        isFalse,
      );
    });
  });

  group('DiffImageViewer layout', () {
    const file = DiffFile(
      filePath: 'assets/screenshot.png',
      hunks: [],
      isBinary: true,
    );

    testWidgets(
      'stacks wide images vertically in portrait and places labels below AppBar',
      (tester) async {
        const size = Size(390, 844);
        const padding = EdgeInsets.only(top: 59, bottom: 34);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            size: size,
            padding: padding,
            child: DiffImageViewer(
              file: file,
              imageData: DiffImageData(
                oldBytes: widePng,
                newBytes: widePng,
                loaded: true,
                loadable: true,
              ),
            ),
          ),
        );
        await tester.pump();

        final layout = find.byKey(
          const ValueKey('diff_image_side_by_side_vertical'),
        );
        expect(layout, findsOneWidget);
        final viewport = tester.getRect(layout);
        expect(viewport.top, padding.top + kToolbarHeight);
        expect(viewport.left, padding.left);
        expect(viewport.right, size.width - padding.right);
        expect(
          viewport.bottom,
          tester
              .getRect(find.byKey(const ValueKey('diff_image_bottom_bar')))
              .top,
        );

        final beforeRect = tester.getRect(
          find.descendant(of: layout, matching: find.text('Before')),
        );
        final afterRect = tester.getRect(
          find.descendant(of: layout, matching: find.text('After')),
        );
        expect(
          beforeRect.top,
          greaterThanOrEqualTo(padding.top + kToolbarHeight),
        );
        expect(afterRect.top, greaterThan(beforeRect.bottom));
      },
    );

    testWidgets(
      'keeps tall 9:16 images side-by-side horizontally in portrait',
      (tester) async {
        const size = Size(390, 844);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            size: size,
            child: DiffImageViewer(
              file: file,
              imageData: DiffImageData(
                oldBytes: tallPng,
                newBytes: tallPng,
                loaded: true,
                loadable: true,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('diff_image_side_by_side_horizontal')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'keeps wide images horizontal in landscape and respects horizontal SafeArea',
      (tester) async {
        const size = Size(852, 393);
        const padding = EdgeInsets.only(left: 59, right: 59, bottom: 21);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            size: size,
            padding: padding,
            child: DiffImageViewer(
              file: file,
              imageData: DiffImageData(
                oldBytes: widePng,
                newBytes: widePng,
                loaded: true,
                loadable: true,
              ),
            ),
          ),
        );
        await tester.pump();

        final layout = find.byKey(
          const ValueKey('diff_image_side_by_side_horizontal'),
        );
        expect(layout, findsOneWidget);
        final viewport = tester.getRect(layout);
        expect(viewport.top, padding.top + kToolbarHeight);
        expect(viewport.left, padding.left);
        expect(viewport.right, size.width - padding.right);
        expect(
          viewport.bottom,
          tester
              .getRect(find.byKey(const ValueKey('diff_image_bottom_bar')))
              .top,
        );

        final beforeRect = tester.getRect(
          find.descendant(of: layout, matching: find.text('Before')),
        );
        expect(beforeRect.left, greaterThanOrEqualTo(padding.left));

        final segmentedRect = tester.getRect(
          find.byType(SegmentedButton<DiffCompareMode>),
        );
        expect(segmentedRect.left, greaterThanOrEqualTo(padding.left));
        expect(
          segmentedRect.right,
          lessThanOrEqualTo(size.width - padding.right),
        );
      },
    );

    testWidgets('stacks wide SVGs vertically in portrait via viewBox ratio', (
      tester,
    ) async {
      const size = Size(390, 844);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final wideSvg = Uint8List.fromList(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 900">'
          '<rect width="1600" height="900" fill="red"/></svg>',
        ),
      );

      await tester.pumpWidget(
        _wrap(
          size: size,
          child: DiffImageViewer(
            file: const DiffFile(
              filePath: 'assets/banner.svg',
              hunks: [],
              isBinary: true,
            ),
            imageData: DiffImageData(
              oldBytes: wideSvg,
              newBytes: wideSvg,
              isSvg: true,
              loaded: true,
              loadable: true,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('diff_image_side_by_side_vertical')),
        findsOneWidget,
      );
    });
  });
}
