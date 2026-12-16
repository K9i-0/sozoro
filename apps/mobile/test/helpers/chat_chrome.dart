import 'package:ccpocket/widgets/chat_chrome_visibility.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void _expectHeader(WidgetTester tester, {required bool hidden}) {
  final header = find.byKey(const ValueKey('collapsible_chat_appbar_slide'));
  expect(
    tester.widget<AnimatedSlide>(header).offset,
    hidden ? const Offset(0, -1) : Offset.zero,
  );
}

/// A draft survives temporary removal of the composer without pinning the header.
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
  _expectHeader(tester, hidden: true);
  expect(input.hitTestable(), findsOneWidget);

  // Tapping a visible composer can resume the draft at this scroll position.
  await tester.tap(input);
  await tester.pump();
  expect(field.focusNode!.hasPrimaryFocus, isTrue);
  expect(field.controller!.text, 'Saved draft');
  await tester.drag(timeline, const Offset(0, -130));
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  _expectHeader(tester, hidden: false);
  expect(field.focusNode!.hasFocus, isFalse);
  expect(field.controller!.text, 'Saved draft');
}

/// Exercises the same transcript gestures on Bot and session screens.
Future<void> checkScrollingWhileComposing(
  WidgetTester tester, {
  required Finder input,
  required Finder timeline,
  required bool reverse,
  required Future<void> Function() receiveMessage,
  Finder? pinnedAction,
}) async {
  final composer = find.byKey(const ValueKey('floating_composer_frame'));
  final scrollable = find
      .descendant(of: timeline, matching: find.byType(Scrollable))
      .first;
  ScrollPosition position() =>
      tester.state<ScrollableState>(scrollable).position;

  // Start composing from history, including a centered Bot timeline.
  final reading = reverse ? 120.0 : -120.0;
  position().jumpTo(reading);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  expect(position().pixels, closeTo(reading, 0.5));
  final dockedBottom = tester.getBottomLeft(composer).dy;
  await tester.tap(input);
  await tester.pump();
  expect(position().pixels, closeTo(reading, 0.5));
  const draft = TextEditingValue(
    text: 'Work in progress',
    selection: TextSelection.collapsed(offset: 7),
    composing: TextRange(start: 5, end: 7),
  );
  tester.testTextInput.updateEditingValue(draft);
  tester.view.viewInsets = const FakeViewPadding(bottom: 212);
  addTearDown(tester.view.resetViewInsets);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  final field = tester.widget<TextField>(input);
  final transcript = position();

  void expectEditing() {
    _expectHeader(tester, hidden: false);
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(field.controller!.value, draft);
  }

  // Neither a jump nor an animated scroll to newer messages should commit
  // the IME composition or dismiss the keyboard.
  expectEditing();
  transcript.jumpTo(reading * 2);
  await tester.pump();
  expectEditing();
  final animation = transcript.animateTo(
    reverse ? 0 : transcript.maxScrollExtent,
    duration: const Duration(milliseconds: 100),
    curve: Curves.linear,
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await animation;
  expectEditing();
  await receiveMessage();
  await tester.pump();
  expectEditing();
  transcript.jumpTo(reading);
  await tester.pump();

  // The keyboard closes at the start of the drag, before the threshold for
  // hiding the header. Continue the same gesture as the keyboard disappears.
  final gesture = await tester.startGesture(tester.getCenter(timeline));
  await gesture.moveBy(const Offset(0, 36));
  await tester.pump();
  await tester.pump();
  expect(field.focusNode!.hasFocus, isFalse);
  expect(tester.testTextInput.isVisible, isFalse);
  expect(field.controller!.text, draft.text);
  _expectHeader(tester, hidden: false);
  tester.view.resetViewInsets();
  await tester.pump();
  await gesture.moveBy(const Offset(0, 190));
  await gesture.up();
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  await tester.pump();

  void expectReading({required bool hidden}) {
    _expectHeader(tester, hidden: hidden);
    expect(position(), same(transcript));
    expect(tester.getBottomLeft(composer).dy, closeTo(dockedBottom, 0.5));
    expect(input.hitTestable(), findsOneWidget);
    if (pinnedAction != null) {
      expect(pinnedAction.hitTestable(), findsOneWidget);
    }
    expect(field.focusNode!.hasFocus, isFalse);
    expect(field.controller!.text, draft.text);
  }

  expectReading(hidden: true);
  await tester.drag(timeline, const Offset(0, -32));
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  expectReading(hidden: true);
  await tester.drag(timeline, const Offset(0, -100));
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  expectReading(hidden: false);

  // A wheel scroll on a phone or tablet has no drag details, but is still
  // manual. It should also dismiss the keyboard after resuming the draft.
  await tester.tap(input);
  await tester.pump();
  expect(field.focusNode!.hasPrimaryFocus, isTrue);
  expect(tester.testTextInput.isVisible, isTrue);
  transcript.pointerScroll(reverse ? 160 : -160);
  await tester.pump();
  await tester.pump(kChatChromeAnimationDuration);
  expect(tester.testTextInput.isVisible, isFalse);
  expectReading(hidden: true);
}
