import 'package:ccpocket/features/chat_session/widgets/floating_composer_layout.dart';
import 'package:ccpocket/services/floating_keyboard_service.dart';
import 'package:ccpocket/widgets/frosted_composer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _contentKey = ValueKey('content');
const _barsKey = ValueKey('bars');
const _composerKey = ValueKey('composer');
const _fieldKey = ValueKey('field');

/// 800x600 test surface.
const _viewSize = Size(800, 600);

KeyboardGuideFrame _floatingAt(double top) => KeyboardGuideFrame(
  rect: Rect.fromLTWH(200, top, 334, 200),
  viewSize: _viewSize,
);

void main() {
  group('floatingComposerTop', () {
    test('sits just above the keyboard', () {
      expect(
        floatingComposerTop(
          keyboardTop: 400,
          composerHeight: 100,
          availableHeight: 560,
        ),
        400 - floatingComposerKeyboardGap - 100,
      );
    });

    test('never goes above the top margin', () {
      expect(
        floatingComposerTop(
          keyboardTop: 50,
          composerHeight: 100,
          availableHeight: 560,
        ),
        floatingComposerTopMargin,
      );
    });

    test('drops to keep room for completion options', () {
      expect(
        floatingComposerTop(
          keyboardTop: 250,
          composerHeight: 100,
          availableHeight: 560,
          completionReserve: floatingComposerCompletionReserve,
        ),
        floatingComposerTopMargin + floatingComposerCompletionReserve,
      );
    });

    test('stays above the bottom bars', () {
      expect(
        floatingComposerTop(
          keyboardTop: 600,
          composerHeight: 100,
          availableHeight: 500,
        ),
        400,
      );
    });
  });

  group('KeyboardGuideFrame.isFloating', () {
    test('hidden keyboard (safe-area strip) is not floating', () {
      const frame = KeyboardGuideFrame(
        rect: Rect.fromLTWH(0, 580, 800, 20),
        viewSize: _viewSize,
      );
      expect(frame.isFloating, isFalse);
    });

    test('docked keyboard is not floating', () {
      const frame = KeyboardGuideFrame(
        rect: Rect.fromLTWH(0, 260, 800, 340),
        viewSize: _viewSize,
      );
      expect(frame.isFloating, isFalse);
    });

    test('floating keyboard away from the edges is floating', () {
      expect(_floatingAt(200).isFloating, isTrue);
    });
  });

  group('FloatingComposerLayout', () {
    late ValueNotifier<KeyboardGuideFrame?> keyboard;

    setUp(() => keyboard = ValueNotifier(null));
    tearDown(() => keyboard.dispose());

    Future<void> pumpLayout(
      WidgetTester tester, {
      bool withComposer = true,
      bool completionVisible = false,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FloatingComposerLayout(
              keyboardFrame: keyboard,
              content: const SizedBox.expand(key: _contentKey),
              bars: const SizedBox(key: _barsKey, height: 40),
              composer: withComposer
                  ? _Composer(completionVisible: completionVisible)
                  : null,
            ),
          ),
        ),
      );
    }

    Rect rectOf(WidgetTester tester, Key key) =>
        tester.getRect(find.byKey(key));

    testWidgets('docks bars and composer over full-height content', (
      tester,
    ) async {
      await pumpLayout(tester);
      await tester.pump();

      expect(rectOf(tester, _composerKey).bottom, 600);
      expect(rectOf(tester, _barsKey).bottom, rectOf(tester, _composerKey).top);
      // Content extends behind the frosted composer and is told how much of
      // it is covered.
      expect(rectOf(tester, _contentKey).bottom, 600);
      expect(
        FloatingComposerStatus.obscuredBottomOf(
          tester.element(find.byKey(_contentKey)),
        ),
        140,
      );
    });

    testWidgets('ignores a floating keyboard while the composer is not '
        'focused', (tester) async {
      await pumpLayout(tester);
      keyboard.value = _floatingAt(300);
      await tester.pump();

      expect(rectOf(tester, _composerKey).bottom, 600);
    });

    testWidgets('floats the composer above a floating keyboard and extends '
        'content behind it', (tester) async {
      await pumpLayout(tester);
      await tester.showKeyboard(find.byKey(_fieldKey));
      keyboard.value = _floatingAt(300);
      await tester.pump();
      await tester.pump();

      final composer = rectOf(tester, _composerKey);
      expect(composer.bottom, 300 - floatingComposerKeyboardGap);
      expect(rectOf(tester, _barsKey).bottom, 600);
      expect(rectOf(tester, _contentKey).bottom, 560);
      // The newest message can scroll up above the floating composer.
      expect(
        FloatingComposerStatus.obscuredBottomOf(
          tester.element(find.byKey(_contentKey)),
        ),
        560 - composer.top,
      );
      // Same full width as the docked composer.
      expect(composer.left, 0);
      expect(composer.width, _viewSize.width);

      // Follows the keyboard vertically.
      keyboard.value = _floatingAt(450);
      await tester.pump();
      expect(
        rectOf(tester, _composerKey).bottom,
        450 - floatingComposerKeyboardGap,
      );
      await tester.pump();
      expect(
        FloatingComposerStatus.obscuredBottomOf(
          tester.element(find.byKey(_contentKey)),
        ),
        560 - rectOf(tester, _composerKey).top,
      );

      // Back to the column when the keyboard docks.
      keyboard.value = null;
      await tester.pump();
      expect(rectOf(tester, _composerKey).bottom, 600);
    });

    testWidgets('keeps room for completion options above the composer', (
      tester,
    ) async {
      await pumpLayout(tester, completionVisible: true);
      await tester.showKeyboard(find.byKey(_fieldKey));
      keyboard.value = _floatingAt(150);
      await tester.pump();
      await tester.pump();

      expect(
        rectOf(tester, _composerKey).top,
        floatingComposerTopMargin + floatingComposerCompletionReserve,
      );
    });

    testWidgets('keeps composer state across keyboard modes', (tester) async {
      await pumpLayout(tester);
      await tester.showKeyboard(find.byKey(_fieldKey));
      await tester.enterText(find.byKey(_fieldKey), 'draft');
      final state = tester.state<_ComposerState>(find.byType(_Composer));

      keyboard.value = _floatingAt(300);
      await tester.pump();
      await tester.pump();
      expect(tester.state<_ComposerState>(find.byType(_Composer)), same(state));
      expect(find.text('draft'), findsOneWidget);

      keyboard.value = null;
      await tester.pump();
      expect(tester.state<_ComposerState>(find.byType(_Composer)), same(state));
      expect(find.text('draft'), findsOneWidget);
    });

    testWidgets('exposes the floating state to the chat content', (
      tester,
    ) async {
      await pumpLayout(tester);
      final contentContext = tester.element(find.byKey(_contentKey));
      expect(FloatingComposerStatus.isFloatingOf(contentContext), isFalse);

      await tester.showKeyboard(find.byKey(_fieldKey));
      keyboard.value = _floatingAt(300);
      await tester.pump();
      await tester.pump();
      expect(
        FloatingComposerStatus.isFloatingOf(
          tester.element(find.byKey(_contentKey)),
        ),
        isTrue,
      );
    });

    testWidgets('tapping the chat area closes a floating keyboard', (
      tester,
    ) async {
      await pumpLayout(tester);
      await tester.showKeyboard(find.byKey(_fieldKey));
      keyboard.value = _floatingAt(400);
      await tester.pump();
      await tester.pump();

      await tester.tapAt(const Offset(400, 100));
      await tester.pump();

      expect(
        FocusManager.instance.primaryFocus?.context?.widget,
        isNot(isA<EditableText>()),
      );
      expect(rectOf(tester, _composerKey).bottom, 600);
    });

    testWidgets('tapping the chat area keeps a docked keyboard', (
      tester,
    ) async {
      await pumpLayout(tester);
      await tester.showKeyboard(find.byKey(_fieldKey));

      await tester.tapAt(const Offset(400, 100));
      await tester.pump();

      expect(fieldFocused(tester), isTrue);
    });

    testWidgets('swiping the floating composer down closes the keyboard', (
      tester,
    ) async {
      await pumpLayout(tester);
      await tester.showKeyboard(find.byKey(_fieldKey));
      keyboard.value = _floatingAt(400);
      await tester.pump();
      await tester.pump();

      await tester.drag(find.byKey(_composerKey), const Offset(0, 80));
      await tester.pump();
      expect(fieldFocused(tester), isFalse);

      expect(rectOf(tester, _composerKey).bottom, 600);
    });

    testWidgets(
      'frosts the composer in both modes with a clipped blur on iOS',
      (tester) async {
        bool frosted() => tester
            .element(find.byKey(_fieldKey))
            .getInheritedWidgetOfExactType<FrostedComposer>()!
            .enabled;
        void expectClippedBlur() {
          expect(
            tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
            isTrue,
          );
          // An unclipped BackdropFilter would blur the whole screen.
          final clip = tester.widget<ClipRRect>(
            find.ancestor(
              of: find.byType(BackdropFilter),
              matching: find.byType(ClipRRect),
            ),
          );
          expect(clip.clipBehavior, isNot(Clip.none));
        }

        await pumpLayout(tester);
        await tester.showKeyboard(find.byKey(_fieldKey));
        expect(frosted(), isTrue);
        expectClippedBlur();

        keyboard.value = _floatingAt(300);
        await tester.pump();
        await tester.pump();
        expect(frosted(), isTrue);
        expectClippedBlur();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'bypasses BackdropFilter on Android with opaque elevated surface chrome',
      (tester) async {
        FrostedComposer frostedScope() => tester
            .element(find.byKey(_fieldKey))
            .getInheritedWidgetOfExactType<FrostedComposer>()!;
        void expectOpaqueAndroidSurface() {
          final surfaceBox = tester.widget<DecoratedBox>(
            find
                .ancestor(
                  of: find.byType(FrostedComposer),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          final decoration = surfaceBox.decoration as BoxDecoration;
          expect(decoration.gradient, isNull);
          expect(decoration.color, isNotNull);
          expect(decoration.color!.a, 1.0);
        }

        await pumpLayout(tester);
        await tester.showKeyboard(find.byKey(_fieldKey));
        expect(frostedScope().enabled, isTrue);
        expect(frostedScope().fillOpacity, 1.0);
        expect(find.byType(BackdropFilter), findsNothing);
        expectOpaqueAndroidSurface();

        keyboard.value = _floatingAt(300);
        await tester.pump();
        await tester.pump();
        expect(frostedScope().enabled, isTrue);
        expect(frostedScope().fillOpacity, 1.0);
        expect(find.byType(BackdropFilter), findsNothing);
        expectOpaqueAndroidSurface();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('scrolls a composer taller than the room above the keyboard', (
      tester,
    ) async {
      // A folded phone in landscape with the keyboard up: 994.5 x 443.1dp,
      // 260.9 for the keyboard, and the app bar above leave about 52dp.
      await tester.binding.setSurfaceSize(const Size(994.5, 52.1));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpLayout(tester);
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Focusing the field keeps it and the keyboard: nothing is rebuilt.
      await tester.tap(find.byKey(_fieldKey), warnIfMissed: false);
      await tester.pump();
      final field = tester.state(find.byKey(_fieldKey));
      await tester.binding.setSurfaceSize(_viewSize);
      await tester.pump();
      expect(tester.state(find.byKey(_fieldKey)), same(field));
      expect(rectOf(tester, _composerKey).bottom, 600);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lays out without a composer', (tester) async {
      await pumpLayout(tester, withComposer: false);
      keyboard.value = _floatingAt(300);
      await tester.pump();

      expect(rectOf(tester, _barsKey).bottom, 600);
      expect(rectOf(tester, _contentKey).bottom, 560);
      expect(
        FloatingComposerStatus.obscuredBottomOf(
          tester.element(find.byKey(_contentKey)),
        ),
        0,
      );
    });

    testWidgets(
      'slides bars and composer offscreen while keeping obscuredBottom stable',
      (tester) async {
        final chromeHidden = ValueNotifier<bool>(false);
        addTearDown(chromeHidden.dispose);
        final focusEvents = <bool>[];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FloatingComposerLayout(
                keyboardFrame: keyboard,
                chromeHiddenListenable: chromeHidden,
                onComposerFocusChanged: focusEvents.add,
                content: const SizedBox.expand(key: _contentKey),
                bars: const SizedBox(key: _barsKey, height: 40),
                composer: const _Composer(completionVisible: false),
              ),
            ),
          ),
        );
        await tester.pump();

        final contentElement = tester.element(find.byKey(_contentKey));
        final visibleBottom =
            FloatingComposerStatus.visibleObscuredBottomListenableOf(
              contentElement,
            );
        expect(FloatingComposerStatus.obscuredBottomOf(contentElement), 140);
        expect(visibleBottom.value, 140);
        expect(rectOf(tester, _composerKey).bottom, 600);

        // Hide chrome: composer & bars slide offscreen, visibleBottom drops to 0,
        // while obscuredBottom stays 140 so lists do not jump.
        chromeHidden.value = true;
        await tester.pumpAndSettle();

        expect(FloatingComposerStatus.obscuredBottomOf(contentElement), 140);
        expect(visibleBottom.value, 0);
        expect(rectOf(tester, _composerKey).top, greaterThanOrEqualTo(600));
        expect(rectOf(tester, _barsKey).top, greaterThanOrEqualTo(600));

        // Restore chrome.
        chromeHidden.value = false;
        await tester.pumpAndSettle();

        expect(visibleBottom.value, 140);
        expect(rectOf(tester, _composerKey).bottom, 600);

        // Focus callback fires when the composer receives focus.
        await tester.tap(find.byKey(_fieldKey));
        await tester.pump();
        expect(focusEvents, [true]);
      },
    );
  });

  group('FloatingKeyboardService', () {
    const channel = EventChannel('test/floating_keyboard');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(channel, null);
    });

    test('publishes only floating frames', () async {
      late MockStreamHandlerEventSink sink;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            channel,
            MockStreamHandler.inline(onListen: (_, events) => sink = events),
          );
      final service = FloatingKeyboardService(channel: channel, enabled: true)
        ..start();
      addTearDown(service.dispose);
      await Future<void>.delayed(Duration.zero);

      Map<String, double> event(double y, double w, double h) => {
        'x': 0,
        'y': y,
        'w': w,
        'h': h,
        'viewW': 800,
        'viewH': 600,
      };

      sink.success(event(200, 334, 300));
      await Future<void>.delayed(Duration.zero);
      expect(service.floatingFrame.value?.rect.top, 200);

      sink.success(event(260, 800, 340));
      await Future<void>.delayed(Duration.zero);
      expect(service.floatingFrame.value, isNull);
    });

    test('stays null when disabled', () {
      final service = FloatingKeyboardService(channel: channel, enabled: false)
        ..start();
      addTearDown(service.dispose);
      expect(service.floatingFrame.value, isNull);
    });
  });
}

class _Composer extends StatefulWidget {
  const _Composer({required this.completionVisible});

  final bool completionVisible;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    FloatingComposerScope.maybeOf(context)
        ?.onCompletionVisibilityChanged(widget.completionVisible);
    // A Column, as the session screens pass: it overflows instead of
    // shrinking when the layout is shorter than its children.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          key: _composerKey,
          height: 100,
          child: TextField(key: _fieldKey, controller: _controller),
        ),
      ],
    );
  }
}

bool fieldFocused(WidgetTester tester) =>
    tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus;
