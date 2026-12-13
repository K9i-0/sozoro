import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ccpocket/features/media_feedback/media_feedback_scope.dart';
import 'package:ccpocket/features/media_feedback/state/media_feedback_cubit.dart';
import 'package:ccpocket/features/media_feedback/state/media_feedback_state.dart';
import 'package:ccpocket/features/media_feedback/widgets/media_feedback_editor.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/widgets/bubbles/image_preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/pump_native_image.dart';

void main() {
  late Uint8List bytes;
  setUpAll(() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(390, 844);
    bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
    image.dispose();
    picture.dispose();
  });

  final appBar = find.byKey(const ValueKey('full_screen_image_app_bar'));
  final viewer = find.byKey(const ValueKey('full_screen_image_viewer'));
  final image = find.descendant(of: viewer, matching: find.byType(RawImage));

  Future<void> open(WidgetTester tester, {MediaFeedbackCubit? feedback}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    tester.view.viewPadding = tester.view.padding;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: FullScreenImageViewer(
          bytes: bytes,
          feedback: feedback == null
              ? null
              : MediaFeedbackBinding(feedback, 'chat'),
          feedbackMedia: const FeedbackMedia(key: 'shot', label: 'screen.png'),
        ),
      ),
    );
    await pumpNativeImageUntil(
      tester,
      () => tester.widget<RawImage>(image).image != null,
    );
  }

  testWidgets('can zoom, pan, restore controls and close a routed preview', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: Text('Chat')),
      ),
    );
    Navigator.of(tester.element(find.text('Chat'))).push(
      MaterialPageRoute<void>(
        builder: (_) => FullScreenImageViewer(bytes: bytes),
      ),
    );
    await tester.pumpAndSettle();
    await pumpNativeImageUntil(
      tester,
      () => tester.widget<RawImage>(image).image != null,
    );
    final transform = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;
    await tester.tap(viewer);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(viewer);
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
    final start = transform.value.getTranslation();
    await tester.drag(viewer, const Offset(64, 40));
    await tester.pumpAndSettle();
    expect(transform.value.getTranslation(), isNot(start));
    for (final visible in [false, true]) {
      await tester.tap(viewer);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(appBar, visible ? findsOneWidget : findsNothing);
      expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
    }
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Chat'), findsOneWidget);
  });

  testWidgets('tall screenshot stays clear of cutouts with or without bars', (
    tester,
  ) async {
    await open(tester);
    final top = tester.getRect(appBar).bottom;
    expect(top, 59 + kToolbarHeight);
    expect(tester.getRect(viewer), Rect.fromLTRB(0, top, 390, 810));
    expect(tester.getRect(image).top, top);
    expect(tester.getRect(image).bottom, 810);
    expect(tester.widget<RawImage>(image).fit, BoxFit.contain);

    await tester.tap(viewer);
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(appBar, findsNothing);
    expect(tester.getRect(viewer), const Rect.fromLTRB(0, 59, 390, 810));

    tester.view.physicalSize = const Size(844, 390);
    tester.view.padding = const FakeViewPadding(
      left: 59,
      right: 59,
      bottom: 21,
    );
    tester.view.viewPadding = tester.view.padding;
    await tester.pumpAndSettle();
    expect(tester.getRect(viewer), const Rect.fromLTRB(59, 0, 785, 369));
    await tester.tap(viewer);
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(
      tester.getRect(viewer),
      Rect.fromLTRB(59, tester.getRect(appBar).bottom, 785, 369),
    );
  });

  testWidgets(
    'image ends at instructions and keyboard inset is consumed once',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final cubit = MediaFeedbackCubit(await SharedPreferences.getInstance());
      addTearDown(cubit.close);
      await open(tester, feedback: cubit);
      final editor = find.byType(MediaFeedbackEditor);
      final field = find.byType(TextField);
      final done = find.byKey(const ValueKey('media_feedback_done_button'));
      expect(tester.getRect(image).top, tester.getRect(appBar).bottom);
      expect(tester.getRect(image).bottom, tester.getRect(editor).top);
      expect(tester.getRect(done).bottom, lessThanOrEqualTo(810));
      await tester.enterText(field, 'Review\nthe\nheader');
      tester.view.padding = const FakeViewPadding(top: 59);
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      expect(tester.getRect(editor).bottom, 524);
      expect(tester.getRect(viewer).bottom, tester.getRect(editor).top);
      expect(tester.getRect(done).bottom, lessThanOrEqualTo(524));
      tester.view.physicalSize = const Size(844, 390);
      tester.view.padding = const FakeViewPadding(left: 59, right: 59);
      tester.view.viewPadding = const FakeViewPadding(
        left: 59,
        right: 59,
        bottom: 21,
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 230);
      await tester.pumpAndSettle();
      expect(tester.getRect(field).left, greaterThanOrEqualTo(59));
      expect(tester.getRect(done).right, lessThanOrEqualTo(785));
      expect(tester.getRect(editor).bottom, 160);
      expect(tester.getRect(viewer).height, greaterThan(0));
      expect(tester.getRect(viewer).bottom, tester.getRect(editor).top);
      await tester.tap(done);
      await tester.pump();
      expect(cubit.items('chat').single.text, 'Review\nthe\nheader');
    },
  );
}
