import 'dart:async' show unawaited;

import 'package:ccpocket/features/chat_session/widgets/status_line.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/chat_chrome_visibility.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('ChatChromeVisibilityController', () {
    Widget buildScrollable({
      required ChatChromeVisibilityController controller,
      required ScrollController scrollController,
      bool reverse = true,
      int itemCount = 40,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: NotificationListener<ScrollNotification>(
            onNotification: (n) =>
                controller.handleScrollNotification(n, reverse: reverse),
            child: ListView.builder(
              controller: scrollController,
              reverse: reverse,
              itemCount: itemCount,
              itemBuilder: (_, i) =>
                  SizedBox(height: 60, child: Text('Message $i')),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'hides on drag toward past and restores on drag toward latest',
      (tester) async {
        final chrome = ChatChromeVisibilityController();
        final scroll = ScrollController();
        addTearDown(() {
          chrome.dispose();
          scroll.dispose();
        });

        await tester.pumpWidget(
          buildScrollable(controller: chrome, scrollController: scroll),
        );
        expect(chrome.isHidden, isFalse);

        // Drag downward on a reverse list -> scrolls toward older messages.
        await tester.drag(find.byType(ListView), const Offset(0, 220));
        await tester.pumpAndSettle();
        expect(scroll.offset, greaterThan(100));
        expect(chrome.isHidden, isTrue);

        // Small upward drag below showScrollThreshold stays hidden.
        await tester.drag(find.byType(ListView), const Offset(0, -30));
        await tester.pumpAndSettle();
        expect(chrome.isHidden, isTrue);

        // Larger upward drag restores chrome.
        await tester.drag(find.byType(ListView), const Offset(0, -100));
        await tester.pumpAndSettle();
        expect(chrome.isHidden, isFalse);
      },
    );

    testWidgets('restores when reaching near the latest edge', (tester) async {
      final chrome = ChatChromeVisibilityController();
      final scroll = ScrollController();
      addTearDown(() {
        chrome.dispose();
        scroll.dispose();
      });

      await tester.pumpWidget(
        buildScrollable(controller: chrome, scrollController: scroll),
      );

      await tester.drag(find.byType(ListView), const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isTrue);

      // Drag all the way back to offset 0.
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(scroll.offset, lessThanOrEqualTo(32));
      expect(chrome.isHidden, isFalse);
    });

    testWidgets('ignores programmatic scrolls', (tester) async {
      final chrome = ChatChromeVisibilityController();
      final scroll = ScrollController();
      addTearDown(() {
        chrome.dispose();
        scroll.dispose();
      });

      await tester.pumpWidget(
        buildScrollable(controller: chrome, scrollController: scroll),
      );

      scroll.jumpTo(300);
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isFalse);

      unawaited(
        scroll.animateTo(
          600,
          duration: const Duration(milliseconds: 100),
          curve: Curves.linear,
        ),
      );
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isFalse);
    });

    testWidgets('does not hide when disabled or forceVisible', (tester) async {
      final chrome = ChatChromeVisibilityController();
      final scroll = ScrollController();
      addTearDown(() {
        chrome.dispose();
        scroll.dispose();
      });

      await tester.pumpWidget(
        buildScrollable(controller: chrome, scrollController: scroll),
      );

      chrome.setComposerFocused(true);
      chrome.setConstraints(enabled: false, forceVisible: false);
      expect(chrome.keepComposerFocus, isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, 220));
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isFalse);

      // Re-enable and hide.
      chrome.setConstraints(enabled: true, forceVisible: false);
      await tester.drag(find.byType(ListView), const Offset(0, 220));
      await tester.pumpAndSettle();
      expect(chrome.keepComposerFocus, isTrue);
      expect(chrome.headerHidden.value, isTrue);
      expect(chrome.composerHidden.value, isFalse);

      // Setting forceVisible immediately restores chrome.
      chrome.setConstraints(enabled: true, forceVisible: true);
      expect(chrome.headerHidden.value, isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, 220));
      await tester.pumpAndSettle();
      expect(chrome.headerHidden.value, isFalse);
      expect(chrome.composerHidden.value, isFalse);
    });

    testWidgets(
      'keeps both bars visible for unfocused drafts and other keyboards',
      (tester) async {
        final chrome = ChatChromeVisibilityController();
        final scroll = ScrollController();
        addTearDown(chrome.dispose);
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          buildScrollable(controller: chrome, scrollController: scroll),
        );

        Future<void> readHistory({
          required bool headerHidden,
          required bool composerHidden,
        }) async {
          await tester.drag(find.byType(ListView), const Offset(0, 180));
          await tester.pumpAndSettle();
          expect(chrome.headerHidden.value, headerHidden);
          expect(chrome.composerHidden.value, composerHidden);
        }

        chrome.setHasDraft(true);
        await readHistory(headerHidden: false, composerHidden: false);
        chrome.setHasDraft(false);
        chrome.setConstraints(
          enabled: true,
          forceVisible: false,
          keyboardVisible: true,
        );
        await readHistory(headerHidden: false, composerHidden: false);
        chrome.setComposerFocused(true);
        await readHistory(headerHidden: true, composerHidden: false);
        chrome.setHasDraft(true);
        expect(chrome.headerHidden.value, isTrue);
        chrome.setComposerFocused(false);
        expect(chrome.headerHidden.value, isFalse);
        chrome.setConstraints(enabled: true, forceVisible: false);
        chrome.setHasDraft(false);
        await readHistory(headerHidden: true, composerHidden: true);
        chrome.setComposerFocused(true);
        expect(chrome.headerHidden.value, isTrue);
        expect(chrome.composerHidden.value, isFalse);
        chrome.reset();
        expect(chrome.headerHidden.value, isFalse);
        expect(chrome.composerHidden.value, isFalse);
      },
    );

    testWidgets('does not hide when scrollable extent is too short', (
      tester,
    ) async {
      final chrome = ChatChromeVisibilityController();
      final scroll = ScrollController();
      addTearDown(() {
        chrome.dispose();
        scroll.dispose();
      });

      await tester.pumpWidget(
        buildScrollable(
          controller: chrome,
          scrollController: scroll,
          itemCount: 3,
        ),
      );

      await tester.drag(find.byType(ListView), const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isFalse);
    });

    testWidgets('handles non-reverse lists (focused bot timeline)', (
      tester,
    ) async {
      final chrome = ChatChromeVisibilityController();
      final scroll = ScrollController();
      addTearDown(() {
        chrome.dispose();
        scroll.dispose();
      });

      await tester.pumpWidget(
        buildScrollable(
          controller: chrome,
          scrollController: scroll,
          reverse: false,
        ),
      );

      // Start away from both edges.
      scroll.jumpTo(500);
      await tester.pumpAndSettle();

      // Drag downward -> scrolling toward past (lower offset in top-down list).
      await tester.drag(find.byType(ListView), const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isTrue);

      // Drag upward -> scrolling toward newer messages restores chrome.
      await tester.drag(find.byType(ListView), const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(chrome.isHidden, isFalse);
    });
  });

  group('CollapsibleChatAppBar', () {
    testWidgets(
      'slides AppBar away while keeping StatusLine visible and letting taps pass through',
      (tester) async {
        final hidden = ValueNotifier<bool>(false);
        addTearDown(hidden.dispose);
        var bodyTapped = false;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              extendBodyBehindAppBar: true,
              appBar: CollapsibleChatAppBar(
                hiddenListenable: hidden,
                persistentTopOverlay: const StatusLine(
                  status: ProcessStatus.running,
                ),
                child: AppBar(title: const Text('Session Title')),
              ),
              body: Align(
                alignment: Alignment.topCenter,
                child: GestureDetector(
                  key: const ValueKey('top_body_target'),
                  onTap: () => bodyTapped = true,
                  child: const SizedBox(
                    width: double.infinity,
                    height: 80,
                    child: ColoredBox(color: Colors.transparent),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(find.byType(StatusLine), findsOneWidget);
        expect(
          tester
              .widget<AnimatedSlide>(
                find.byKey(const ValueKey('collapsible_chat_appbar_slide')),
              )
              .offset,
          Offset.zero,
        );

        hidden.value = true;
        await tester.pumpAndSettle();

        expect(find.byType(StatusLine), findsOneWidget);
        expect(
          tester
              .widget<AnimatedSlide>(
                find.byKey(const ValueKey('collapsible_chat_appbar_slide')),
              )
              .offset,
          const Offset(0, -1),
        );

        // Taps in the former AppBar area reach the underlying body.
        await tester.tapAt(const Offset(200, 28));
        await tester.pump();
        expect(bodyTapped, isTrue);
      },
    );
  });
}
