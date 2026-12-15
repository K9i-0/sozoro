import 'package:ccpocket/widgets/chat_chrome_visibility.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A draft survives temporary removal of the composer, but its focus does not.
Future<void> checkUnfocusedDraft(
  WidgetTester tester, {
  required Finder input,
  required Finder timeline,
}) async {
  final field = tester.widget<TextField>(input);
  expect(field.focusNode!.hasFocus, isFalse);
  expect(field.controller!.text, 'Saved draft');
  final timelineController = tester.widget<ListView>(timeline).controller!;
  timelineController.jumpTo(0);
  await tester.pump();
  await tester.drag(timeline, const Offset(0, 230));
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  expect(timelineController.offset, greaterThan(100));
  final header = find.byKey(const ValueKey('collapsible_chat_appbar_slide'));
  expect(tester.widget<AnimatedSlide>(header).offset, Offset.zero);
  expect(input.hitTestable(), findsOneWidget);

  // The replacement composer can acquire focus again.
  await tester.tap(input);
  await tester.pump();
  await tester.drag(timeline, const Offset(0, 180));
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  expect(tester.widget<AnimatedSlide>(header).offset, const Offset(0, -1));
  expect(field.focusNode!.hasPrimaryFocus, isTrue);
  expect(field.controller!.text, 'Saved draft');
}

/// Exercises the same transcript gestures on Bot and session screens.
Future<void> checkScrollingWhileComposing(
  WidgetTester tester, {
  required Finder input,
  required Finder timeline,
  required bool reverse,
  Finder? pinnedAction,
  bool showKeyboardInset = true,
}) async {
  final header = find.byKey(const ValueKey('collapsible_chat_appbar_slide'));
  final composer = find.byKey(const ValueKey('floating_composer_frame'));
  final scrollable = find
      .descendant(of: timeline, matching: find.byType(Scrollable))
      .first;
  ScrollPosition position() =>
      tester.state<ScrollableState>(scrollable).position;

  // Start composing from history. Switching keyboard gestures must not
  // recreate the scrollable at its initial offset.
  // The session may have a saved offset from an earlier visit.
  final reading = reverse ? 120.0 : -120.0;
  position().jumpTo(reading);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  expect(position().pixels, closeTo(reading, 0.5));
  await tester.tap(input);
  await tester.pump();
  expect(position().pixels, closeTo(reading, 0.5));
  var draft = const TextEditingValue(
    text: 'Work in progress',
    selection: TextSelection.collapsed(offset: 7),
    composing: TextRange(start: 5, end: 7),
  );
  tester.testTextInput.updateEditingValue(draft);
  if (showKeyboardInset) {
    tester.view.viewInsets = const FakeViewPadding(bottom: 212);
    addTearDown(tester.view.resetViewInsets);
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  final field = tester.widget<TextField>(input);
  final frame = tester.getRect(composer);
  final transcript = position();

  void checkState({required bool hidden}) {
    expect(
      tester.widget<AnimatedSlide>(header).offset,
      hidden ? const Offset(0, -1) : Offset.zero,
    );
    expect(tester.getRect(composer), frame);
    expect(input.hitTestable(), findsOneWidget);
    if (pinnedAction != null) {
      expect(pinnedAction.hitTestable(), findsOneWidget);
    }
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(field.controller!.value, draft);
  }

  Future<void> drag(double dy) async {
    final before = transcript.pixels;
    await tester.drag(timeline, Offset(0, dy));
    final after = transcript.pixels;
    final delta = reverse ? after - before : before - after;
    expect(delta, dy > 0 ? greaterThan(0) : lessThan(0));
    await tester.pump();
    await tester.pump(kChatChromeAnimationDuration);
    await tester.pump();
    expect(position(), same(transcript));
    expect(transcript.pixels, closeTo(after, 0.5));
  }

  checkState(hidden: false);
  await drag(220);
  checkState(hidden: true);
  final whileHidden = transcript.pixels;
  draft = draft.copyWith(text: 'Work in progress!');
  tester.testTextInput.updateEditingValue(draft);
  await tester.pump();
  expect(transcript.pixels, closeTo(whileHidden, 0.5));
  checkState(hidden: true);
  await drag(-32);
  checkState(hidden: true);
  await drag(-100);
  checkState(hidden: false);
  final offset = transcript.pixels;
  field.focusNode!.unfocus();
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  expect(position().pixels, closeTo(offset, 0.5));
}
