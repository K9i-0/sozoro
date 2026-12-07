import 'dart:async';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/bottom_overlay_layout.dart';
import 'package:ccpocket/features/chat_session/widgets/floating_composer_layout.dart';
import 'package:ccpocket/features/chat_session/widgets/scroll_to_bottom_button.dart';
import 'package:ccpocket/features/chat_session/widgets/session_mode_bar.dart';
import 'package:ccpocket/features/settings/models/settings_catalog.dart';
import 'package:ccpocket/features/settings/sections/appearance_settings_section.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_state.dart';
import 'package:ccpocket/features/settings/widgets/settings_visibility_builder.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/revenuecat_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/frosted_composer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestBridgeService extends BridgeService {
  final _messages = StreamController<ServerMessage>.broadcast();
  final _tagged = StreamController<(ServerMessage, String?)>.broadcast();

  @override
  Stream<ServerMessage> get messages => _messages.stream;

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) => _tagged.stream
      .where((entry) => entry.$2 == null || entry.$2 == sessionId)
      .map((entry) => entry.$1);

  @override
  void send(ClientMessage message) {}

  @override
  void dispose() {
    _messages.close();
    _tagged.close();
  }
}

class _StatefulContentProbe extends StatefulWidget {
  const _StatefulContentProbe({super.key});

  @override
  State<_StatefulContentProbe> createState() => _StatefulContentProbeState();
}

class _StatefulContentProbeState extends State<_StatefulContentProbe> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

