import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/floating_composer_layout.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/frosted_composer.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/chat_chrome.dart';

class _TestBotCubit extends BotCubit {
  _TestBotCubit(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  void show(BotThread thread) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canCall: false,
        canWatch: false,
        display: BotDisplay.stories,
        bots: [thread.bot],
        threads: {thread.bot.id: thread},
        projects: [
          BotProject({
            'id': 'project',
            'name': 'App',
            'roots': ['/root/app'],
          }),
        ],
      ),
    );
  }

  void disconnect() => emit(state.copyWith(supported: false));

  @override
  Future<void> load(String id) async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<BotJson> send(
    String op, {
    String? id,
    BotJson args = const {},
  }) async => {};
}

BotThread _buildThread({int postCount = 24}) {
  return BotThread({
    'bot': {
      'id': 'bot-1',
      'version': 1,
      'name': 'Mugi',
      'provider': 'codex',
      'projectIds': ['project'],
    },
    'messages': [
      for (var i = 0; i < postCount; i++)
        {
          'id': 'post-$i',
          'role': i.isEven ? 'user' : 'reply',
          'text': 'Message #$i\nLine 2 of message $i\nLine 3 of message $i',
          'at': 1700000000000 + i * 1000,
        },
    ],
  });
}

void main() {
  group('BotChatScreen frosted composer & scroll chrome', () {
    late BridgeService bridge;
    late SharedPreferences prefs;
    late SettingsCubit settings;
    late _TestBotCubit cubit;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      bridge = BridgeService();
      settings = SettingsCubit(prefs);
      cubit = _TestBotCubit(bridge, prefs);
      cubit.show(_buildThread());
    });

    tearDown(() async {
      await cubit.close();
      await settings.close();
      bridge.dispose();
    });

    Widget buildScreen({String? focusOperation}) {
      return MultiRepositoryProvider(
        providers: [RepositoryProvider<BridgeService>.value(value: bridge)],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SettingsCubit>.value(value: settings),
            BlocProvider<BotCubit>.value(value: cubit),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BotChatScreen(
              id: 'bot-1',
              focusOperation: focusOperation,
              onBack: () {},
            ),
          ),
        ),
      );
    }

    for (final focusedPost in [null, 'post-12']) {
      testWidgets(
        'only manual history scrolling dismisses the keyboard (post: $focusedPost)',
        (tester) async {
          tester.view.physicalSize = const Size(430, 880);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(buildScreen(focusOperation: focusedPost));
          await tester.pump();
          await checkScrollingWhileComposing(
            tester,
            input: find.byKey(const ValueKey('bot_chat_input')),
            pinnedAction: find.byKey(const ValueKey('bot_delegate')),
            timeline: focusedPost == null
                ? find.byType(ListView)
                : find.byType(CustomScrollView),
            reverse: focusedPost == null,
            receiveMessage: () async {
              cubit.show(_buildThread(postCount: 25));
              await tester.pump();
            },
          );
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: const TargetPlatformVariant({
          TargetPlatform.iOS,
          TargetPlatform.android,
        }),
      );
    }

    testWidgets(
      'reconnecting leaves the restored draft unfocused',
      (tester) async {
        await tester.pumpWidget(buildScreen());
        await tester.pump();
        final input = find.byKey(const ValueKey('bot_chat_input'));
        await tester.enterText(input, 'Saved draft');
        await tester.pump();
        cubit.disconnect();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(input, findsNothing);
        cubit.show(_buildThread());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await checkUnfocusedDraft(
          tester,
          input: input,
          timeline: find.byType(ListView),
        );
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets('uses live frosted BackdropFilter on iOS by default', (
      tester,
    ) async {
      await tester.pumpWidget(buildScreen());
      await tester.pump();

      expect(find.byType(FloatingComposerLayout), findsOneWidget);
      final frame = find.byKey(const ValueKey('floating_composer_frame'));
      expect(frame, findsOneWidget);
      expect(
        find.descendant(of: frame, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      final frosted = tester.widget<FrostedComposer>(
        find.descendant(of: frame, matching: find.byType(FrostedComposer)),
      );
      expect(frosted.enabled, isTrue);
      expect(frosted.fillOpacity, lessThan(1.0));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets(
      'uses opaque non-blurred composer on Android by default and honors settings toggle',
      (tester) async {
        await tester.pumpWidget(buildScreen());
        await tester.pump();

        final frame = find.byKey(const ValueKey('floating_composer_frame'));
        expect(frame, findsOneWidget);
        expect(
          find.descendant(of: frame, matching: find.byType(BackdropFilter)),
          findsNothing,
        );
        var frosted = tester.widget<FrostedComposer>(
          find.descendant(of: frame, matching: find.byType(FrostedComposer)),
        );
        expect(frosted.enabled, isTrue);
        expect(frosted.fillOpacity, 1.0);

        // Enabling frosted glass in Settings activates the live blur.
        settings.setFrostedGlassEnabled(true);
        await tester.pump();
        expect(
          find.descendant(of: frame, matching: find.byType(BackdropFilter)),
          findsOneWidget,
        );
        frosted = tester.widget<FrostedComposer>(
          find.descendant(of: frame, matching: find.byType(FrostedComposer)),
        );
        expect(frosted.fillOpacity, lessThan(1.0));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'keeps empty composer and actions above the bottom edge when the header hides',
      (tester) async {
        await tester.pumpWidget(buildScreen());
        await tester.pump();

        final appBarSlide = find.byKey(
          const ValueKey('collapsible_chat_appbar_slide'),
        );
        expect(appBarSlide, findsOneWidget);
        expect(tester.widget<AnimatedSlide>(appBarSlide).offset, Offset.zero);

        final composerFrame = find.byKey(
          const ValueKey('floating_composer_frame'),
        );
        final initialComposerTop = tester.getTopLeft(composerFrame).dy;

        // Scroll toward older posts (drag downward in reverse list).
        await tester.drag(find.byType(ListView), const Offset(0, 320));
        await tester.pumpAndSettle();

        expect(
          tester.widget<AnimatedSlide>(appBarSlide).offset,
          const Offset(0, -1),
        );
        expect(
          tester.getTopLeft(composerFrame).dy,
          closeTo(initialComposerTop, 1),
        );
        expect(
          find.byKey(const ValueKey('bot_delegate')).hitTestable(),
          findsOneWidget,
        );

        expect(
          find.byKey(const ValueKey('bot_chat_input')).hitTestable(),
          findsOneWidget,
        );

        // Scroll-to-bottom stays clear of the composer and restores the header.
        final latestButton = find.byKey(const ValueKey('bot_latest'));
        expect(latestButton.hitTestable(), findsOneWidget);
        expect(
          tester.getBottomLeft(latestButton).dy,
          lessThanOrEqualTo(initialComposerTop),
        );
        await tester.tap(latestButton);
        await tester.pumpAndSettle();

        expect(tester.widget<AnimatedSlide>(appBarSlide).offset, Offset.zero);
        expect(
          tester.getTopLeft(composerFrame).dy,
          closeTo(initialComposerTop, 1),
        );
        expect(
          find.byKey(const ValueKey('bot_delegate')).hitTestable(),
          findsOneWidget,
        );
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  });
}
