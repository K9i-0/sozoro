import 'package:ccpocket/features/chat_session/widgets/bottom_overlay_layout.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patrol_finders/patrol_finders.dart';

import 'helpers/chat_test_helpers.dart';

void main() {
  late MockBridgeService bridge;

  setUp(() {
    bridge = MockBridgeService();
  });

  tearDown(() {
    bridge.dispose();
  });

  const feedbackKey = ValueKey('plan_feedback_input');

  Finder overlayScrollable() => find.descendant(
    of: find.byType(BottomOverlayLayout),
    matching: find.byWidgetPredicate(
      (w) => w is SingleChildScrollView && w.reverse,
    ),
  );

  ScrollPosition overlayPosition(WidgetTester tester) => Scrollable.of(
    tester.element(
      find.descendant(
        of: overlayScrollable(),
        matching: find.byKey(feedbackKey),
      ),
    ),
  ).position;

  /// A plan approval too tall for the window, with selected feedback text.
  Future<TextEditingController> pumpFocusedFeedback(PatrolTester $) async {
    $.tester.view.physicalSize = const Size(900, 300);
    $.tester.view.devicePixelRatio = 1;
    addTearDown($.tester.view.reset);
    await setupPlanApproval($, bridge);

    await $.tester.tap(find.byKey(feedbackKey));
    await $.tester.enterText(find.byKey(feedbackKey), 'Add error handling');
    await pumpN($.tester);
    final controller = $.tester
        .widget<TextField>(find.byKey(feedbackKey))
        .controller!;
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    await pumpN($.tester);

    expect(overlayPosition($.tester).maxScrollExtent, greaterThan(0));
    expect(
      $.tester.widget<TextField>(find.byKey(feedbackKey)).focusNode?.hasFocus ??
          FocusManager.instance.primaryFocus?.context != null,
      isTrue,
    );
    return controller;
  }

  bool feedbackFocused(WidgetTester tester) => tester
      .state<EditableTextState>(
        find.descendant(
          of: find.byKey(feedbackKey),
          matching: find.byType(EditableText),
        ),
      )
      .widget
      .focusNode
      .hasFocus;

  group('approval overlay scrolling on desktop', () {
    patrolWidgetTest(
      'mouse wheel keeps the feedback field focused and its selection',
      ($) async {
        final controller = await pumpFocusedFeedback($);
        expect(feedbackFocused($.tester), isTrue);
        final before = overlayPosition($.tester).pixels;

        final pointer = TestPointer(1, PointerDeviceKind.mouse);
        final center = $.tester.getCenter(overlayScrollable());
        await $.tester.sendEventToBinding(pointer.hover(center));
        await $.tester.sendEventToBinding(pointer.scroll(const Offset(0, -60)));
        await pumpN($.tester);

        expect(overlayPosition($.tester).pixels, isNot(before));
        expect(feedbackFocused($.tester), isTrue);
        expect(
          controller.selection,
          const TextSelection(baseOffset: 0, extentOffset: 3),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    patrolWidgetTest('trackpad scroll keeps the feedback field focused', (
      $,
    ) async {
      await pumpFocusedFeedback($);
      final before = overlayPosition($.tester).pixels;

      final center = $.tester.getCenter(overlayScrollable());
      final gesture = await $.tester.createGesture(
        kind: PointerDeviceKind.trackpad,
      );
      await gesture.panZoomStart(center);
      await gesture.panZoomUpdate(center, pan: const Offset(0, 30));
      await gesture.panZoomUpdate(center, pan: const Offset(0, 80));
      await gesture.panZoomEnd();
      await pumpN($.tester);

      expect(overlayPosition($.tester).pixels, isNot(before));
      expect(feedbackFocused($.tester), isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  patrolWidgetTest(
    'dragging the approval overlay dismisses the keyboard on mobile',
    ($) async {
      await pumpFocusedFeedback($);
      expect(feedbackFocused($.tester), isTrue);

      await $.tester.drag(
        overlayScrollable(),
        const Offset(0, 80),
        warnIfMissed: false,
      );
      await pumpN($.tester);

      expect(feedbackFocused($.tester), isFalse);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