Widget _wrapApp({
  required Widget child,
  ThemeData? theme,
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    theme: theme ?? AppTheme.darkTheme,
    locale: locale,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('SettingsCubit frostedGlassEnabled defaults & persistence', () {
    test('defaults to false on Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(prefs);
      addTearDown(cubit.close);

      expect(const SettingsState().frostedGlassEnabled, isFalse);
      expect(cubit.state.frostedGlassEnabledOverride, isNull);
      expect(cubit.state.frostedGlassEnabled, isFalse);
    });

    test('defaults to true on iOS and macOS', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final iosCubit = SettingsCubit(prefs);
      addTearDown(iosCubit.close);
      expect(const SettingsState().frostedGlassEnabled, isTrue);
      expect(iosCubit.state.frostedGlassEnabled, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final macCubit = SettingsCubit(prefs);
      addTearDown(macCubit.close);
      expect(const SettingsState().frostedGlassEnabled, isTrue);
      expect(macCubit.state.frostedGlassEnabled, isTrue);
    });

    test(
      'resolves platform default dynamically when no override is persisted',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final cubit = SettingsCubit(prefs);
        addTearDown(cubit.close);

        expect(cubit.state.frostedGlassEnabled, isTrue);

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        expect(cubit.state.frostedGlassEnabled, isFalse);

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        expect(cubit.state.frostedGlassEnabled, isTrue);
      },
    );

    test('persists opt-in on Android and restores across reloads', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(prefs);

      expect(cubit.state.frostedGlassEnabled, isFalse);

      cubit.setFrostedGlassEnabled(true);
      expect(cubit.state.frostedGlassEnabled, isTrue);
      expect(prefs.getBool('settings_frosted_glass_enabled'), isTrue);
      await cubit.close();

      final restored = SettingsCubit(prefs);
      expect(restored.state.frostedGlassEnabled, isTrue);

      restored.setFrostedGlassEnabled(false);
      expect(restored.state.frostedGlassEnabled, isFalse);
      expect(prefs.getBool('settings_frosted_glass_enabled'), isFalse);
      await restored.close();

      final restoredOff = SettingsCubit(prefs);
      expect(restoredOff.state.frostedGlassEnabled, isFalse);
      await restoredOff.close();
    });

    test('persists opt-out on iOS and restores across reloads', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(prefs);

      expect(cubit.state.frostedGlassEnabled, isTrue);

      cubit.setFrostedGlassEnabled(false);
      expect(cubit.state.frostedGlassEnabled, isFalse);
      expect(prefs.getBool('settings_frosted_glass_enabled'), isFalse);
      await cubit.close();

      final restored = SettingsCubit(prefs);
      expect(restored.state.frostedGlassEnabled, isFalse);
      await restored.close();
    });
  });

  group('Appearance settings UI & localization', () {
    Future<SettingsCubit> pumpAppearance(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settingsCubit = SettingsCubit(prefs);
      final revenueCat = RevenueCatService();
      addTearDown(settingsCubit.close);

      await tester.pumpWidget(
        RepositoryProvider<RevenueCatService>.value(
          value: revenueCat,
          child: BlocProvider<SettingsCubit>.value(
            value: settingsCubit,
            child: _wrapApp(
              locale: locale,
              theme: AppTheme.lightTheme,
              child: BlocBuilder<SettingsCubit, SettingsState>(
                builder: (context, state) => SingleChildScrollView(
                  child: AppearanceSettingsSection(
                    state: state,
                    visibility: const SettingsVisibility(),
                    environment: const SettingsEnvironment(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return settingsCubit;
    }

    testWidgets('shows toggle off by default on Android and toggles on', (
      tester,
    ) async {
      final cubit = await pumpAppearance(tester);

      final toggleFinder = find.byKey(const ValueKey('frosted_glass_toggle'));
      expect(toggleFinder, findsOneWidget);
      expect(find.text('Frosted glass effect'), findsOneWidget);

      SwitchListTile switchTile() => tester.widget<SwitchListTile>(
        find.descendant(
          of: toggleFinder,
          matching: find.byType(SwitchListTile),
        ),
      );

      expect(switchTile().value, isFalse);

      await tester.scrollUntilVisible(toggleFinder, 200);
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();

      expect(cubit.state.frostedGlassEnabled, isTrue);
      expect(switchTile().value, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('shows toggle on by default on iOS and toggles off', (
      tester,
    ) async {
      final cubit = await pumpAppearance(tester, locale: const Locale('ja'));

      final toggleFinder = find.byKey(const ValueKey('frosted_glass_toggle'));
      expect(toggleFinder, findsOneWidget);
      expect(find.text('すりガラス効果'), findsOneWidget);

      SwitchListTile switchTile() => tester.widget<SwitchListTile>(
        find.descendant(
          of: toggleFinder,
          matching: find.byType(SwitchListTile),
        ),
      );

      expect(switchTile().value, isTrue);

      await tester.scrollUntilVisible(toggleFinder, 200);
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();

      expect(cubit.state.frostedGlassEnabled, isFalse);
      expect(switchTile().value, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    test(
      'settings catalog search matches frosted glass and all locales exist',
      () async {
        for (final locale in AppLocalizations.supportedLocales) {
          final l = await AppLocalizations.delegate.load(locale);
          expect(l.frostedGlassEffect, isNotEmpty, reason: 'locale $locale');
          expect(
            l.frostedGlassEffectDescription,
            isNotEmpty,
            reason: 'locale $locale',
          );
        }

        final en = await AppLocalizations.delegate.load(const Locale('en'));
        final enMatches = searchSettingsEntries(
          query: 'frosted blur',
          l: en,
          visibility: const SettingsVisibility(),
          categoryTitle: (_) => 'Appearance',
        );
        expect(
          enMatches.map((entry) => entry.id),
          contains(SettingsEntryIds.frostedGlass),
        );

        final ja = await AppLocalizations.delegate.load(const Locale('ja'));
        final jaMatches = searchSettingsEntries(
          query: 'すりガラス',
          l: ja,
          visibility: const SettingsVisibility(),
          categoryTitle: (_) => '外観',
        );
        expect(
          jaMatches.map((entry) => entry.id),
          contains(SettingsEntryIds.frostedGlass),
        );
      },
    );
  });

  group('Chat chrome frosted glass wiring & BackdropGroup', () {
    Future<({SettingsCubit settingsCubit, VoidCallback triggerParentRebuild})>
    pumpChatChrome(WidgetTester tester, {required ThemeData theme}) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settingsCubit = SettingsCubit(prefs);
      final bridge = _TestBridgeService();
      final streamingCubit = StreamingStateCubit();
      final chatCubit = ChatSessionCubit(
        sessionId: 'frosted-group-test',
        bridge: bridge,
        streamingCubit: streamingCubit,
      );
      addTearDown(settingsCubit.close);
      addTearDown(chatCubit.close);
      addTearDown(streamingCubit.close);
      addTearDown(bridge.dispose);

      late StateSetter hostSetState;

      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<SettingsCubit>.value(value: settingsCubit),
              BlocProvider<ChatSessionCubit>.value(value: chatCubit),
              BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
            ],
            child: _wrapApp(
              theme: theme,
              child: StatefulBuilder(
                builder: (context, setState) {
                  hostSetState = setState;
                  return FloatingComposerLayout(
                    content: BottomOverlayLayout(
                      topOverlay: const Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Center(child: SessionModeBar()),
                      ),
                      floatingButtonBuilder: (overlayHeight) => Positioned(
                        right: 12,
                        bottom: overlayHeight + 12,
                        child: ScrollToBottomButton(onPressed: () {}),
                      ),
                      content: const _StatefulContentProbe(
                        key: ValueKey('chat_content_probe'),
                      ),
                    ),
                    bars: const SizedBox(height: 24),
                    composer: const SizedBox(
                      key: ValueKey('composer_body'),
                      height: 80,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return (
        settingsCubit: settingsCubit,
        triggerParentRebuild: () => hostSetState(() {}),
      );
    }

    void expectOpaqueChrome(WidgetTester tester, ThemeData theme) {
      final cs = theme.colorScheme;
      final isDark = theme.brightness == Brightness.dark;
      final expectedSurface = nonBlurredChromeSurfaceColor(cs);
      final expectedBorder = nonBlurredChromeBorderColor(cs, isDark: isDark);

      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);

      // FloatingComposerFrame
      final composerScope = tester
          .element(find.byKey(const ValueKey('composer_body')))
          .getInheritedWidgetOfExactType<FrostedComposer>()!;
      expect(composerScope.fillOpacity, 1.0);
      final composerBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byType(FrostedComposer),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final composerDeco = composerBox.decoration as BoxDecoration;
      expect(composerDeco.gradient, isNull);
      expect(composerDeco.color, expectedSurface);
      expect(composerDeco.color!.a, 1.0);
      expect((composerDeco.border as Border).top.color, expectedBorder);

      // SessionModeBar
      final barContainer = tester.widget<Container>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('session_mode_bar_button')),
              matching: find.byType(Container),
            )
            .first,
      );
      final barDeco = barContainer.decoration as BoxDecoration;
      expect(barDeco.color, expectedSurface);
      expect(barDeco.color!.a, 1.0);
      expect((barDeco.border as Border).top.color, expectedBorder);

      // ScrollToBottomButton
      final buttonBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('scroll_to_bottom_button')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final buttonDeco = buttonBox.decoration as BoxDecoration;
      expect(buttonDeco.gradient, isNull);
      expect(buttonDeco.color, expectedSurface);
      expect(buttonDeco.color!.a, 1.0);
      expect((buttonDeco.border as Border).top.color, expectedBorder);
    }

    testWidgets(
      'Android enables grouped BackdropFilter across all three chrome surfaces when opted in',
      (tester) async {
        final harness = await pumpChatChrome(tester, theme: AppTheme.darkTheme);
        final contentState = tester.state<_StatefulContentProbeState>(
          find.byKey(const ValueKey('chat_content_probe')),
        );

        // Off by default on Android.
        expectOpaqueChrome(tester, AppTheme.darkTheme);

        // Opt in -> all 3 surfaces mount BackdropFilter.grouped with one shared BackdropKey.
        harness.settingsCubit.setFrostedGlassEnabled(true);
        await tester.pumpAndSettle();

        expect(find.byType(BackdropGroup), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNWidgets(3));

        final layers = tester.layers.whereType<BackdropFilterLayer>().toList();
        expect(layers, hasLength(3));
        final sharedKey = layers.first.backdropKey;
        expect(sharedKey, isNotNull);
        for (final layer in layers) {
          expect(layer.backdropKey, same(sharedKey));
          expect(layer.filter, equals(floatingChromeBlurFilter));
        }

        // RepaintBoundary isolation remains intact for all three widgets.
        for (final finder in [
          find.byKey(const ValueKey('floating_composer_frame')),
          find.byKey(const ValueKey('session_mode_bar_button')),
          find.byKey(const ValueKey('scroll_to_bottom_button')),
        ]) {
          expect(
            find.ancestor(of: finder, matching: find.byType(RepaintBoundary)),
            findsAtLeastNWidgets(1),
          );
        }

        // Rebuilding the layout keeps the same BackdropKey (no spurious group churn).
        harness.triggerParentRebuild();
        await tester.pump();
        final layersAfterRebuild = tester.layers
            .whereType<BackdropFilterLayer>()
            .toList();
        expect(layersAfterRebuild, hasLength(3));
        for (final layer in layersAfterRebuild) {
          expect(layer.backdropKey, same(sharedKey));
        }

        // Toggling frosted glass never remounts the chat content subtree.
        expect(
          tester.state<_StatefulContentProbeState>(
            find.byKey(const ValueKey('chat_content_probe')),
          ),
          same(contentState),
        );

        // Opt back out -> opaque chrome restored with zero BackdropFilters.
        harness.settingsCubit.setFrostedGlassEnabled(false);
        await tester.pumpAndSettle();
        expectOpaqueChrome(tester, AppTheme.darkTheme);
        expect(
          tester.state<_StatefulContentProbeState>(
            find.byKey(const ValueKey('chat_content_probe')),
          ),
          same(contentState),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'iOS renders grouped blur by default and switches to opaque chrome when disabled (dark & light)',
      (tester) async {
        for (final theme in [AppTheme.darkTheme, AppTheme.lightTheme]) {
          final harness = await pumpChatChrome(tester, theme: theme);

          // On by default on iOS with one shared BackdropKey.
          expect(find.byType(BackdropFilter), findsNWidgets(3));
          final layers = tester.layers
              .whereType<BackdropFilterLayer>()
              .toList();
          expect(layers, hasLength(3));
          expect(layers.first.backdropKey, isNotNull);
          expect(layers[1].backdropKey, same(layers[0].backdropKey));
          expect(layers[2].backdropKey, same(layers[0].backdropKey));

          // Disable -> crisp opaque chrome in both dark & light themes.
          harness.settingsCubit.setFrostedGlassEnabled(false);
          await tester.pumpAndSettle();
          expectOpaqueChrome(tester, theme);
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'unrelated SettingsCubit changes do not rebuild shouldUseLiveBackdropBlur listeners',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settingsCubit = SettingsCubit(prefs);
        addTearDown(settingsCubit.close);

        var probeBuilds = 0;
        bool? observedBlur;

        await tester.pumpWidget(
          BlocProvider<SettingsCubit>.value(
            value: settingsCubit,
            child: _wrapApp(
              child: Builder(
                builder: (context) {
                  probeBuilds++;
                  observedBlur = shouldUseLiveBackdropBlur(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(probeBuilds, 1);
        expect(observedBlur, isTrue);

        // Unrelated SettingsCubit mutations must not trigger a rebuild.
        settingsCubit.setHideVoiceInput(true);
        settingsCubit.setIndentSize(4);
        await tester.pumpAndSettle();
        expect(probeBuilds, 1);
        expect(observedBlur, isTrue);

        // Positive control: changing frostedGlassEnabled triggers exactly one rebuild.
        settingsCubit.setFrostedGlassEnabled(false);
        await tester.pumpAndSettle();
        expect(probeBuilds, 2);
        expect(observedBlur, isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'standalone ScrollToBottomButton and SessionModeBar without SettingsCubit or BackdropGroup work cleanly on iOS',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final chatCubit = ChatSessionCubit(
          sessionId: 'standalone-ios',
          bridge: bridge,
          streamingCubit: streamingCubit,
        );
        addTearDown(chatCubit.close);
        addTearDown(streamingCubit.close);
        addTearDown(bridge.dispose);

        await tester.pumpWidget(
          RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ChatSessionCubit>.value(value: chatCubit),
                BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
              ],
              child: _wrapApp(
                child: Column(
                  children: [
                    const SessionModeBar(),
                    ScrollToBottomButton(onPressed: () {}),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(BackdropGroup), findsNothing);
        expect(find.byType(BackdropFilter), findsNWidgets(2));
        final layers = tester.layers.whereType<BackdropFilterLayer>().toList();
        expect(layers, hasLength(2));
        for (final layer in layers) {
          expect(layer.backdropKey, isNull);
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  });
}
